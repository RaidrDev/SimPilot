/// Simulator.app titles its windows `iPhone 17 Pro – iOS 26.2`, or with the device name alone.
enum SimulatorWindowTitle {
    static func device(for title: String, in devices: [SimDevice]) -> SimDevice? {
        let booted = devices.filter(\.isBooted)
        if let exact = booted.first(where: { title == "\($0.name) – \($0.runtimeName)" }) { return exact }
        // By name only when that is unambiguous.
        let named = booted.filter { title == $0.name || title.hasPrefix("\($0.name) – ") }
        return named.count == 1 ? named[0] : nil
    }
}
