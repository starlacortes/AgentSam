import AgentSamCore
import Foundation
import NIOCore
import Vapor

/// Live chat updates as Server-Sent Events: `GET /api/conversations/:id/live`.
///
/// The stream opens with a `snapshot` (the whole chat), then sends `message` with each changed
/// message, `actions` when the chat's approval requests change, and `done` with the final reply
/// when the running reply ends, after which it closes. A comment line every 15 seconds keeps
/// proxies from closing a quiet stream. Only the chat's owner can open it. The web app falls back
/// to polling the chat whenever this stream can't connect or drops.
func liveChatRoutes(_ api: RoutesBuilder, ctx: ServerContext) {
    api.get("conversations", ":id", "live") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let id = try req.conversationID
        guard let watch = try await ctx.conversations.watch(id: id, ownerID: owner) else { throw ConversationError.notFound }
        let store = ctx.conversations
        let snapshot = watch.conversation
        let events = watch.events
        let token = watch.token

        var headers = HTTPHeaders()
        headers.replaceOrAdd(name: .contentType, value: "text/event-stream; charset=utf-8")
        headers.replaceOrAdd(name: .cacheControl, value: "no-cache, no-transform")
        // Nginx-style proxies otherwise hold the stream back until it ends.
        headers.replaceOrAdd(name: "X-Accel-Buffering", value: "no")
        // Compression buffers small writes, which would delay every update.
        headers.responseCompression = .disable
        let response = Response(status: .ok, headers: headers)
        response.body = .init(managedAsyncStream: { writer in
            defer { Task { await store.unwatch(id: id, token: token) } }
            let stillRunning: @Sendable () async -> Bool = {
                (try? await store.get(id: id, ownerID: owner))?.messages.contains { $0.status == .running } ?? false
            }
            try await LiveChatStream.run(snapshot: snapshot, events: events, heartbeat: 15, stillRunning: stillRunning) { chunk in
                try await writer.write(.buffer(ByteBuffer(string: chunk)))
            }
        })
        return response
    }
}

enum LiveChatStream {
    /// Writes the snapshot, then each event, with a heartbeat while it is quiet. Returns once the
    /// reply is done (or the chat had nothing running), or when a write fails because the client left.
    static func run(snapshot: Conversation, events: AsyncStream<LiveChatEvent>, heartbeat: TimeInterval, stillRunning: @escaping @Sendable () async -> Bool = { true }, write: @escaping @Sendable (String) async throws -> Void) async throws {
        var sequence = 0
        func next() -> Int { sequence += 1; return sequence }
        // Ask the browser to reconnect after 2 seconds if the connection drops.
        try await write("retry: 2000\n\n")
        try await write(frame(event: "snapshot", id: next(), json: encode(snapshot)))
        guard snapshot.messages.contains(where: { $0.status == .running }) else {
            try await write(frame(event: "done", id: next(), json: "null"))
            return
        }
        // One sequence for both the events and the heartbeat, so writes never overlap.
        let (merged, continuation) = AsyncStream<LiveChatEvent?>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let forward = Task {
            for await event in events { continuation.yield(event) }
            continuation.finish()
        }
        let beat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(heartbeat * 1_000_000_000))
                if Task.isCancelled { break }
                continuation.yield(nil)
            }
        }
        defer {
            forward.cancel()
            beat.cancel()
            continuation.finish()
        }
        for await item in merged {
            switch item {
            case nil:
                // A reply that ended without a `done` (for example after a restart) closes the stream.
                guard await stillRunning() else {
                    try await write(frame(event: "done", id: next(), json: "null"))
                    return
                }
                try await write(": ping\n\n")
            case .message(let message)?:
                try await write(frame(event: "message", id: next(), json: encode(message)))
            case .actions?:
                try await write(frame(event: "actions", id: next(), json: "null"))
            case .done(let message)?:
                try await write(frame(event: "done", id: next(), json: encode(message)))
                return
            }
        }
    }

    static func frame(event: String, id: Int, json: String) -> String {
        // JSON from the encoder has no raw newlines, so it fits on one data line.
        "id: \(id)\nevent: \(event)\ndata: \(json)\n\n"
    }

    static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? Request.jsonEncoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }
}
