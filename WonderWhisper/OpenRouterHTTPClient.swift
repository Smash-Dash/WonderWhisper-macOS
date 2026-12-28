import Foundation
import OSLog

struct OpenRouterHTTPClient {
    let apiKeyProvider: () -> String?
    private let customSession: URLSession?
    private let retryBaseDelay: TimeInterval
    /// Also receives each chat request's network timings (they are always logged).
    private let metricsSink: OpenRouterMetricsCollector.Sink?
    /// Where the models that refuse "reasoning off" are remembered (`ChatReasoningSupport`).
    private let reasoningDefaults: UserDefaults
    private let keyWarmth: OpenRouterKeyWarmth
    static let log = OSLog(subsystem: AppConfig.bundleIdentifier, category: "OpenRouter")

    init(
        apiKeyProvider: @escaping () -> String?,
        session: URLSession? = nil,
        retryBaseDelay: TimeInterval = 0.5,
        metricsSink: OpenRouterMetricsCollector.Sink? = nil,
        reasoningDefaults: UserDefaults = AppConfig.defaults,
        keyWarmth: OpenRouterKeyWarmth = .shared
    ) {
        self.apiKeyProvider = apiKeyProvider
        self.customSession = session
        self.retryBaseDelay = retryBaseDelay
        self.metricsSink = metricsSink
        self.reasoningDefaults = reasoningDefaults
        self.keyWarmth = keyWarmth
    }

    /// The longest any one request on the shared session may take, whatever it is doing.
    /// Each request enforces its own timeout; this is only the backstop behind them, and
    /// URLSession applies it to the whole response, a healthy stream included. A streamed
    /// dictation cleanup is limited by silence and not by length (`ChatStreamDeadlines`), so
    /// the backstop stays far above the longest answer one can produce.
    static let sessionResourceLimit: TimeInterval = 3_600

    static let session: URLSession = {
        let cfg = NetworkConfiguration.createConfiguration(timeout: 15, maxConnections: 8)
        cfg.timeoutIntervalForResource = sessionResourceLimit
        return URLSession(configuration: cfg)
    }()

    /// Opens the connection a request to `url` will use, ahead of that request (see
    /// `ConnectionPrewarmer`). Only the shared session is warmed: an injected one belongs to
    /// a test or to a caller with its own connections.
    func prewarm(_ url: URL) {
        guard customSession == nil else { return }
        ConnectionPrewarmer.shared.warm(url) { Self.session }
    }

    /// Uses the key once ahead of a request to `url`, on the session that request will use, when
    /// OpenRouter has not seen it lately (see `OpenRouterKeyWarmth`).
    func warmKey(for url: URL) {
        let client = self
        keyWarmth.warm(for: url, key: { client.apiKeyProvider() }) { client.customSession ?? Self.session }
    }

    func cancelKeyWarmUp() { keyWarmth.cancel() }

    /// How a request to `url` would find the key now; nil when it does not go to OpenRouter.
    func keyState(for url: URL) -> OpenRouterKeyWarmth.State? {
        keyWarmth.state(for: url, key: apiKeyProvider())
    }

    /// The key that `request` was sent with, which may have been changed in Settings since.
    private static func key(in request: URLRequest) -> String? {
        request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
    }

