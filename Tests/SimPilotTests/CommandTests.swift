import XCTest

final class CommandTests: XCTestCase {
    private let fake = FakeSimctl()
    private var service: SimulatorService { SimulatorService(simctl: fake) }

    func testQACommands() async throws {
        try await service.setAppearance(.dark, on: "U")
        try await service.setContentSize(.standard, on: "U")
        try await service.setContentSize(.larger, on: "U")
        try await service.setContentSize(.accessibilityMax, on: "U")
        try await service.restoreStatusBar(on: "U")
        XCTAssertEqual(fake.commands, [
            ["ui", "U", "appearance", "dark"],
            ["ui", "U", "content_size", "large"],
            ["ui", "U", "content_size", "extra-extra-extra-large"],
            ["ui", "U", "content_size", "accessibility-extra-extra-extra-large"],
            ["status_bar", "U", "clear"],
        ])
    }

    func testCleanStatusBarCommand() async throws {
        try await service.cleanStatusBar(on: "U")
        XCTAssertEqual(fake.commands, [[
            "status_bar", "U", "override", "--time", "9:41", "--dataNetwork", "wifi",
            "--wifiMode", "active", "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4",
            "--batteryState", "charged", "--batteryLevel", "100",
        ]])
    }

    func testRelaunchPassesLanguageAndLocale() async throws {
        try await service.relaunch("com.x", on: "U", language: .spanish)
        XCTAssertEqual(fake.commands, [[
            "launch", "--terminate-running-process", "U", "com.x",
            "-AppleLanguages", "(es-ES)", "-AppleLocale", "es_ES",
        ]])
    }

    func testCustomLanguages() {
        XCTAssertEqual(AppLanguage(custom: " pt_BR ")?.tag, "pt-BR")
        XCTAssertEqual(AppLanguage(custom: "fr")?.localeIdentifier, "fr")
        XCTAssertEqual(AppLanguage(custom: "zh-Hans")?.localeIdentifier, "zh-Hans")
        XCTAssertEqual(AppLanguage(custom: "zh-Hans-CN")?.localeIdentifier, "zh-Hans_CN")
        XCTAssertEqual(AppLanguage(custom: "es-419")?.localeIdentifier, "es_419")
        for bad in ["", "english", "es-ES)", "-h", "es ES"] {
            XCTAssertNil(AppLanguage(custom: bad), bad)
        }
    }

    func testSandboxAndQuickTestCommands() async throws {
        fake.handler = { $0.first == "get_app_container" ? Data("/tmp/data\n".utf8) : Data() }
        let container = try await service.dataContainer(of: "com.x", on: "U")
        XCTAssertEqual(container.path, "/tmp/data")
        try await service.resetKeychain(on: "U")
        try await service.uninstall("com.x", on: "U")
        try await service.open(XCTUnwrap(URL(string: "app://a?b=1&c=2")), on: "U")
        try await service.push(Data("{}".utf8), to: "com.x", on: "U")
        try await service.screenshot(of: "U", to: URL(fileURLWithPath: "/tmp/a b.png"))
        try await service.boot("U")
        try await service.shutdown("U")
        XCTAssertEqual(fake.commands, [
            ["get_app_container", "U", "com.x", "data"],
            ["keychain", "U", "reset"],
            ["uninstall", "U", "com.x"],
            ["openurl", "U", "app://a?b=1&c=2"],
            ["push", "U", "com.x", "-"],
            ["io", "U", "screenshot", "--type=png", "/tmp/a b.png"],
            ["bootstatus", "U", "-b"],
            ["shutdown", "U"],
        ])
        XCTAssertEqual(fake.calls[4].input, Data("{}".utf8))
    }
}

/// The real executor, pointed at harmless system tools instead of `xcrun simctl`.
final class ProcessExecutorTests: XCTestCase {
    private func shell(_ script: String) -> ProcessSimctlExecutor {
        ProcessSimctlExecutor(executableURL: URL(fileURLWithPath: "/bin/sh"), leadingArguments: ["-c", script])
    }

    func testReturnsOutputAndFeedsInput() async throws {
        let output = try await shell("cat").run([], input: Data("hello".utf8))
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "hello")
    }

    func testLargeOutputOnBothStreamsDoesNotHang() async throws {
        let output = try await shell(
            "head -c 1000000 /dev/zero; head -c 1000000 /dev/zero >&2").run([])
        XCTAssertEqual(output.count, 1_000_000)
    }

    func testArgumentsKeepTheirBytes() async throws {
        let key = "versión niño"
        XCTAssertEqual(key, key.precomposedStringWithCanonicalMapping)
        let printer = ProcessSimctlExecutor(executableURL: URL(fileURLWithPath: "/usr/bin/printf"), leadingArguments: ["%s"])
        let output = try await printer.run([key])
        XCTAssertEqual(Array(output), Array(key.utf8))
    }

    func testChildrenDoNotInheritIgnoredSignals() async {
        let previous = signal(SIGUSR1, SIG_IGN)
        defer { signal(SIGUSR1, previous) }
        do {
            try await shell("kill -USR1 $$; exit 0").run([])
            XCTFail("the signal was ignored")
        } catch {
            XCTAssertEqual((error as? SimctlError)?.status, 128 + SIGUSR1)
        }
    }

    func testAHungCommandIsStopped() async {
        var executor = shell("sleep 30")
        executor.timeout = 0.3
        let started = Date()
        do {
            try await executor.run(["list"])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? SimctlError)?.status, -1)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testFailureCarriesStandardError() async {
        do {
            try await shell("echo nope >&2; exit 3").run(["list"])
            XCTFail("expected an error")
        } catch let error as SimctlError {
            XCTAssertEqual(error.status, 3)
            XCTAssertEqual(error.errorDescription, "nope")
            XCTAssertEqual(error.arguments, ["list"])
        } catch {
            XCTFail("\(error)")
        }
    }
}
