import ArgumentParser
import Darwin
import Foundation
import Synchronization

protocol ContainerRunning {
    func start(_ arguments: [String], ssh: Bool) throws
    func write(_ name: String, file: String, bytes: Data) throws
    func execute(_ name: String, command: [String]) throws -> Int32
    func stop(_ name: String)
}

/// The host CLI only receives secret bytes on stdin, never in argv or envp.
/// Use a separate pipe per file so newlines, NULs and empty values survive.
struct ContainerRuntime: ContainerRunning {
    let executable: String
    let parent: [String: String]
    let socket: String

    func start(_ arguments: [String], ssh: Bool) throws {
        let status = try invoke(arguments, ssh: ssh)
        guard status == 0 else { throw ExitCode(status) }
    }

    func write(_ name: String, file: String, bytes: Data) throws {
        // Fail closed if the mount is absent, an existing file would be
        // overwritten, or the stream arrives truncated. No shell interpolation.
        let script = #"""
        mounted=no
        while read -r device path kind rest; do
            if [ "$path" = /run/secrets ] && [ "$kind" = tmpfs ]; then mounted=yes; break; fi
        done < /proc/mounts
        [ "$mounted" = yes ]
        umask 077
        set -C
        cat > "$1"
        [ "$(wc -c < "$1")" -eq "$2" ]
        """#
        let args = ["exec", "-i", name, "/bin/sh", "-ec", script, "mima", "/run/secrets/" + file, String(bytes.count)]
        guard try invoke(args, input: bytes) == 0 else {
            throw ValidationError("Failed to mount /run/secrets/\(file) in \(name).")
        }
    }

    func execute(_ name: String, command: [String]) throws -> Int32 {
        let tty = isTTY(STDIN_FILENO) && isTTY(STDOUT_FILENO)
        if cancelled != 0 { throw ExitCode(128 + cancelled) }
        // Foundation.Process creates a separate process group. For an attached
        // terminal the CLI must remain in mima's foreground group to read input.
        let arguments = [executable, "exec", tty ? "-it" : "-i", name] + command
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment(ssh: false).map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for ptr in argv { free(ptr) }
            for ptr in envp { free(ptr) }
        }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, executable, nil, nil, argv, envp)
        guard error == 0 else { throw POSIXError(.init(rawValue: error) ?? .EIO) }
        activeExec.store(pid, ordering: .relaxed)
        defer { activeExec.store(0, ordering: .relaxed) }
        if cancelled != 0 { kill(pid, SIGTERM) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        let sig = status & 0x7f
        return sig == 0 ? (status >> 8) & 0xff : 128 + sig
    }

    func stop(_ name: String) {
        let status = try? invoke(["stop", "--time", "1", name], cleanup: true)
        if status != 0 {
            fputs("Check container \(name) and stop it manually if it is still running.\n", stderr)
        }
    }

    func environment(ssh: Bool) -> [String: String] {
        var env = buildChildEnvironment(parent: parent, secrets: [:], scrub: true)
        if ssh { env["SSH_AUTH_SOCK"] = socket }
        return env
    }

    private func invoke(_ arguments: [String], ssh: Bool = false, input: Data? = nil,
                        cleanup: Bool = false) throws -> Int32 {
        if !cleanup && cancelled != 0 { throw ExitCode(128 + cancelled) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment(ssh: ssh)
        let pipe = input == nil ? nil : Pipe()
        if let pipe {
            process.standardInput = pipe
            process.standardError = FileHandle.nullDevice
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // Let startup finish so a successful creation always has a matching
        // stop. Forward termination to ongoing execs, then unwind normally.
        if input != nil {
            activeExec.store(process.processIdentifier, ordering: .relaxed)
            if cancelled != 0 { process.terminate() }
        }
        defer { activeExec.store(0, ordering: .relaxed) }
        if let pipe, let input {
            let writer = pipe.fileHandleForWriting
            do {
                try writer.write(contentsOf: input)
                try writer.close()
            } catch {
                try? writer.close()
                process.waitUntilExit()
                throw error
            }
        }
        process.waitUntilExit()
        return process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
    }
}

// One foreground command per CLI process. The handler only touches signal-safe
// scalar state and kill(2). Cleanup runs on the normal return path.
private let activeExec = Atomic<pid_t>(0)
private let cancellation = Atomic<Int32>(0)
private var cancelled: Int32 { cancellation.load(ordering: .relaxed) }

func withContainerSignals(_ body: () throws -> Int32) throws -> Int32 {
    cancellation.store(0, ordering: .relaxed)
    let forward: @convention(c) (Int32) -> Void = { sig in
        cancellation.store(sig, ordering: .relaxed)
        let pid = activeExec.load(ordering: .relaxed)
        if pid > 0 { kill(pid, sig) }
    }
    let signals = [SIGINT, SIGHUP, SIGTERM, SIGQUIT, SIGPIPE]
    let previous = signals.map { signal($0, $0 == SIGPIPE ? SIG_IGN : forward) }
    defer {
        for (sig, handler) in zip(signals, previous) { signal(sig, handler) }
    }
    let result = try body()
    return cancelled == 0 ? result : 128 + cancelled
}
