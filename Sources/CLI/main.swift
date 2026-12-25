import Foundation

let environment = ProcessInfo.processInfo.environment
let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
var cli = AgentCLI(
    claims: ClaimService(
        service: SimulatorService(simctl: ProcessSimctlExecutor()),
        registry: .standard(environment: environment)),
    owner: Owner.resolve(environment: environment, directory: directory),
    directory: directory)

// SimPilot.app carries the runner's sources beside this command, which may be run through a link.
let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
let sources = environment["SIMPILOT_RUNNER_SOURCES"].map { URL(fileURLWithPath: $0) }
    // Inside the app, or installed by `install.sh`.
    ?? ["Resources/Runner", "share/simpilot/runner"]
        .map { executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent($0) }
        .first { FileManager.default.fileExists(atPath: $0.path) }
let support = URL.applicationSupportDirectory.appendingPathComponent("SimPilot/runner")
let registry = cli.claims.registry
cli.ui = RunnerSimulatorUI(
    runners: RunnerStore(sources: sources, directory: support),
    simctl: cli.claims.service.simctl,
    lastApp: { SessionStore(registry: registry).load($0).app })

let output = await cli.run(Array(CommandLine.arguments.dropFirst()))
print(output.text)
exit(output.status)
