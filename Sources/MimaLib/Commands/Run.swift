import ArgumentParser
import Foundation
import LocalAuthentication
import Darwin

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a command with secrets injected",
        discussion: """
        Batch unlocks secrets using Touch ID and injects them into the environment.

        By default the command gets only the group's secrets plus PATH, HOME, USER, LOGNAME, SHELL, \
        TERM, TMPDIR, LANG, TZ, and LC_*. Use --keep for extras.

        Options go before the group name: mima run <group> -- <command>
        """
    )

    @OptionGroup var options: LaunchOptions

    func run() throws {
        let plan = try options.plan(config: .shared)
        let group = options.group
        let mappings = plan.mappings
        let command = plan.command
        let resolvedPath = plan.executable

        // 2. Batch Unlock — one LAContext, one Touch ID prompt for N secrets.
        var secretsEnv: [String: String] = [:]

        // Name the exact secrets, the command, and who asked, so a
        // remapped group or an agent's request is visible in the prompt.
        let chain = currentCallerChain()
        let context = LAContext()
        context.localizedReason = unlockReason(
            action: "give \(mappings.count) secret\(mappings.count == 1 ? "" : "s") from group '\(sanitizeForPrompt(group, limit: 32))' to \(sanitizeForPrompt(resolvedPath, limit: 120))",
            secrets: Array(mappings.values), chain: chain,
            agent: detectAgent(environment: ProcessInfo.processInfo.environment, chain: chain)
        )

        // Match the items' `.userPresence` ACL, which accepts Touch ID
        // or the login password. A biometrics-only check refused to run
        // on Macs without Touch ID, or with the lid closed, even though
        // the Keychain would have asked for the password.
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            fputs("⛔️ Cannot authenticate: neither Touch ID nor a login password is available.\n", stderr)
            throw ExitCode.failure
        }

        fputs("🔓 Authenticating for '\(group)'...\n", stderr)

        for (envVar, secretName) in mappings {
            do {
                let secretData = try KeychainManager.shared.get(key: secretName, context: context)
                guard let value = String(data: secretData, encoding: .utf8), !value.utf8.contains(0) else {
                    throw KeychainError.invalidData
                }
                secretsEnv[envVar] = value
            } catch {
                fputs("⛔️ Failed to retrieve '\(secretName)': \(error)\n", stderr)
                throw ExitCode.failure
            }
        }

        // 3. Build the child env: our env (or just the safelist, with
        //    --scrub) plus the secrets. We deliberately do NOT touch the
        //    parent process env — no setenv, no getenv-visible window where
        //    a crash dump or child thread could observe a secret that
        //    isn't ours to expose.
        let childEnv = plan.environment.merging(secretsEnv) { _, secret in secret }

        // 4a. --mask: stay alive and filter the child's output.
        if options.mask {
            let unmasked = OutputMasker.unmaskedNames(secretsEnv)
            if !unmasked.isEmpty {
                fputs("⚠️  Not masking \(unmasked.joined(separator: ", ")): shorter than \(OutputMasker.minimumLength) bytes.\n", stderr)
            }
            let code: Int32
            do {
                code = try runMasked(path: resolvedPath, argv: command, env: childEnv, secrets: secretsEnv)
            } catch {
                fputs("Error executing '\(resolvedPath)': \(error.localizedDescription)\n", stderr)
                throw ExitCode.failure
            }
            throw ExitCode(code)
        }

        // 4. Hand off to execve. On success this call replaces the
        //    current process image, so argv/envp strdups never get
        //    freed — that's fine, the whole address space is gone.
        let argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] =
            childEnv.map { strdup("\($0.key)=\($0.value)") } + [nil]

        argv.withUnsafeBufferPointer { argvBuf in
            envp.withUnsafeBufferPointer { envpBuf in
                _ = execve(resolvedPath, argvBuf.baseAddress, envpBuf.baseAddress)
            }
        }

        // If we're still here, execve failed. Free what we leaked so
        // the failure path is clean, then report and exit.
        for ptr in argv { free(ptr) }
        for ptr in envp { free(ptr) }
        let err = String(cString: strerror(errno))
        fputs("Error executing '\(resolvedPath)': \(err)\n", stderr)
        throw ExitCode.failure
    }
}
