import ArgumentParser
import Foundation

struct Initialize: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "init", abstract: "Create ~/.mima.yaml without replacing an existing file.")

    func run() throws {
        do {
            try ConfigManager.shared.initialize()
            print("Created ~/.mima.yaml. Run 'mima doctor' to check storage protection.")
        } catch CocoaError.fileWriteFileExists {
            print("~/.mima.yaml already exists. Left it unchanged.")
        }
    }
}

struct LaunchOptions: ParsableArguments {
    @Flag(help: "Explicitly select the default minimal environment.")
    var scrub = false

    @Flag(help: "Pass the full parent environment, including any unrelated credentials.")
    var inheritEnv = false

    @Option(
        name: .customLong("keep"),
        help: ArgumentHelp("Also pass this variable from your environment. Repeatable.", valueName: "VAR")
    )
    var keep: [String] = []

    @Flag(help: "Replace secret values in the command's output with <mima:NAME>. The command's stdout and stderr become pipes, not a terminal, and mima stays running alongside it.")
    var mask = false

    @Flag(help: "For `mima run --claude <group> -- claude`: also tell Claude Code's sandbox to hide the group's values from sandboxed Bash. Variables linked with --host are masked and sent only to those hosts; the rest are denied.")
    var claude = false

    @Argument(help: "The group to load secrets for")
    var group: String

    @Argument(parsing: .captureForPassthrough, help: "The command to run (use -- to separate)")
    var command: [String]

    /// The child's argv. `.captureForPassthrough` keeps the `--`
    /// terminator as the first captured element, so the documented
    /// `mima run <group> -- cmd` form would otherwise try to exec `--`.
    /// Only a leading `--` is stripped, so `mima run g cmd -- x` still
    /// passes `--` through to `cmd`.
    var childArgv: [String] {
        command.first == "--" ? Array(command.dropFirst()) : command
    }

    func validate() throws {
        if claude && mask {
            throw ValidationError("--mask turns claude's terminal into a pipe; use --claude without --mask.")
        }
        if inheritEnv && (scrub || !keep.isEmpty) {
            throw ValidationError("Use --inherit-env alone, without --scrub or --keep.")
        }
        for name in keep where !isValidEnvVarName(name) {
            throw ValidationError("--keep: \(InvalidEnvVarName(name: name))")
        }
        // Everything after the group is captured for the child, so
        // `mima run g --scrub -- cmd` would try to exec "--scrub" and
        // silently skip the scrub. Catch that with a clear message.
        if let first = childArgv.first, ["--inherit-env", "--scrub", "--mask", "--claude"].contains(first) || first == "--keep" || first.hasPrefix("--keep=") {
            throw ValidationError("Put \(first) before the group name: mima run \(first) <group> -- <command>")
        }
    }

    func plan(config: ConfigManager, parent: [String: String] = ProcessInfo.processInfo.environment) throws -> LaunchPlan {
        guard let executable = childArgv.first else { throw ValidationError("No command provided.") }
        let full = try validatedMappings(group, config: config)
        let argv = claude ? try claudeArgv(childArgv, mappings: full) : childArgv
        // Resolve against the caller's PATH before unlocking. A mapped PATH
        // may affect descendants, never the choice of the initial executable.
        let environment = buildChildEnvironment(parent: parent, secrets: [:], scrub: !inheritEnv, keep: keep)
        guard let path = resolveExecutable(executable, pathEnv: environment["PATH"] ?? "") else {
            throw ValidationError("Command not found or not executable: \(executable.debugDescription)")
        }
        return LaunchPlan(command: argv, executable: path, mappings: full.mapValues(\.secret), environment: environment)
    }
}

struct LaunchPlan {
    let command: [String]
    let executable: String
    let mappings: [String: String]
    let environment: [String: String]
}

func validatedMappings(_ group: String, config: ConfigManager) throws -> [String: SecretMapping] {
    let full = try config.getMappings(for: group)
    guard !full.isEmpty else {
        throw ValidationError("Group \(group.debugDescription) is missing or empty. Check 'mima group list'.")
    }
    for (name, mapping) in full {
        guard isValidEnvVarName(name) else { throw ValidationError("Invalid variable \(name.debugDescription)") }
        guard !mapping.secret.isEmpty else { throw ValidationError("Empty secret name for \(name).") }
    }
    return full
}

func checkSecretNames(_ names: some Sequence<String>, keychain: any KeychainProvider) throws {
    let available = Set(try keychain.list())
    let missing = Set(names).subtracting(available)
    guard missing.isEmpty else {
        throw ValidationError("Missing Keychain entries: " + missing.sorted().map(\.debugDescription).joined(separator: ", "))
    }
}

struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check group mappings against Keychain names without reading values.")

    @Argument var group: String

    func run() throws {
        let count = try check(config: .shared, keychain: KeychainManager.shared)
        print("Found all \(count) mappings for \(group.debugDescription). No values read.")
    }

    func check(config: ConfigManager, keychain: any KeychainProvider) throws -> Int {
        let mappings = try validatedMappings(group, config: config)
        try checkSecretNames(mappings.values.map(\.secret), keychain: keychain)
        return mappings.count
    }
}

struct Explain: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Preview a run without reading secrets or starting the command.")
    @OptionGroup var options: LaunchOptions

    func run() throws {
        let plan = try options.plan(config: .shared)
        print("Directory    \(FileManager.default.currentDirectoryPath.debugDescription)")
        print("Executable   \(plan.executable.debugDescription)")
        print("Group        \(options.group.debugDescription)")
        print("Environment  \(options.inheritEnv ? "full" : "scrubbed")")
        let inherited = Set(plan.environment.keys).subtracting(plan.mappings.keys)
        print("Inherited    " + inherited.sorted().map(\.debugDescription).joined(separator: ", "))
        print("Storage      \(NativeKeychain.hasAccessGroupEntitlement() ? "protected Keychain" : "legacy Keychain (no user presence)")")
        for (name, secret) in plan.mappings.sorted(by: { $0.key < $1.key }) {
            print("  \(name) ← \(secret.debugDescription)")
        }
        if options.mask { print("Output masking enabled. The command still receives the values.") }
        if options.claude { print("Claude receives the values. Credential rules apply to sandboxed Bash.") }
        print("The command and its descendants can read credentials. Use 'mima check' to verify names.")
    }
}
