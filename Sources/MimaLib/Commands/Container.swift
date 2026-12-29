import ArgumentParser
import Foundation
import LocalAuthentication

struct Container: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Open a disposable Apple Container with optional secret files and Paprika.",
        discussion: """
        mima container [options] [group] [-- command args...]
        Mount the current directory at /workspace, read-only by default.
        Each group variable becomes a private file under /run/secrets.
        With no command, start /bin/sh. Use only trusted Linux images.
        """
    )

    @Option(help: "Linux image with /bin/sh, sleep, cat and wc.")
    var image = "debian:bookworm-slim"

    @Option(help: "Container name shown in Paprika. Defaults to a unique mima name.")
    var name: String?

    @Flag(help: "Forward ~/.paprika/agent.sock. Guest processes can request signatures.")
    var ssh = false

    @Flag(help: "Let guest processes modify the current host directory.")
    var writable = false

    @Flag(help: "Preview mounts and forwarding without starting a container or accessing Keychain.")
    var dryRun = false

    @Argument(help: "Group to mount as files under /run/secrets.")
    var group: String?

    @Argument(parsing: .postTerminator, help: "Command and arguments after -- (default /bin/sh).")
    var command: [String] = []

    func plan(config: ConfigManager, workspace: String) throws -> ContainerPlan {
        if let executable = command.first, executable.isEmpty || executable.hasPrefix("-") {
            throw ValidationError("Supply a guest executable after --.")
        }
        let id = name ?? "mima-" + UUID().uuidString.prefix(8).lowercased()
        guard id.range(of: #"\A[a-z0-9][a-z0-9-]{0,62}\z"#, options: .regularExpression) != nil else {
            throw ValidationError("Use a lowercase container name of 1–63 letters, digits or hyphens, starting with a letter or digit.")
        }
        guard !image.isEmpty, !image.hasPrefix("-"), !image.contains(where: { $0.isWhitespace }),
              !image.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ValidationError("Invalid image reference.")
        }
        guard workspace != "/", !workspace.unicodeScalars.contains(where: { ",\"\r\n".unicodeScalars.contains($0) }) else {
            throw ValidationError("Use a workspace other than / with no commas, quotes or newlines.")
        }
        let mappings = try group.map { try validatedMappings($0, config: config) } ?? [:]
        let restricted = mappings.filter { !$0.value.hosts.isEmpty }.keys.sorted()
        guard restricted.isEmpty else {
            throw ValidationError("Cannot enforce --host for guest files: \(restricted.joined(separator: ", ")). Use a separate group of guest-readable credentials.")
        }
        let files = mappings.mapValues(\.secret)
        guard files.keys.allSatisfy({ $0.utf8.count <= 255 }) else {
            throw ValidationError("Secret filenames must fit in 255 bytes.")
        }
        return ContainerPlan(name: id, image: image, workspace: workspace, writable: writable,
                             ssh: ssh, files: files, command: command.isEmpty ? ["/bin/sh"] : command)
    }

    func run() throws {
        let plan = try plan(config: .shared, workspace: FileManager.default.currentDirectoryPath)
        fputs(plan.preview, stderr)
        if dryRun { return }

        let environment = ProcessInfo.processInfo.environment
        guard let cli = resolveExecutable("container", pathEnv: environment["PATH"] ?? "") else {
            throw ValidationError("Apple Container CLI not found on PATH.")
        }
        let socket = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".paprika/agent.sock").path
        if ssh {
            let attributes = try? FileManager.default.attributesOfItem(atPath: socket)
            guard attributes?[.type] as? FileAttributeType == .typeSocket else {
                throw ValidationError("Paprika socket unavailable at ~/.paprika/agent.sock.")
            }
        }
        let runtime = ContainerRuntime(executable: cli, parent: environment, socket: socket)
        let code = try withContainerSignals { try plan.launch(runtime: runtime, keychain: KeychainManager.shared) }
        if code != 0 { throw ExitCode(code) }
    }
}

struct ContainerPlan {
    let name: String
    let image: String
    let workspace: String
    let writable: Bool
    let ssh: Bool
    let files: [String: String]
    let command: [String]

    var preview: String {
        var lines = [
            "Container  \(name)",
            "Image      \(image.debugDescription)",
            "Workspace  \(workspace.debugDescription) → /workspace (\(writable ? "writable" : "read-only"))",
            "SSH        \(ssh ? "Paprika (guest processes can request signatures)" : "off")",
            "Command    \(command[0].debugDescription)"
        ]
        for (file, secret) in files.sorted(by: { $0.key < $1.key }) {
            lines.append("Secret     \(secret.debugDescription) → /run/secrets/\(file)")
        }
        if !files.isEmpty { lines.append("Guest processes with file access can read these credentials.") }
        return lines.joined(separator: "\n") + "\n"
    }

    var startArguments: [String] {
        let mount = "type=bind,source=\(workspace),target=/workspace" + (writable ? "" : ",readonly")
        var args = ["run", "-d", "--rm", "--name", name, "--mount", mount, "-w", "/workspace"]
        if ssh { args.append("--ssh") }
        if !files.isEmpty { args += ["--tmpfs", "/run/secrets"] }
        return args + ["--entrypoint", "/bin/sh", image, "-c", "exec sleep infinity"]
    }

    func launch(runtime: any ContainerRunning, keychain: any KeychainProvider) throws -> Int32 {
        if !files.isEmpty { try checkSecretNames(files.values, keychain: keychain) }
        try runtime.start(startArguments, ssh: ssh)
        defer { runtime.stop(name) }
        if !files.isEmpty {
            try installFiles(runtime: runtime, keychain: keychain)
        }
        return try runtime.execute(name, command: command)
    }

    private func installFiles(runtime: any ContainerRunning, keychain: any KeychainProvider) throws {
        // Authenticate only after the guest is ready. The NativeKeychain ACL
        // enforces user presence, with one shared context for the entire group.
        let context = LAContext()
        defer { context.invalidate() }
        let chain = currentCallerChain()
        context.localizedReason = unlockReason(
            action: "mount secret files in \(name) using \(sanitizeForPrompt(image, limit: 100))",
            secrets: Array(files.values), chain: chain,
            agent: detectAgent(environment: ProcessInfo.processInfo.environment, chain: chain)
        )
        for (file, secret) in files.sorted(by: { $0.key < $1.key }) {
            let bytes = try keychain.get(key: secret, context: context)
            try runtime.write(name, file: file, bytes: bytes)
        }
    }
}
