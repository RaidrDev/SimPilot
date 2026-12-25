import Foundation

let environment = ProcessInfo.processInfo.environment
let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
var cli = AgentCLI(
    claims: ClaimService(
        service: SimulatorService(simctl: ProcessSimctlExecutor()),
        registry: .standard(environment: environment)),
    owner: Owner.resolve(environment: environment, directory: directory),
    directory: directory)

cli.ui = AccessibilitySimulatorUI()

let output = await cli.run(Array(CommandLine.arguments.dropFirst()))
print(output.text)
exit(output.status)
