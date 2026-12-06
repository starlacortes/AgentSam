import Vapor
import AgentSamCore
import Foundation

struct MachineLimitsBody: Content {
    var allowedFolders: [String]
    var maxTimeoutSeconds: Int?
}

struct MachineEntryView: Content {
    var key: String
    var title: String
    var location: String
    /// True for the machine this person's own Ada works on.
    var mine: Bool
    var paused: Bool
    var limits: MachineLimitsBody
    var reachable: Bool?
    var checkedAt: Date?
    var problem: String?
    var warnings: [String]
    var card: [String]
}

struct MachinesView: Content {
    var killed: Bool
    var killedBy: String?
    var killedAt: Date?
    var canKill: Bool
    var canLimit: Bool
    var machines: [MachineEntryView]
}

struct MachineSwitchBody: Content {
    var on: Bool
    var key: String?
}

struct MachineLimitsUpdate: Content {
    var key: String?
    var allowedFolders: [String]
    var maxTimeoutSeconds: Int?
}

/// Limits, the pause and the kill switch for Ada's machines. The kill switch is a plain button in
/// Settings (it works on a phone): everything stops at once and nothing runs until an admin turns it back on.
func machineSafetyRoutes(_ api: RoutesBuilder, ctx: ServerContext) {
    /// The machines this person sees: the operator machine for admins and the shared token, and the one their own Ada works on.
    @Sendable func visibleMachines(_ principal: Principal) async -> [(machine: Workstation, mine: Bool)] {
        var found: [(machine: Workstation, mine: Bool)] = []
        let owner = principal.conversationOwnerID
        let own = await ctx.access.workstationFor(owner)
        if principal.isAdmin, let operatorMachine = ctx.access.workstation, await operatorMachine.enabled {
            found.append((machine: operatorMachine, mine: own == nil || own === operatorMachine))
        }
        if let own, await own.enabled, !found.contains(where: { $0.machine === own }) { found.append((machine: own, mine: true)) }
        return found
    }

    @Sendable func view(_ principal: Principal) async -> MachinesView {
        var state = MachineSafetyState()
        if let safety = (await ctx.access.workstation?.safetyStore()) { state = await safety.state() }
        var entries: [MachineEntryView] = []
        for (machine, mine) in await visibleMachines(principal) {
            let key = await machine.limitsKey
            let limits = await machine.currentLimits()
            let health = await machine.cachedHealth
            let config = await machine.config
            let location = await machine.location
            let who = config.privateUser ? "only this person" : "admins and the server's own token"
            entries.append(MachineEntryView(
                key: key, title: config.name ?? key, location: location, mine: mine,
                paused: state.pausedMachines.contains(key),
                limits: MachineLimitsBody(allowedFolders: limits.allowedFolders, maxTimeoutSeconds: limits.maxTimeoutSeconds),
                reachable: health?.reachable, checkedAt: health?.checkedAt, problem: health?.problem, warnings: health?.warnings ?? [],
                card: MachineCard.lines(name: config.name, address: config.ssh?.destination ?? "this server", health: health, limits: limits, who: who)
            ))
        }
        return MachinesView(killed: state.killed, killedBy: state.killedBy, killedAt: state.killedAt, canKill: principal.isAdmin, canLimit: principal.isAdmin, machines: entries)
    }

    api.get("access", "machines") { req async throws -> Response in
        try req.json(await view(try req.requirePrincipal()))
    }

    // A fresh health check of the machines this person sees.
    api.post("access", "machines", "check") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        for (machine, _) in await visibleMachines(principal) { _ = await machine.probe(force: true) }
        return try req.json(await view(principal))
    }

    api.post("access", "machines", "kill") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        guard principal.isAdmin else { throw Abort(.forbidden, reason: "Only admins can use the kill switch.") }
        guard let safety = (await ctx.access.workstation?.safetyStore()) else { throw Abort(.notFound, reason: "Workstation access is off on this server.") }
        let body = try req.decodeJSON(MachineSwitchBody.self)
        await safety.setKilled(body.on, by: principal.name)
        var stopped = 0
        if body.on { stopped = await ctx.access.stopAllJobs() }
        await ctx.access.audit.record(ownerID: principal.conversationOwnerID, action: body.on ? "machines.kill" : "machines.resume", detail: body.on ? "\(principal.name); \(stopped) job(s) stopped" : principal.name)
        return try req.json(await view(principal))
    }

    api.post("access", "machines", "pause") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        guard let safety = (await ctx.access.workstation?.safetyStore()) else { throw Abort(.notFound, reason: "Workstation access is off on this server.") }
        let body = try req.decodeJSON(MachineSwitchBody.self)
        // A person can pause only the machine their own Ada works on; admins can pause any they see.
        let allowed = await visibleMachines(principal).filter { principal.isAdmin || $0.mine }
        var target: Workstation?
        for entry in allowed {
            if await entry.machine.limitsKey == body.key { target = entry.machine }
        }
        guard let target else { throw Abort(.forbidden, reason: "You can only pause your own machine.") }
        await safety.setPaused(body.on, machine: await target.limitsKey)
        if body.on { _ = await target.stopAllJobs() }
        await ctx.access.audit.record(ownerID: principal.conversationOwnerID, action: body.on ? "machines.pause" : "machines.unpause", detail: await target.limitsKey)
        return try req.json(await view(principal))
    }

    api.put("access", "machines", "limits") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        guard principal.isAdmin else { throw Abort(.forbidden, reason: "Only admins can set machine limits.") }
        guard let safety = (await ctx.access.workstation?.safetyStore()) else { throw Abort(.notFound, reason: "Workstation access is off on this server.") }
        let body = try req.decodeJSON(MachineLimitsUpdate.self)
        var key = body.key ?? MachineSafetyStore.allMachines
        if key != MachineSafetyStore.allMachines {
            var known = false
            for entry in await visibleMachines(principal) {
                if await entry.machine.limitsKey == key { known = true }
            }
            if !known { key = "" }
        }
        guard !key.isEmpty else { throw Abort(.badRequest, reason: "That machine is not known.") }
        let limits = MachineLimits(allowedFolders: body.allowedFolders, maxTimeoutSeconds: body.maxTimeoutSeconds)
        await safety.setLimits(limits, machine: key)
        await ctx.access.audit.record(ownerID: principal.conversationOwnerID, action: "machines.limits", detail: "\(key): \(limits.normalized.allowedFolders.count) folder(s), timeout \(limits.normalized.maxTimeoutSeconds.map(String.init) ?? "default")")
        return try req.json(await view(principal))
    }
}
