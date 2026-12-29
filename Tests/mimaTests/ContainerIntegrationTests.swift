import Darwin
import Foundation
import XCTest
@testable import MimaLib

/// Explicit opt-in only. Mount an empty test directory, never the checkout.
/// Use a throwaway socket and a mock provider even when the Mac has real keys.
final class ContainerIntegrationTests: XCTestCase {
    func testAppleContainer() throws {
        let parent = ProcessInfo.processInfo.environment
        guard parent["MIMA_TEST_APPLE_CONTAINER"] == "1" else {
            throw XCTSkip("Set MIMA_TEST_APPLE_CONTAINER=1 with Apple Container running.")
        }
        let cli = try XCTUnwrap(resolveExecutable("container", pathEnv: parent["PATH"] ?? ""))
        let id = "mima-test-" + UUID().uuidString.lowercased()
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(id)
        let workspace = root.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appendingPathComponent("mock.sock").path
        let fd = try listenLocally(at: socketPath)
        defer { close(fd) }

        let runtime = ContainerRuntime(executable: cli, parent: parent, socket: socketPath)
        let provider = MockKeychain()
        provider.items = ["bin": Data([0, 1, 2, 255]), "empty": Data(),
                          "multi": Data("first\nsecond\n".utf8),
                          "big": Data(repeating: 65, count: 262144)]
        let config = ConfigManager(configURL: root.appendingPathComponent("groups.yml"))
        for key in provider.items.keys {
            try config.link(group: "test", envVar: key.uppercased(), secretName: key)
        }
        let check = #"""
        test "$PWD" = /workspace
        test -S "$SSH_AUTH_SOCK"
        test -z "${BIN+x}${EMPTY+x}${MULTI+x}${BIG+x}"
        grep -q ' /workspace virtiofs ro,' /proc/mounts
        grep -q ' /run/secrets tmpfs ' /proc/mounts
        cd /run/secrets
        for f in BIG BIN MULTI EMPTY; do test "$(stat -c %a "$f")" = 600; done
        test ! -s EMPTY
        printf '\000\001\002\377' | cmp - BIN
        printf 'first\nsecond\n' | cmp - MULTI
        test "$(wc -c < BIG)" -eq 262144
        exit 17
        """#
        let command = try Container.parse(["--name", id, "--ssh", "test", "--", "/bin/sh", "-ec", check])
        let plan = try command.plan(config: config, workspace: workspace.path)
        XCTAssertEqual(try plan.launch(runtime: runtime, keychain: provider), 17)
        XCTAssertEqual(provider.readCount, 4)

        // Reusing the name also checks that the first session was removed.
        let second = try Container.parse(["--name", id, "--writable", "--", "/bin/sh", "-ec",
                                          #"test -z "${SSH_AUTH_SOCK-}"; echo ok > marker"#])
        XCTAssertEqual(try second.plan(config: config, workspace: workspace.path)
            .launch(runtime: runtime, keychain: provider), 0)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("marker"), encoding: .utf8), "ok\n")
        XCTAssertEqual(provider.readCount, 4)
    }

    private func listenLocally(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        bytes.withUnsafeBytes { src in
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyMemory(from: src) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else {
            close(fd)
            throw POSIXError(.EIO)
        }
        return fd
    }
}