    private func authHeader() throws -> String {
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ProviderError.missingAPIKey }
        return "Bearer \(key)"
    }

    /// Key and app headers; a local model server gets neither.
    private func setGatewayHeaders(on req: inout URLRequest, local: Bool) throws {
        guard !local else { return }
        req.setValue(try authHeader(), forHTTPHeaderField: "Authorization")
        req.setValue(AppConfig.openrouterTitle, forHTTPHeaderField: "X-Title")
        req.setValue(AppConfig.openrouterReferer, forHTTPHeaderField: "Referer")
    }

    // Fetch full model information from OpenRouter
    func fetchModels() async throws -> [OpenRouterModel] {
        var req = URLRequest(url: AppConfig.openrouterModels, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "GET"
        // Authorization is optional for /models; include if we have a key
        if let key = apiKeyProvider(), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.setValue(AppConfig.openrouterTitle, forHTTPHeaderField: "X-Title")
        req.setValue(AppConfig.openrouterReferer, forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await Self.session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.networkError("No HTTP response") }
        guard (200...299).contains(http.statusCode) else { throw ProviderError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "<no body>") }
        
        let decoder = JSONDecoder()
        let response = try decoder.decode(OpenRouterModelsResponse.self, from: data)
        return response.data
    }

    /// Vercel AI Gateway catalog, mapped into the same `OpenRouterModel` shape with
    /// `vercel:`-prefixed IDs. `/v1/models` is public and — unlike OpenRouter — rejects a
    /// request carrying an invalid Authorization header, so no key is ever sent here.
    func fetchVercelModels() async throws -> [OpenRouterModel] {
        var req = URLRequest(url: AppConfig.vercelGatewayModels,
                             cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: 15)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await Self.session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.networkError("No HTTP response") }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "<no body>")
        }
        return try JSONDecoder().decode(VercelModelsResponse.self, from: data).asOpenRouterModels
    }

    func fetchTranscriptionModels() async throws -> [OpenRouterModel] {
        guard var components = URLComponents(url: AppConfig.openrouterModels, resolvingAgainstBaseURL: false) else {
            throw ProviderError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "output_modalities", value: "transcription")]
        guard let url = components.url else { throw ProviderError.invalidURL }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "GET"
        if let key = apiKeyProvider(), !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        req.setValue(AppConfig.openrouterTitle, forHTTPHeaderField: "X-Title")
        req.setValue(AppConfig.openrouterReferer, forHTTPHeaderField: "Referer")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await Self.session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw ProviderError.networkError("No HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderError.http(
                status: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? "<no body>"
            )
        }

        let response = try JSONDecoder().decode(OpenRouterModelsResponse.self, from: data)
        return response.data
    }

    struct ChatRequest: Encodable {
        struct Message: Encodable {
            struct ContentBlock: Encodable {
                struct ImageURL: Encodable { let url: String; let detail: String? }
                let type: String
                let text: String?
                let image_url: ImageURL?
            }

            enum Content: Encodable {
                case text(String)
                case blocks([ContentBlock])

                func encode(to encoder: Encoder) throws {
                    var container = encoder.singleValueContainer()
                    switch self {
                    case .text(let value):
                        try container.encode(value)
                    case .blocks(let parts):
                        try container.encode(parts)
                    }
                }
            }

            let role: String
            let content: Content

            init(role: String, text: String, attachment: LLMImageAttachment?) {
                self.role = role
                if let attachment {
                    var blocks: [ContentBlock] = []
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        blocks.append(.init(type: "text", text: text, image_url: nil))
                    }
                    let base64 = attachment.data.base64EncodedString()
                    let url = "data:\(attachment.mimeType);base64,\(base64)"
                    let imageURL = ContentBlock.ImageURL(url: url, detail: attachment.detail.rawValue)
                    blocks.append(.init(type: "image_url", text: nil, image_url: imageURL))
                    self.content = .blocks(blocks)
                } else {
                    self.content = .text(text)
                }
            }
        }
        /// OpenRouter's provider routing. `order` replaces its sorting, so the two are never sent
        /// together. A slug may name a tier (`fireworks/ultrafast`), which also opts into it.
        struct ProviderOptions: Encodable, Equatable {
            var sort: String?
            /// Tried in this order, then every other provider of the model.
            var order: [String]?
            /// No other provider is ever used.
            var only: [String]?
            var ignore: [String]?
        }
        struct ReasoningOptions: Encodable {
            static let disabled = ReasoningOptions(effort: "none", enabled: nil, exclude: true)

            let effort: String?
            let enabled: Bool?
            let exclude: Bool?

            init(effort: String? = nil, enabled: Bool? = nil, exclude: Bool? = nil) {
                self.effort = effort
                self.enabled = enabled
                self.exclude = exclude
            }
        }

        /// A tool OpenRouter runs itself, such as `openrouter:web_search`.
        struct ServerTool: Encodable {
            struct Parameters: Encodable {
                let engine: String
                let mode: String?
                let max_results: Int
                let max_uses: Int
            }

            let type: String
            let parameters: Parameters
        }

        let model: String
        let messages: [Message]
        /// Left out of the JSON when nil: newer reasoning models reject any `temperature`.
        let temperature: Double?
        let provider: ProviderOptions?
        /// `default` keeps a request off the flex and priority prices of a provider unless a
        /// slug in `provider` names one. Left out of the JSON when nil.
        let service_tier: String?
        let reasoning: ReasoningOptions?
        /// Only set for `streamChat`; left out of the JSON otherwise, so existing requests are
        /// unchanged.
        let stream: Bool?
        /// Only a web lookup of Command Mode sets it; left out of the JSON otherwise.
        let tools: [ServerTool]?

        init(
            model: String,
            messages: [Message],
            temperature: Double?,
            provider: ProviderOptions?,
            serviceTier: String? = nil,
            reasoning: ReasoningOptions? = nil,
            stream: Bool? = nil,
            tools: [ServerTool]? = nil
        ) {
            self.model = model
            self.messages = messages
            self.temperature = temperature
            self.provider = provider
            self.service_tier = serviceTier
            self.reasoning = reasoning
            self.stream = stream
            self.tools = tools
        }

        func with(temperature: Double?, stream: Bool?) -> ChatRequest {
            ChatRequest(
                model: model,
                messages: messages,
                temperature: temperature,
                provider: provider,
                serviceTier: service_tier,
                reasoning: reasoning,
                stream: stream,
                tools: tools
            )
        }

        /// The same request to the providers in `provider`.
        func with(provider: ProviderOptions, serviceTier: String?) -> ChatRequest {
            ChatRequest(
                model: model,
                messages: messages,
                temperature: temperature,
                provider: provider,
                serviceTier: serviceTier,
                reasoning: reasoning,
                stream: stream,
                tools: tools
            )
        }
    }

    /// The request as sent: `temperature` and "reasoning off" are left out when this model
    /// already refused them.
    func encoded(_ body: ChatRequest, for url: URL) throws -> Data {
        var data = try JSONEncoder().encode(body)
        if body.temperature != nil, ChatTemperatureSupport.rejects(url: url, model: body.model) {
            data = try Self.removingTemperature(from: data)
        }
        if body.reasoning?.effort == ChatRequest.ReasoningOptions.disabled.effort,
           ChatReasoningSupport.rejectsOff(url: url, model: body.model, defaults: reasoningDefaults) {
            data = try Self.removing(.reasoningOff, from: data)
        }
        return data
    }

    /// The same encoded request without `temperature`; every other field is kept as sent.
    static func removingTemperature(from data: Data) throws -> Data {
        try removing(.temperature, from: data)
    }

    /// A request field a model can refuse with an HTTP 400 that names it. The request is then
    /// sent once more without the field, and the refusal is remembered once that has worked.
    enum RejectedField: String, Sendable {
        case temperature
        /// `reasoning: {effort: "none"}`: a model whose reasoning cannot be turned off.
        case reasoningOff = "reasoning"

        /// Words a refusal of this field uses.
        fileprivate var mentions: [String] {
            switch self {
            case .temperature: return ["temperature"]
            case .reasoningOff: return ["reasoning", "effort", "thinking"]
            }
        }

        fileprivate func wasSent(in request: [String: Any]) -> Bool {
            switch self {
            case .temperature:
                return request["temperature"] != nil
            case .reasoningOff:
                let effort = (request["reasoning"] as? [String: Any])?["effort"] as? String
                return effort == ChatRequest.ReasoningOptions.disabled.effort
            }
        }
    }

    private static func removing(_ field: RejectedField, from data: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return data
        }
        object.removeValue(forKey: field.rawValue)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private struct FieldRejected: Error { let field: RejectedField }

    /// An HTTP 400 whose body names a field the request sent. A false positive costs one extra
    /// request and then surfaces that one's error. `temperature` is checked first: some
    /// refusals of it mention thinking too.
    private static func checkFieldRejection(status: Int, body: Data, request: Data) throws {
        guard status == 400,
              let sent = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any]
        else { return }
        let text = String(decoding: body, as: UTF8.self)
        for field in [RejectedField.temperature, .reasoningOff] where field.wasSent(in: sent) {
            if field.mentions.contains(where: { text.range(of: $0, options: .caseInsensitive) != nil }) {
                throw FieldRejected(field: field)
            }
        }
    }

    /// Sends `request`; when the model refuses a field, sends it again without that field. Each
    /// field is dropped at most once, so a request is sent three times at the very most. Returns
    /// what was dropped, for the caller to remember once the answer is good.
    private func sendDroppingRejectedFields<Response>(
        _ request: Data, send: (Data) async throws -> Response
    ) async throws -> (response: Response, dropped: [RejectedField]) {
        var request = request
        var dropped: [RejectedField] = []
        while true {
            do {
                return (try await send(request), dropped)
            } catch let rejection as FieldRejected where !dropped.contains(rejection.field) {
                dropped.append(rejection.field)
                request = try Self.removing(rejection.field, from: request)
            }
        }
    }

    private func remember(_ dropped: [RejectedField], url: URL, model: String) {
        for field in dropped {
            switch field {
            case .temperature:
                ChatTemperatureSupport.markRejected(url: url, model: model)
            case .reasoningOff:
                ChatReasoningSupport.markRejected(url: url, model: model, defaults: reasoningDefaults)
            }
        }
    }

    // Non-streaming chat. `local`: the model's route is a local server (no key or app headers,
    // no redirects followed).
    func postChat(
        to url: URL, body: ChatRequest, timeout: TimeInterval, local: Bool = false
    ) async throws -> Data {
        let sent = try await sendDroppingRejectedFields(try encoded(body, for: url)) { request in
            try await sendChat(to: url, body: request, timeout: timeout, local: local)
        }
        // Remembered only once the request without the field has worked.
        remember(sent.dropped, url: url, model: body.model)
        return sent.response
    }

    private func sendChat(
        to url: URL, body: Data, timeout: TimeInterval, local: Bool
    ) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        try setGatewayHeaders(on: &req, local: local)
        req.httpBody = body
        // The delegate only reads the task's timings; a local one also refuses redirects.
        let metrics = OpenRouterMetricsCollector.delegate(
            kind: .chat, url: url, local: local, sink: metricsSink,
            key: local ? nil : keyState(for: url)
        )
        // Right at the launch: called off a moment ago, it is not sent.
        try Task.checkCancellation()
        let (data, resp) = try await (customSession ?? Self.session).data(for: req, delegate: metrics)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try Self.checkFieldRejection(status: http.statusCode, body: data, request: body)
            throw ProviderError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "<no body>")
        }
        if !local { keyWarmth.noteAnswer(from: url, key: Self.key(in: req)) }
        return data
    }

    /// Streaming chat (server-sent events). Yields each piece of the answer's text as it
    /// arrives. Cancelling the consuming task cancels the request.
    func streamChat(to url: URL, body: ChatRequest, timeout: TimeInterval) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // Only the HTTP status is retried, before any text has been yielded.
                    let stream = try await openStream(to: url, body: body, timeout: timeout)
                    try await OpenRouterStreamParser.relay(stream.bytes.lines) {
                        stream.mark.noteFirstToken()
                        continuation.yield($0)
                    }
                    // Remembered only once the answer without the field has finished.
                    stream.remember()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// An open streamed answer: its body, the mark for what its reader sees, and what to
    /// remember once it has finished.
    struct OpenedStream {
        let bytes: URLSession.AsyncBytes
        let mark: ChatStreamMark
        /// Records the fields the model refused. Call once the answer is complete.
        let remember: @Sendable () -> Void
    }

    /// Sends `body` as a streaming request and returns its body once the status is a success,
    /// after dropping any field the model refuses. `isHedge` is given for a
    /// dictation cleanup: its reader closes the mark when it stops, and the request is logged
    /// only then.
    func openStream(
        to url: URL, body: ChatRequest, timeout: TimeInterval, isHedge: Bool? = nil
    ) async throws -> OpenedStream {
        let streamingBody = body.with(temperature: body.temperature, stream: true)
        let sent = try await sendDroppingRejectedFields(try encoded(streamingBody, for: url)) { request in
            try await sendStream(to: url, body: request, timeout: timeout, isHedge: isHedge)
        }
        let client = self
        let dropped = sent.dropped
        let model = body.model
        return OpenedStream(
            bytes: sent.response.bytes,
            mark: sent.response.mark,
            remember: { client.remember(dropped, url: url, model: model) }
        )
    }

    /// One streaming request: its body once the status is a success.
    private func sendStream(
        to url: URL,
        body: Data,
        timeout: TimeInterval,
        isHedge: Bool?
    ) async throws -> (bytes: URLSession.AsyncBytes, mark: ChatStreamMark) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        try setGatewayHeaders(on: &req, local: false)
        req.httpBody = body
        let mark = ChatStreamMark(isHedge: isHedge)
        // Closed here only when nobody will read the answer.
        var opened = false
        defer { if !opened { mark.close() } }
        let metrics = OpenRouterMetricsCollector.delegate(
            kind: .stream, url: url, local: false, sink: metricsSink, mark: mark, key: keyState(for: url)
        )
        // Right at the launch: called off a moment ago, it is not sent.
        try Task.checkCancellation()
        let (bytes, resp) = try await (customSession ?? Self.session).bytes(for: req, delegate: metrics)
        mark.noteOpenedRead()
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 4_096 { break }
            }
            try Self.checkFieldRejection(status: http.statusCode, body: data, request: body)
            throw ProviderError.http(
                status: http.statusCode,
                body: OpenRouterStreamParser.errorMessage(in: data)
            )
        }
        opened = true
        keyWarmth.noteAnswer(from: url, key: Self.key(in: req))
        return (bytes, mark)
    }

    struct TranscriptionRequest: Encodable {
        struct InputAudio: Encodable {
            let data: String
            let format: String
        }

        let input_audio: InputAudio
        let model: String
        let language: String?
        let temperature: Double?
    }

    func postTranscription(to url: URL, body: TranscriptionRequest, timeout: TimeInterval) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(try authHeader(), forHTTPHeaderField: "Authorization")
        req.setValue(AppConfig.openrouterTitle, forHTTPHeaderField: "X-Title")
        req.setValue(AppConfig.openrouterReferer, forHTTPHeaderField: "Referer")
        req.httpBody = try JSONEncoder().encode(body)

        return try await CloudHTTPRetry.perform(
            request: req,
            session: customSession ?? Self.session,
            spLog: Self.log,
            context: "openrouter-transcription",
            baseDelay: retryBaseDelay
        )
    }

}

