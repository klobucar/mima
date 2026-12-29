import ArgumentParser
import XCTest
@testable import MimaLib

final class ContainerTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let workspace = "/tmp/my checkout"
    private let keys = MockKeychain()

    override func setUpWithError() throws {
        try "groups: {dev: {TOKEN: one, CERT: two}, empty: {}, bad: {'../x': one}}"
            .write(to: url, atomically: true, encoding: .utf8)
        keys.items = ["one": Data([0, 10, 255]), "two": Data()]
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private func plan(_ args: [String], directory: String? = nil) throws -> ContainerPlan {
        let root = try MimaApp.parseAsRoot(["container"] + args)
        let parsed = try XCTUnwrap(root as? Container)
        return try parsed.plan(config: ConfigManager(configURL: url), workspace: directory ?? workspace)
    }

    func testDefaultsNeedNeitherSecretsNorForwarding() throws {
        let p = try plan([])
        XCTAssertEqual(p.command, ["/bin/sh"])
        XCTAssertTrue(p.startArguments.contains("type=bind,source=/tmp/my checkout,target=/workspace,readonly"))
        XCTAssertFalse(p.startArguments.contains("--ssh"))
        XCTAssertFalse(p.startArguments.contains("--tmpfs"))
        XCTAssertTrue(p.files.isEmpty)
        XCTAssertNotEqual(p.name, try plan([]).name)
    }

    func testSSHOnlyAndCommandPassthrough() throws {
        let p = try plan(["--ssh", "--name", "test-1", "--writable", "--image", "example:dev", "--", "git", "diff", "--", "a b"])
        XCTAssertEqual(p.name, "test-1")
        XCTAssertEqual(p.image, "example:dev")
        XCTAssertTrue(p.startArguments.contains("--ssh"))
        XCTAssertTrue(p.startArguments.contains("type=bind,source=/tmp/my checkout,target=/workspace"))
        XCTAssertTrue(p.files.isEmpty)
        XCTAssertEqual(p.command, ["git", "diff", "--", "a b"])
    }

    func testHostRestrictionsCannotBecomeReadableFiles() throws {
        try ConfigManager(configURL: url).link(group: "dev", envVar: "TOKEN",
                                                secretName: "one", hosts: ["api.github.com"])
        XCTAssertThrowsError(try plan(["dev"])) { error in
            XCTAssertTrue(String(describing: error).contains("--host"))
        }
        XCTAssertEqual(keys.readCount, 0)
    }

    func testRejectsUnsafeLaunches() throws {
        for args in [["bad"], ["empty"], ["absent"], ["--name", "../x"], ["--name", "-option"],
                     ["--image", "--debug"], ["--", "-cmd"], ["dev", "unexpected"], ["--bogus"]] {
            XCTAssertThrowsError(try plan(args), "\(args)")
        }
        for path in ["/", "/tmp/path,readonly", "/tmp/dir\nfoo", "/tmp/,\""] {
            XCTAssertThrowsError(try plan([], directory: path))
        }
    }

    func testPreviewDoesNotIncludeGuestArguments() throws {
        let p = try plan(["--dry-run", "dev", "--", "tool", "private-argument"])
        XCTAssertTrue(p.preview.contains("/run/secrets/TOKEN"))
        XCTAssertFalse(p.preview.contains("private-argument"))
        XCTAssertTrue(p.startArguments.contains("--tmpfs"))
        XCTAssertEqual(keys.readCount, 0)
    }

    func testLaunchPreservesBytesAndStatus() throws {
        let runtime = StubRuntime()
        let code = try plan(["dev", "--", "true"]).launch(runtime: runtime, keychain: keys)
        XCTAssertEqual(code, 17)
        XCTAssertEqual(runtime.events, ["start", "CERT", "TOKEN", "execute", "stop"])
        XCTAssertEqual(runtime.files["TOKEN"], keys.items["one"])
        XCTAssertEqual(runtime.files["CERT"], Data())
    }

    func testMissingEntryAbortsBeforeLaunchOrRead() throws {
        keys.items["one"] = nil
        let runtime = StubRuntime()
        XCTAssertThrowsError(try plan(["dev"]).launch(runtime: runtime, keychain: keys))
        XCTAssertTrue(runtime.events.isEmpty)
        XCTAssertEqual(keys.readCount, 0)
    }

    func testCleanupOnlyAfterSuccessfulStart() throws {
        for (failure, expected) in [
            ("start", ["start"]),
            ("TOKEN", ["start", "CERT", "TOKEN", "stop"]),
            ("execute", ["start", "CERT", "TOKEN", "execute", "stop"])
        ] {
            let runtime = StubRuntime()
            runtime.failure = failure
            XCTAssertThrowsError(try plan(["dev"]).launch(runtime: runtime, keychain: keys))
            XCTAssertEqual(runtime.events, expected)
        }
    }

    func testSocketAndParentSecretsAreScoped() {
        let cli = ContainerRuntime(executable: "/usr/bin/container",
                                   parent: ["SSH_AUTH_SOCK": "other", "API_KEY": "private", "HOME": "/home"],
                                   socket: "/home/.paprika/agent.sock")
        XCTAssertEqual(cli.environment(ssh: false), ["HOME": "/home"])
        XCTAssertEqual(cli.environment(ssh: true), ["HOME": "/home", "SSH_AUTH_SOCK": cli.socket])
    }
}

private final class StubRuntime: ContainerRunning {
    var files: [String: Data] = [:]
    var events: [String] = []
    var failure: String?

    func record(_ step: String) throws {
        events.append(step)
        if failure == step { throw ExitCode.failure }
    }

    func start(_ arguments: [String], ssh: Bool) throws { try record("start") }
    func write(_ name: String, file: String, bytes: Data) throws {
        try record(file)
        files[file] = bytes
    }
    func execute(_ name: String, command: [String]) throws -> Int32 {
        try record("execute")
        return 17
    }
    func stop(_ name: String) { events.append("stop") }
}
