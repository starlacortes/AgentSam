import XCTest
@testable import AgentSamCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class StreamingTests: XCTestCase {
    func testSSEParserHandlesSplitChunksAndCRLF() {
        var parser = SSEParser()
        var events = parser.feed(Data("event: content_block_delta\r\ndata: {\"a\"".utf8))
        XCTAssertTrue(events.isEmpty)
        events = parser.feed(Data(":1}\r\n\r\n: keep-alive\n\ndata: [DONE]\n\n".utf8))
        XCTAssertEqual(events, [
            SSEEvent(event: "content_block_delta", data: "{\"a\":1}"),
            SSEEvent(event: nil, data: "[DONE]"),
        ])
    }

    func testSSEParserJoinsMultipleDataLines() {
        var parser = SSEParser()
        let events = parser.feed(Data("data: one\ndata: two\n\n".utf8))
        XCTAssertEqual(events, [SSEEvent(event: nil, data: "one\ntwo")])
    }

    func testAnthropicAccumulatorBuildsTextAndToolCall() {
        var accumulator = AnthropicStreamAccumulator()
        var streamed = ""
        let payloads = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":12,"output_tokens":1}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"text"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t1","name":"web_search"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"q\":"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\"swift\"}"}}"#,
            #"{"type":"message_delta","usage":{"output_tokens":9}}"#,
            #"{"type":"ping"}"#,
        ]
        for payload in payloads { if let text = accumulator.consume(payload) { streamed += text } }
        let message = accumulator.message()
        XCTAssertEqual(streamed, "Hello")
        XCTAssertEqual(message.content, "Hello")
        XCTAssertEqual(message.tool_calls?.first?.id, "t1")
        XCTAssertEqual(message.tool_calls?.first?.function.name, "web_search")
        XCTAssertEqual(message.tool_calls?.first?.function.arguments, #"{"q":"swift"}"#)
        XCTAssertEqual(accumulator.inputTokens, 12)
        XCTAssertEqual(accumulator.outputTokens, 9)
    }

    func testAccumulatorsReportCachedPromptTokens() {
        var anthropic = AnthropicStreamAccumulator()
        _ = anthropic.consume(#"{"type":"message_start","message":{"usage":{"input_tokens":20,"cache_read_input_tokens":900,"cache_creation_input_tokens":80,"output_tokens":1}}}"#)
        XCTAssertEqual(anthropic.inputTokens, 1_000, "input stays the total, cached tokens included")
        XCTAssertEqual(anthropic.cachedInputTokens, 900)

        var openAI = OpenAIStreamAccumulator()
        _ = openAI.consume(#"{"choices":[],"usage":{"prompt_tokens":500,"completion_tokens":7,"prompt_tokens_details":{"cached_tokens":384}}}"#)
        XCTAssertEqual(openAI.inputTokens, 500)
        XCTAssertEqual(openAI.cachedInputTokens, 384)

        var deepSeek = OpenAIStreamAccumulator()
        _ = deepSeek.consume(#"{"choices":[],"usage":{"prompt_tokens":500,"completion_tokens":7,"prompt_cache_hit_tokens":448,"prompt_cache_miss_tokens":52}}"#)
        XCTAssertEqual(deepSeek.cachedInputTokens, 448)
    }

    func testAnthropicAccumulatorReportsMidStreamError() {
        var accumulator = AnthropicStreamAccumulator()
        _ = accumulator.consume(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        XCTAssertEqual(accumulator.errorMessage, "Overloaded")
    }

    func testOpenAIAccumulatorBuildsTextAndToolCall() {
        var accumulator = OpenAIStreamAccumulator()
        var streamed = ""
        let payloads = [
            #"{"choices":[{"delta":{"role":"assistant","content":"Hi "}}]}"#,
            #"{"choices":[{"delta":{"content":"there"}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"web_fetch","arguments":"{\"url\":"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"x\"}"}}]}}]}"#,
            #"{"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":7}}"#,
            "[DONE]",
        ]
        for payload in payloads { if let text = accumulator.consume(payload) { streamed += text } }
        let message = accumulator.message()
        XCTAssertEqual(streamed, "Hi there")
        XCTAssertEqual(message.content, "Hi there")
        XCTAssertEqual(message.tool_calls?.first?.function.name, "web_fetch")
        XCTAssertEqual(message.tool_calls?.first?.function.arguments, #"{"url":"x"}"#)
        XCTAssertEqual(accumulator.inputTokens, 5)
        XCTAssertEqual(accumulator.outputTokens, 7)
    }

    func testPartialTextStreamDeliversLatestTextAfterBurst() async throws {
        let received = Received()
        let stream = PartialTextStream(interval: 0.02) { text in await received.add(text) }
        for piece in ["a", "b", "c", "d"] { stream.handler(piece) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let all = await received.values
        XCTAssertEqual(all.last, "abcd")
        XCTAssertLessThan(all.count, 4, "a burst should be coalesced")
    }
}

private actor Received {
    private(set) var values: [String] = []
    func add(_ value: String) { values.append(value) }
}

/// Serves canned bytes in small chunks so the delegate path sees events split mid-line.
private final class ChunkedSSEProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var chunks: [String] = []
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lastBody = request.httpBody ?? request.httpBodyStream.flatMap { stream in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks { client?.urlProtocol(self, didLoad: Data(chunk.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Fails the first requests with a network error, then serves the canned bytes.
private final class DroppingSSEProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var failuresLeft = 0
    nonisolated(unsafe) static var failure = URLError(.networkConnectionLost)
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var chunks: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests += 1
        if Self.failuresLeft > 0 {
            Self.failuresLeft -= 1
            client?.urlProtocol(self, didFailWithError: Self.failure)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks { client?.urlProtocol(self, didLoad: Data(chunk.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class StreamingClientTests: XCTestCase {
    private func client() -> AnthropicClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedSSEProtocol.self]
        return AnthropicClient(session: URLSession(configuration: config))
    }

    private let provider = ProviderConfig(id: "a", name: "A", kind: .anthropic, baseURL: "https://example.test", models: ["m"])

    func testAnthropicStreamsDeltasAndReturnsFullReply() async throws {
        ChunkedSSEProtocol.status = 200
        ChunkedSSEProtocol.chunks = [
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":3}}}\n\nevent: content_block_start\ndata: {\"type\":\"content_bl",
            "ock_start\",\"index\":0,\"content_block\":{\"type\":\"text\"}}\n\nevent: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hello\"}}\n\n",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\", world\"}}\n\nevent: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":4}}\n\n",
        ]
        let deltas = Received()
        let reply = try await client().complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { delta in
            Task { await deltas.add(delta) }
        })
        XCTAssertEqual(reply.message.content, "Hello, world")
        XCTAssertEqual(reply.inputTokens, 3)
        XCTAssertEqual(reply.outputTokens, 4)
        try await Task.sleep(nanoseconds: 50_000_000)
        let seen = await deltas.values.sorted()
        XCTAssertEqual(seen, [", world", "Hello"])
        let body = String(decoding: ChunkedSSEProtocol.lastBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("\"stream\":true"))
    }

    func testNonStreamingRequestDoesNotAskForStream() async throws {
        let wire = AnthropicClient.WireRequest(model: "m", system: AnthropicClient.systemBlocks("s"), messages: [], tools: nil, max_tokens: 1, temperature: nil, stream: nil)
        let json = String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
        XCTAssertFalse(json.contains("stream"))
    }

    /// The final "answer now" call keeps the tool list (so the request's cached prefix holds) and
    /// switches calls off with tool_choice instead of dropping the tools.
    func testAnswerNowCallKeepsToolsButForbidsCalls() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedSSEProtocol.self]
        let llm = LLMClient(session: URLSession(configuration: config))
        let tools = [APIToolDef(name: "chat_list_files", description: "List files", parameters: .object(["type": .string("object")]))]
        ChunkedSSEProtocol.status = 200

        ChunkedSSEProtocol.chunks = ["data: {\"choices\":[{\"delta\":{\"content\":\"Done.\"}}]}\n\ndata: [DONE]\n\n"]
        let openAI = ProviderConfig(id: "o", name: "O", kind: .openAICompatible, baseURL: "https://example.test/v1", models: ["m"])
        let reply = try await llm.complete(provider: openAI, key: "k", model: "m", system: "s", messages: [.user("hi")], tools: tools, allowToolCalls: false, onDelta: { _ in })
        XCTAssertEqual(reply.message.content, "Done.")
        var body = String(decoding: ChunkedSSEProtocol.lastBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#""tool_choice":"none""#), body)
        XCTAssertTrue(body.contains("chat_list_files"))
        _ = try await llm.complete(provider: openAI, key: "k", model: "m", system: "s", messages: [.user("hi")], tools: tools, onDelta: { _ in })
        body = String(decoding: ChunkedSSEProtocol.lastBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#""tool_choice":"auto""#), body)

        ChunkedSSEProtocol.chunks = [
            "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\"}}\n\nevent: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Done.\"}}\n\n",
        ]
        _ = try await llm.complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], tools: tools, allowToolCalls: false, onDelta: { _ in })
        body = String(decoding: ChunkedSSEProtocol.lastBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains(#""tool_choice":{"type":"none"}"#), body)
        XCTAssertTrue(body.contains("chat_list_files"))
    }

    func testAnthropicRequestMarksCacheBreakpoints() throws {
        let messages = AnthropicClient.withCacheBreakpoint(AnthropicClient.translate(messages: [.user("first"), .assistant("reply"), .user("second")]))
        let wire = AnthropicClient.WireRequest(model: "m", system: AnthropicClient.systemBlocks("stable"), messages: messages, tools: nil, max_tokens: 1, temperature: nil, stream: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(wire), as: UTF8.self)
        XCTAssertTrue(json.contains(#""system":[{"cache_control":{"type":"ephemeral"},"text":"stable","type":"text"}]"#))
        XCTAssertTrue(json.contains(#"{"cache_control":{"type":"ephemeral"},"text":"second","type":"text"}"#))
        XCTAssertTrue(json.contains(#"{"text":"first","type":"text"}"#), "only the last message carries a breakpoint")
        XCTAssertNil(AnthropicClient.systemBlocks(""))
    }

    func testStreamingHTTPErrorSurfacesWithoutRetryForClientErrors() async {
        ChunkedSSEProtocol.status = 401
        ChunkedSSEProtocol.chunks = ["{\"error\":{\"message\":\"bad key\"}}"]
        do {
            _ = try await client().complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
            XCTFail("expected an error")
        } catch let error as LLMError {
            XCTAssertEqual(error.statusCode, 401)
            XCTAssertTrue(error.message.contains("bad key"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    private static let helloChunks = [
        "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":3}}}\n\nevent: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\"}}\n\n",
        "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hello\"}}\n\n",
    ]

    private func sharedClient() -> LLMClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedSSEProtocol.self]
        return LLMClient(session: URLSession(configuration: config))
    }

    /// One client keeps one streaming session for all its calls, so the provider connection is reused.
    func testOneClientStreamsCallAfterCallOnItsSharedSession() async throws {
        ChunkedSSEProtocol.status = 200
        ChunkedSSEProtocol.chunks = Self.helloChunks
        let client = sharedClient()
        for _ in 0..<3 {
            let reply = try await client.complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
            XCTAssertEqual(reply.message.content, "Hello")
            XCTAssertEqual(reply.inputTokens, 3)
        }
    }

    func testSharedSessionKeepsCallsApartWhenTheyRunTogether() async throws {
        ChunkedSSEProtocol.status = 200
        ChunkedSSEProtocol.chunks = Self.helloChunks
        let client = sharedClient()
        let provider = self.provider
        let answers = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await client.complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in }).message.content ?? ""
                }
            }
            var all: [String] = []
            for try await answer in group { all.append(answer) }
            return all
        }
        XCTAssertEqual(answers, Array(repeating: "Hello", count: 6))
    }

    func testSharedSessionSurfacesAnHTTPErrorAndStillWorksAfter() async throws {
        ChunkedSSEProtocol.status = 400
        ChunkedSSEProtocol.chunks = ["{\"error\":\"bad request\"}"]
        let client = sharedClient()
        do {
            _ = try await client.complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
            XCTFail("a 400 should throw")
        } catch let error as LLMError {
            XCTAssertEqual(error.statusCode, 400)
        }
        ChunkedSSEProtocol.status = 200
        ChunkedSSEProtocol.chunks = Self.helloChunks
        let reply = try await client.complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
        XCTAssertEqual(reply.message.content, "Hello")
    }

    private func droppingClient() -> LLMClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DroppingSSEProtocol.self]
        return LLMClient(session: URLSession(configuration: config))
    }

    /// A kept-open connection can be closed by the provider between calls; that must not fail the reply.
    func testAConnectionDroppedBeforeAnyTextIsTriedAgain() async throws {
        DroppingSSEProtocol.chunks = Self.helloChunks
        DroppingSSEProtocol.failure = URLError(.networkConnectionLost)
        DroppingSSEProtocol.failuresLeft = 1
        DroppingSSEProtocol.requests = 0
        let reply = try await droppingClient().complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
        XCTAssertEqual(reply.message.content, "Hello")
        XCTAssertEqual(DroppingSSEProtocol.requests, 2)
    }

    func testATimeoutIsNotTriedAgain() async throws {
        DroppingSSEProtocol.chunks = Self.helloChunks
        DroppingSSEProtocol.failure = URLError(.timedOut)
        DroppingSSEProtocol.failuresLeft = 1
        DroppingSSEProtocol.requests = 0
        do {
            _ = try await droppingClient().complete(provider: provider, key: "k", model: "m", system: "s", messages: [.user("hi")], onDelta: { _ in })
            XCTFail("a timeout should throw")
        } catch let error as LLMError {
            XCTAssertTrue(error.message.hasPrefix("Network error"), error.message)
        }
        XCTAssertEqual(DroppingSSEProtocol.requests, 1)
        DroppingSSEProtocol.failuresLeft = 0
    }

    func testNetworkFailureAfterTextIsNotRetryable() {
        XCTAssertTrue(StreamFailure.network(URLError(.networkConnectionLost), delivered: false).retryable)
        XCTAssertFalse(StreamFailure.network(URLError(.networkConnectionLost), delivered: true).retryable)
        XCTAssertFalse(StreamFailure.network(URLError(.timedOut), delivered: false).retryable)
        XCTAssertFalse(StreamFailure.network(URLError(.cancelled), delivered: false).retryable)
        XCTAssertFalse(StreamFailure.network(LLMError(message: "other"), delivered: false).retryable)
    }
}
