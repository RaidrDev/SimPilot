import Foundation

struct ClaimError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Hands simulators out to whoever asks, one owner each.
struct ClaimService: Sendable {
    /// Devices SimPilot creates carry this, and nothing without it is ever deleted.
    static let temporaryPrefix = "SimPilot "

    let service: SimulatorService
    let registry: ClaimRegistry
    var now: @Sendable () -> Date = { Date() }

    /// The owner's simulator: the one it already has, the one it names, or a new temporary one.
    func claim(
        owner: String, device query: String? = nil, deviceType: String? = nil, purpose: String? = nil
    ) async throws -> (Claim, SimDevice) {
        try await registry.update { claims in
            let devices = try await service.devices()
            claims.removeAll { claim in !devices.contains { $0.udid == claim.udid } }

            if let query {
                let device = try Self.find(query, in: devices)
                if let other = claims.first(where: { $0.udid == device.udid && $0.owner != owner }),
                   !other.isStale(now: now()) {
                    throw ClaimError(message: "\(device.name) is in use by \(other.ownerLabel).")
                }
                // Keeps "temporary" through a takeover, so the device is still cleaned up.
                let temporary = claims.contains { $0.udid == device.udid && $0.temporary }
                claims.removeAll { $0.udid == device.udid }
                let claim = Claim(udid: device.udid, owner: owner, purpose: purpose,
                                  temporary: temporary, lastUsed: now())
                claims.append(claim)
                return (claim, device)
            }
            if deviceType == nil, let index = claims.lastIndex(where: { $0.owner == owner }),
               let device = devices.first(where: { $0.udid == claims[index].udid }) {
                claims[index].lastUsed = now()
                return (claims[index], device)
            }
            let device = try await service.create(
                name: Self.temporaryPrefix + Owner.label(of: owner), deviceType: deviceType)
            let claim = Claim(udid: device.udid, owner: owner, purpose: purpose,
                              temporary: true, lastUsed: now())
            claims.append(claim)
            return (claim, device)
        }
    }

    /// The device a command acts on, refusing one that someone else holds.
    func device(owner: String, query: String?, force: Bool) async throws -> SimDevice {
        let devices = try await service.devices()
        return try await registry.update { claims in
            let device: SimDevice
            if let query {
                device = try Self.find(query, in: devices)
            } else if let claim = claims.last(where: { $0.owner == owner }),
                      let mine = devices.first(where: { $0.udid == claim.udid }) {
                device = mine
            } else {
                throw ClaimError(message: "You have no simulator. Run `simpilot claim` first, or pass --device.")
            }
            if let index = claims.firstIndex(where: { $0.udid == device.udid }) {
                if claims[index].owner == owner {
                    claims[index].lastUsed = now()
                } else if !force, !claims[index].isStale(now: now()) {
                    throw ClaimError(message: "\(device.name) is in use by \(claims[index].ownerLabel). Pass --force to act on it anyway.")
                }
            }
            return device
        }
    }

    /// Ends the claims that match, deleting the devices SimPilot had created for them.
    @discardableResult
    func release(where matches: @Sendable (Claim) -> Bool) async throws -> [Claim] {
        try await registry.update { claims in
            let ending = claims.filter(matches)
            guard !ending.isEmpty else { return [] }
            let devices = try await service.devices()
            for claim in ending {
                if claim.temporary,
                   let device = devices.first(where: { $0.udid == claim.udid }),
                   device.name.hasPrefix(Self.temporaryPrefix) {
                    if !device.isShutdown { try await service.shutdown(device.udid) }
                    try await service.delete(device.udid)
                }
                claims.removeAll { $0.udid == claim.udid }
            }
            return ending
        }
    }

    /// Releases what was abandoned.
    @discardableResult
    func collectGarbage() async throws -> [Claim] {
        let date = now()
        return try await release { $0.isStale(now: date) }
    }

    /// By UDID, or by a name only one device has.
    static func find(_ query: String, in devices: [SimDevice]) throws -> SimDevice {
        if let device = devices.first(where: { $0.udid.caseInsensitiveCompare(query) == .orderedSame }) {
            return device
        }
        let named = devices.filter { $0.isAvailable && $0.name == query }
        if named.count == 1 { return named[0] }
        throw ClaimError(message: named.isEmpty
            ? "No simulator matches “\(query)”."
            : "Several simulators are called “\(query)”; use the UDID.")
    }
}
