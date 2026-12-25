import Foundation
import XCTest
@testable import simpilot

/// Records every command and answers from a script. Nothing here launches a process.
final class FakeSimctl: SimctlExecuting, @unchecked Sendable {
    struct Call: Equatable {
        let arguments: [String]
        var input: Data?
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var handler: @Sendable ([String]) async throws -> Data = { _ in Data() }

    var calls: [Call] { lock.withLock { recorded } }
    var commands: [[String]] { calls.map(\.arguments) }

    func run(_ arguments: [String], input: Data?) async throws -> Data {
        lock.withLock { recorded.append(Call(arguments: arguments, input: input)) }
        return try await handler(arguments)
    }
}

let iosRuntime = "com.apple.CoreSimulator.SimRuntime.iOS-26-2"

func deviceListJSON(_ devices: [(udid: String, state: String, available: Bool)], runtime: String = iosRuntime) -> Data {
    let entries = devices.map {
        #"{"udid":"\#($0.udid)","name":"\#($0.udid)","state":"\#($0.state)","isAvailable":\#($0.available),"dataPathSize":1000,"logPathSize":24}"#
    }
    return Data(#"{"devices":{"\#(runtime)":[\#(entries.joined(separator: ","))]}}"#.utf8)
}

let appListPlist = Data("""
{
    "com.apple.Maps" = { ApplicationType = System; CFBundleDisplayName = Maps; };
    "com.example.zeta" = { ApplicationType = User; CFBundleName = Zeta; };
    "com.example.alpha" = {
        ApplicationType = User;
        CFBundleDisplayName = "Alpha App";
        DataContainer = "file:///tmp/x/";
        GroupContainers = { "group.x" = "file:///tmp/y/"; };
        SBAppTags = ( );
    };
}
""".utf8)

func temporaryDirectory(for test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("SimPilotTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}
