import Foundation

let environment = ProcessInfo.processInfo.environment
let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
var cli = AgentCLI(
    claims: ClaimService(
        service: SimulatorService(simctl: ProcessSimctlExecutor()),
        registry: .standard(environment: environment)),
    owner: Owner.resolve(environment: environment, directory: directory),
    directory: directory)

// `install.sh` puts the runner's sources beside the command; in a checkout they are in `Runner`.
let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
let prefix = executable.deletingLastPathComponent().deletingLastPathComponent()
let sources = environment["SIMPILOT_RUNNER_SOURCES"].map { URL(fileURLWithPath: $0) }
    ?? [prefix.appendingPathComponent("share/simpilot/runner"),
        // .build/<platform>/<configuration>/simpilot
        prefix.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Runner")]
        .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SimPilotRunner.xcodeproj").path) }
let support = URL.applicationSupportDirectory.appendingPathComponent("SimPilot/runner")
let registry = cli.claims.registry
cli.ui = RunnerSimulatorUI(
    runners: RunnerStore(sources: sources, directory: support),
    simctl: cli.claims.service.simctl,
    lastApp: { SessionStore(registry: registry).load($0).app })

let output = await cli.run(Array(CommandLine.arguments.dropFirst()))
print(output.text)
exit(output.status)
