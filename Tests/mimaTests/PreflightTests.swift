import ArgumentParser
import XCTest
@testable import MimaLib

final class PreflightTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var config: ConfigManager { ConfigManager(configURL: url) }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    func testInitializeDoesNotOverwrite() throws {
        try config.initialize()
        XCTAssertTrue(try config.load().groups.isEmpty)
        try config.link(group: "dev", envVar: "KEY", secretName: "test")
        XCTAssertThrowsError(try config.initialize())
        XCTAssertEqual(try config.getSecrets(for: "dev"), ["KEY": "test"])
    }

    func testCheckUsesOnlyNamesAndFailsForMissingItems() throws {
        try config.link(group: "dev", envVar: "KEY", secretName: "test")
        let command = try Check.parse(["dev"])
        let provider = MockKeychain()
        XCTAssertThrowsError(try command.check(config: config, keychain: provider))
        try provider.add(key: "test", value: Data())
        XCTAssertEqual(try command.check(config: config, keychain: provider), 1)
        XCTAssertEqual(provider.readCount, 0)
    }

    func testExplainMatchesRunAndExcludesAmbientSecrets() throws {
        try config.link(group: "dev", envVar: "KEY", secretName: "test")
        let parent = ["PATH": "/bin", "EXTRA": "one", "AMBIENT": "two"]
        let args = ["--keep", "EXTRA", "dev", "--", "sh", "-c", "true"]
        let plan = try Explain.parse(args).options.plan(config: config, parent: parent)
        let actual = try Run.parse(args).options.plan(config: config, parent: parent)
        XCTAssertEqual(plan.executable, "/bin/sh")
        XCTAssertEqual(actual.executable, plan.executable)
        XCTAssertEqual(plan.environment, ["PATH": "/bin", "EXTRA": "one"])
        XCTAssertEqual(actual.environment, plan.environment)
        XCTAssertEqual(plan.mappings, ["KEY": "test"])
        let full = try Run.parse(["--inherit-env", "dev", "--", "sh"]).options.plan(config: config, parent: parent)
        XCTAssertEqual(full.environment, parent)
    }

    func testRejectsInvalidExecutableAndMappingAtPreflight() throws {
        try config.link(group: "dev", envVar: "KEY", secretName: "test")
        for name in ["/bin", "/no/such/mima-command", "no-such-mima-command", url.path] {
            XCTAssertThrowsError(try Run.parse(["dev", "--", name]).options.plan(config: config))
        }
        try "groups: {dev: {BAD=KEY: test}}".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Explain.parse(["dev", "--", "/bin/sh"]).options.plan(config: config))
    }

    func testLegacyStorageRequiresExplicitOptIn() throws {
        let defaults = try StorageOptions.parse([])
        XCTAssertThrowsError(try defaults.requireWritableStorage(entitled: false))
        XCTAssertNoThrow(try defaults.requireWritableStorage(entitled: true))
        let optedIn = try StorageOptions.parse(["--allow-unprotected"])
        XCTAssertNoThrow(try optedIn.requireWritableStorage(entitled: false))
        for args in [["secret", "add", "k"], ["secret", "update", "k"], ["import", ".env", "--group", "g"], ["mcp", "import", "--apply"]] {
            XCTAssertNoThrow(try MimaApp.parseAsRoot(args + ["--allow-unprotected"]))
        }
    }
}