/// Parses one line of an OpenAI-compatible server-sent event stream (OpenRouter, Vercel AI
/// Gateway).
enum OpenRouterStreamParser {
    enum Event: Equatable {
        case delta(String)
        /// The chunk carrying `finish_reason`: the answer has ended (with any last text). The
        /// reason says how: `stop` when complete, `length` when the model was cut off.
        case finished(String, reason: String)
        case done
        case failure(status: Int, message: String)
        case ignore
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
            let finish_reason: String?
        }
        struct APIError: Decodable {
            let code: FlexibleCode?
            let message: String?
        }
        let choices: [Choice]?
        let error: APIError?
    }

    /// Error codes arrive as numbers or strings depending on the gateway.
    private struct FlexibleCode: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) {
                value = number
            } else if let text = try? container.decode(String.self) {
                value = Int(text)
            } else {
                value = nil
            }
        }
    }

    /// A stream that closed before `[DONE]` or a `finish_reason`: the answer is truncated.
    enum StreamError: Error, LocalizedError, Equatable {
        case endedEarly

        var errorDescription: String? {
            "The AI provider closed the connection before the answer finished. Try again."
        }
    }

    static func event(for line: String) -> Event {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Comments (": OPENROUTER PROCESSING") keep the connection alive.
        guard trimmed.hasPrefix("data:") else { return .ignore }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else {
            return .ignore
        }
        if let error = chunk.error {
            return .failure(status: error.code?.value ?? 500, message: error.message ?? "Provider error")
        }
        let choice = chunk.choices?.first
        let text = choice?.delta?.content ?? ""
        if let reason = choice?.finish_reason, !reason.isEmpty {
            if reason == Self.errorFinishReason {
                return .failure(status: 502, message: Self.errorFinishMessage)
            }
            return .finished(text, reason: reason)
        }
        guard !text.isEmpty else { return .ignore }
        return .delta(text)
    }

    /// What a chunk says about the request besides its text.
    struct Details: Equatable {
        var provider: String?
        var reasoningTokens: Int?
        var cachedTokens: Int?
    }

    private struct DetailsChunk: Decodable {
        struct Usage: Decodable {
            struct Completion: Decodable { let reasoning_tokens: Int? }
            struct Prompt: Decodable { let cached_tokens: Int? }
            let completion_tokens_details: Completion?
            let prompt_tokens_details: Prompt?
        }
        let provider: String?
        let usage: Usage?
    }

    /// The provider and token counts in a stream line; nil when it has neither.
    static func details(in line: String) -> Details? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:"), trimmed.contains("\"provider\"") || trimmed.contains("\"usage\""),
              let chunk = try? JSONDecoder().decode(DetailsChunk.self, from: Data(trimmed.dropFirst(5).utf8))
        else { return nil }
        let details = Details(
            provider: chunk.provider.flatMap(providerName),
            reasoningTokens: chunk.usage?.completion_tokens_details?.reasoning_tokens,
            cachedTokens: chunk.usage?.prompt_tokens_details?.cached_tokens
        )
        return details == Details() ? nil : details
    }

    /// A provider's name made safe for a log line: ASCII letters, digits, `-`, `.` and `_`, and
    /// at most 40 characters. The gateway writes this field, so nothing else in it is trusted.
    static func providerName(_ name: String) -> String? {
        let safe = name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40).compactMap { character in
            if character == " " { return Character("_") }
            let isPlain = character.isASCII && (character.isLetter || character.isNumber)
            return isPlain || "-._".contains(character) ? character : nil
        }
        return safe.isEmpty ? nil : String(safe)
    }

    /// The `finish_reason` of an answer the provider gave up on. Whatever text came with it
    /// is not an answer, in a stream or in a one-piece body.
    private static let errorFinishReason = "error"
    private static let errorFinishMessage = "The provider stopped the answer with an error."

    /// Throws for the `finish_reason` of an answer the provider gave up on.
    static func throwIfFailed(finishReason: String?) throws {
        guard finishReason == errorFinishReason else { return }
        throw ProviderError.http(status: 502, body: errorFinishMessage)
    }

    /// Whether `line` carries stream data. Comments (": OPENROUTER PROCESSING") and blank
    /// lines do not: a gateway sends them to keep the connection open while nothing arrives.
    static func isDataLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("data:")
    }

    /// Finish reasons of an answer that was cut short. Its text is never used as the answer.
    static func isTruncation(_ finishReason: String) -> Bool {
        ["length", "content_filter"].contains(finishReason.lowercased())
    }

    /// Reads stream lines, handing each delta to `onDelta`. Complete only on `[DONE]` or a
    /// `finish_reason` (some providers close without `[DONE]`); a close before either throws
    /// `StreamError.endedEarly` so a truncated answer is never taken as finished.
    static func relay<Lines: AsyncSequence>(
        _ lines: Lines,
        onDelta: (String) -> Void
    ) async throws where Lines.Element == String {
        var finished = false
        for try await line in lines {
            switch event(for: line) {
            case .delta(let text):
                onDelta(text)
            case .finished(let text, _):
                if !text.isEmpty { onDelta(text) }
                finished = true
            case .done:
                return
            case .failure(let status, let message):
                throw ProviderError.http(status: status, body: message)
            case .ignore:
                continue
            }
        }
        if !finished { throw StreamError.endedEarly }
    }

    private struct PlainAnswer: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let finish_reason: String?
        }
        let choices: [Choice]?
        let error: Chunk.APIError?
    }

    /// The answer in a body that is one JSON chat completion instead of an event stream: an
    /// endpoint that ignored `stream`. Nil when the body is not that (so the stream simply
    /// ended early); throws the body's own error when it carries one, and for a
    /// `finish_reason` of `error`, exactly as a stream's does.
    static func plainAnswer(in body: String) throws -> (text: String, finishReason: String?)? {
        guard let data = body.data(using: .utf8),
              let answer = try? JSONDecoder().decode(PlainAnswer.self, from: data) else { return nil }
        if let error = answer.error {
            throw ProviderError.http(
                status: error.code?.value ?? 500, body: error.message ?? "Provider error"
            )
        }
        let choice = answer.choices?.first
        try throwIfFailed(finishReason: choice?.finish_reason)
        guard let choice, let text = choice.message?.content else { return nil }
        return (text, choice.finish_reason)
    }

    /// A short, readable message from an error body; never the whole body.
    static func errorMessage(in data: Data) -> String {
        if let chunk = try? JSONDecoder().decode(Chunk.self, from: data),
           let message = chunk.error?.message, !message.isEmpty {
            return String(message.prefix(300))
        }
        let text = String(decoding: data.prefix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "<no body>" : text
    }
}
