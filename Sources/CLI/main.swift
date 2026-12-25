import Foundation

let environment = ProcessInfo.processInfo.environment
let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let cli = AgentCLI(
    claims: ClaimService(
        service: SimulatorService(simctl: ProcessSimctlExecutor()),
        registry: .standard(environment: environment)),
    owner: Owner.resolve(environment: environment, directory: directory),
    directory: directory)

let output = await cli.run(Array(CommandLine.arguments.dropFirst()))
print(output.json)
exit(output.status)
