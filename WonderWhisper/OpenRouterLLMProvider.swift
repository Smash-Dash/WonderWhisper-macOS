import Foundation
import OSLog

/// What makes a request dictation cleanup: the transcript's length decides its routing.
struct DictationCleanupRequest: Sendable, Equatable {
    /// Words in the dictated transcript (not in the whole prompt around it).
    var transcriptWords: Int

    init(transcriptWords: Int) { self.transcriptWords = transcriptWords }

    init(transcript: String) {
        transcriptWords = transcript.split(whereSeparator: \.isWhitespace).count
    }
}

/// A streamed request's answer, or why there is none. `report` is nil when the request was not
/// streamed (a local model server).
struct StreamedCleanup {
    let result: Result<String, Error>
    let report: ChatStreamReport?
    /// Counts the request towards its provider's place in the ranking, the first-token budget and
    /// the hedge count, and remembers a refused provider list. Called once the answer is used.
    var learn: @Sendable () -> Void = {}
}

final class OpenRouterLLMProvider {
    private let client: OpenRouterHTTPClient
    private let routingPrefProvider: () -> String // returns "latency" or "throughput"
    private let providerChoice: (String) -> String?
    private let measuredProviders: MeasuredCleanupProviders
    private let hedgeCount: CleanupHedgeCount
    private static let log = OSLog(subsystem: AppConfig.bundleIdentifier, category: "OpenRouterLLM")

    /// `providerChoice`: the one provider the user chose for a model, if any; every request this
    /// provider makes with that model goes only there. Dictation passes it. `measuredProviders`:
    /// the quick providers of known models, which a live dictation's cleanup asks for.
    init(
        client: OpenRouterHTTPClient,
        routingPrefProvider: @escaping () -> String = { AppConfig.defaults.string(forKey: "llm.openrouter.routing") ?? "latency" },
        providerChoice: @escaping (String) -> String? = { _ in nil },
        measuredProviders: MeasuredCleanupProviders = .shared,
        hedgeCount: CleanupHedgeCount = .shared
    ) {
        self.client = client
        self.routingPrefProvider = routingPrefProvider
        self.providerChoice = providerChoice
        self.measuredProviders = measuredProviders
        self.hedgeCount = hedgeCount
    }

    /// Where the user's settings send a request. The measured order of providers is not part of
    /// it: that follows recent answers and can change at any moment.
    struct Destination: Equatable {
        /// The server really asked, which for a `local:` model is the one set at this moment.
        let endpoint: URL
        let routing: String
        let provider: String?
    }

    private func destination(for settings: LLMSettings) -> Destination {
        Destination(
            endpoint: Self.endpoint(for: settings), routing: routingPrefProvider(),
            provider: providerChoice(settings.model)
        )
    }

    struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let role: String; let content: String }
            let index: Int
            let message: Message
            let finish_reason: String?
        }
        let choices: [Choice]
    }

    private struct ErrorResponse: Decodable {
        struct APIError: Decodable {
            let code: Int?
            let message: String
        }

        let error: APIError
    }

    /// One chat request, ready to send.
    struct PreparedRequest {
        let destination: Destination
        let body: OpenRouterHTTPClient.ChatRequest
        let isLocal: Bool
        let timeout: TimeInterval
        /// The cleanup message sent, set only for dictation cleanup (see `decodeContent`).
        let dictationInput: String?
        /// Which providers `body` asks for.
        var route = CleanupProviderRoute.routing
        /// The second request when it goes to another provider; nil sends `body` again.
        var hedgeBody: OpenRouterHTTPClient.ChatRequest?
        /// The request without its provider list, for a gateway that turns the list down.
        var bodyWithoutList: OpenRouterHTTPClient.ChatRequest?
        /// Words in a dictation's transcript; 0 for any other request.
        var transcriptWords = 0

        var endpoint: URL { destination.endpoint }
    }

    /// What a model is told, the same for every one of them: in the cloud, on a server on this Mac
    /// and inside the app (`LocalCleanupRequest`).
    static func messages(
        text: String, userPrompt: String, settings: LLMSettings, imageAttachment: LLMImageAttachment? = nil
    ) -> [OpenRouterHTTPClient.ChatRequest.Message] {
        var messages: [OpenRouterHTTPClient.ChatRequest.Message] = []
        if let system = settings.systemPrompt, !system.isEmpty {
            messages.append(.init(role: "system", text: system, attachment: nil))
        }
        messages.append(.init(role: "user", text: text, attachment: imageAttachment))
        if !userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(.init(role: "user", text: userPrompt, attachment: nil))
        }
        return messages
    }

    /// `stripsThinkBlocks`: dictation cleanup, whose answer loses a reasoning model's leaked
    /// leading `<think>` blocks. `dictation`: a live dictation's cleanup, whose transcript
    /// length decides the routing (`dictationRouting`).
    func prepare(
        text: String,
        userPrompt: String,
        settings: LLMSettings,
        imageAttachment: LLMImageAttachment?,
        stripsThinkBlocks: Bool,
        dictation: DictationCleanupRequest? = nil
    ) -> PreparedRequest {
        let hasImage = imageAttachment != nil
        // The gateway travels with the model: a `vercel:` or `local:` prefix routes to the
        // Vercel AI Gateway or the local server (prefix stripped on the wire), anything else
        // uses `settings.endpoint`.
        let route = AppConfig.llmRoute(for: settings.model)
        let isLocal = settings.model.hasPrefix(LocalLLMServer.modelPrefix)
        let destination = destination(for: settings)
        let endpoint = destination.endpoint
        let preference = destination.routing
        let routing = dictation.map {
            Self.dictationRouting(preference: preference, transcriptWords: $0.transcriptWords)
        } ?? preference
        let (provider, reasoning) = Self.gatewayRequestOptions(
            endpoint: endpoint,
            routingPref: routing,
            reasoningMode: settings.openRouterReasoning,
            isLocal: isLocal
        )

        let req = OpenRouterHTTPClient.ChatRequest(
            model: route.requestModel,
            messages: Self.messages(
                text: text, userPrompt: userPrompt, settings: settings, imageAttachment: imageAttachment
            ),
            temperature: settings.temperature,
            provider: provider,
            reasoning: reasoning
        )
        let providerRoute = providerRoute(
            to: destination, requestModel: route.requestModel, isLocal: isLocal,
            isLiveDictation: dictation != nil
        )

        // Use extended timeout for multimodal requests (image + text)
        // Image requests take longer due to base64 encoding and vision model processing
        let effectiveTimeout = hasImage ? max(settings.timeout * 1.5, 120) : settings.timeout

        os_log("LLM request started - model: %{public}@, has_image: %{public}@, timeout: %.0fs, detail_level: %{public}@, reasoning: %{public}@, routing: %{public}@",
               log: OpenRouterLLMProvider.log,
               type: .debug,
               settings.model,
               hasImage ? "yes" : "no",
               effectiveTimeout,
               imageAttachment?.detail.rawValue ?? "none",
               settings.openRouterReasoning.rawValue,
               providerRoute == .routing ? provider?.sort ?? "auto" : providerRoute.budgetKey)

        if hasImage, let imageData = imageAttachment?.data {
            let imageSizeKB = Double(imageData.count) / 1024.0
            let base64Size = (imageData.count * 4 / 3) / 1024  // Approximate base64 overhead
            os_log("Image details - size: %.1f KB, base64 payload: ~%d KB",
                   log: OpenRouterLLMProvider.log,
                   type: .debug,
                   imageSizeKB,
                   base64Size)
        }
        func asking(
            _ options: OpenRouterHTTPClient.ChatRequest.ProviderOptions?
        ) -> OpenRouterHTTPClient.ChatRequest? {
            options.map { req.with(provider: $0, serviceTier: providerRoute.serviceTier) }
        }
        return PreparedRequest(
            destination: destination,
            body: asking(providerRoute.options) ?? req,
            isLocal: isLocal,
            timeout: effectiveTimeout,
            dictationInput: stripsThinkBlocks ? text + "\n" + userPrompt : nil,
            route: providerRoute,
            hedgeBody: asking(providerRoute.hedgeOptions),
            bodyWithoutList: providerRoute.isMeasured ? req : nil,
            transcriptWords: dictation?.transcriptWords ?? 0
        )
    }

    /// Provider routing is OpenRouter's own; no other gateway is sent any of it. The user's
    /// choice holds for every request, the measured list only for a live dictation's cleanup.
    private func providerRoute(
        to destination: Destination, requestModel: String, isLocal: Bool, isLiveDictation: Bool
    ) -> CleanupProviderRoute {
        guard destination.endpoint.host != AppConfig.vercelGatewayChatCompletions.host, !isLocal else { return .routing }
        return .resolve(
            fixed: destination.provider,
            measured: isLiveDictation ? measuredProviders.order(for: requestModel) : [],
            preference: destination.routing
        )
    }

    /// `isDictationCleanup`: drop a reasoning model's leaked leading `<think>` blocks. Only
    /// dictation cleanup asks for it; Command, meetings and other callers keep the answer as is.
    func process(
        text: String,
        userPrompt: String,
        settings: LLMSettings,
        imageAttachment: LLMImageAttachment?,
        isDictationCleanup: Bool = false
    ) async throws -> String {
        guard !LocalCleanupModel.isBuiltIn(settings.model) else { throw LocalCleanupError.dictationOnly }
        let startTime = Date()
        let request = prepare(
            text: text, userPrompt: userPrompt, settings: settings, imageAttachment: imageAttachment,
            stripsThinkBlocks: isDictationCleanup
        )
        do {
            let aggregated = try await client.postChat(
                to: request.endpoint,
                body: request.body,
                timeout: request.timeout,
                local: request.isLocal
            )
            let elapsed = Date().timeIntervalSince(startTime)
            os_log("LLM request completed in %.2fs", log: OpenRouterLLMProvider.log, type: .debug, elapsed)
            return try Self.decodeContent(from: aggregated, dictationInput: request.dictationInput)
        } catch {
            throw report(error, for: request, since: startTime)
        }
    }

    /// Logs a failed request and returns the error to throw (a local server's is made readable).
    private func report(_ error: Error, for request: PreparedRequest, since startTime: Date) -> Error {
        let elapsed = Date().timeIntervalSince(startTime)
        let reported = request.isLocal
            ? LocalLLMServer.readable(error, base: LocalLLMServer.baseURL())
            : error
        os_log("LLM request failed after %.2fs: %{public}@", log: OpenRouterLLMProvider.log, type: .error, elapsed, reported.localizedDescription)
        return reported
    }

    /// A live dictation's request, streamed so that only silence is limited, never the length
    /// of the answer (`OpenRouterHTTPClient.completeStreamedChat`). The whole answer comes back
    /// at once, or an error: a partial answer is never returned.
    ///
    /// `dictation` is set for dictation cleanup only: its transcript length decides the routing,
    /// a measured model asks for its quickest providers (`MeasuredCleanupProviders`), and leaked
    /// leading `<think>` blocks are dropped (see `prepare`). `deadlines` defaults to
    /// `settings.timeout` as the longest silence and the measured hedge delay for this model.
    /// A local model server has no streaming path and answers as `process` does.
    func processStreamed(
        text: String,
        userPrompt: String,
        settings: LLMSettings,
        dictation: DictationCleanupRequest? = nil,
        deadlines: ChatStreamDeadlines? = nil
    ) async -> StreamedCleanup {
        let request = prepare(
            text: text, userPrompt: userPrompt, settings: settings, imageAttachment: nil,
            stripsThinkBlocks: dictation != nil, dictation: dictation
        )
        let answer = await stream(request, isDictation: dictation != nil, deadlines: deadlines)
        answer.learn()
        return answer
    }

    /// Sends a prepared request as `processStreamed` does. What it says about its provider is
    /// kept back in `StreamedCleanup.learn`, for an answer that may still be thrown away.
    /// Cancelling the task ends the request, and from that moment nothing more is sent.
    func stream(
        _ request: PreparedRequest, isDictation: Bool, deadlines: ChatStreamDeadlines? = nil
    ) async -> StreamedCleanup {
        guard !LocalCleanupModel.isBuiltIn(request.body.model) else {
            return StreamedCleanup(result: .failure(LocalCleanupError.dictationOnly), report: nil)
        }
        let startTime = Date()
        // Thrown away before it was sent: nothing leaves the Mac.
        guard !Task.isCancelled else {
            return StreamedCleanup(result: .failure(CancellationError()), report: nil)
        }
        guard !request.isLocal else {
            do {
                let data = try await client.postChat(
                    to: request.endpoint, body: request.body, timeout: request.timeout, local: true
                )
                return StreamedCleanup(
                    result: Result { try Self.decodeContent(from: data, dictationInput: request.dictationInput) },
                    report: nil
                )
            } catch {
                return StreamedCleanup(result: .failure(report(error, for: request, since: startTime)), report: nil)
            }
        }

        let model = request.body.model
        var lessons: [@Sendable () -> Void] = []
        func stream(_ route: CleanupProviderRoute, body: OpenRouterHTTPClient.ChatRequest) async -> StreamedChat {
            let isKeyCold = client.keyState(for: request.endpoint)?.isCold ?? false
            var streamed = await client.completeStreamedChat(
                to: request.endpoint,
                body: body,
                hedgeBody: route == request.route ? request.hedgeBody : nil,
                deadlines: deadlines ?? Self.deadlines(for: request, route: route, isKeyCold: isKeyCold)
            )
            streamed.report.keyWasCold = isKeyCold
            return streamed
        }
        var route = request.route
        var streamed = await stream(route, body: request.body)
        // A cancelled request says nothing about a provider's speed: it is in no ranking, no
        // first-token budget and no hedge count, and nothing is sent after it.
        guard !Task.isCancelled else {
            return StreamedCleanup(result: .failure(CancellationError()), report: streamed.report)
        }
        if case .measured(let asked) = route {
            var characters = 0
            var failure: Error?
            switch streamed.result {
            case .success(let text): characters = text.count
            case .failure(let error): failure = error
            }
            let report = streamed.report
            lessons.append { [measuredProviders, failure, characters] in
                measuredProviders.record(
                    report, failure: failure, characters: characters, asked: asked, model: model
                )
            }
        }
        if let plain = request.bodyWithoutList, streamed.report.firstToken == nil,
           case .failure(let error) = streamed.result, !(error is CancellationError),
           [error, streamed.firstRequestFailure].compactMap({ $0 })
               .contains(where: MeasuredCleanupProviders.isRefusal) {
            // Turned down for the providers it named, before any answer, whatever became of the
            // second request: sent once as it would be without a list, and the list is left
            // alone until the app is opened again.
            route = .routing
            streamed = await stream(route, body: plain)
            guard !Task.isCancelled else {
                return StreamedCleanup(result: .failure(CancellationError()), report: streamed.report)
            }
            if case .success = streamed.result {
                lessons.append { [measuredProviders] in measuredProviders.markRefused(model: model) }
            }
        }
        let report = streamed.report
        if isDictation { lessons.append { [hedgeCount] in hedgeCount.note(report) } }
        switch streamed.result {
        case .success(let content):
            // A wait for the key says nothing about how soon this model usually answers.
            if let firstToken = report.requestFirstToken, !report.keyWasCold {
                let key = route.budgetKey
                lessons.append {
                    ChatFirstTokenBudget.record(
                        firstToken, url: request.endpoint, model: model, route: key
                    )
                }
            }
            os_log("LLM stream completed in %.2fs", log: OpenRouterLLMProvider.log, type: .debug,
                   Date().timeIntervalSince(startTime))
            return StreamedCleanup(
                result: .success(Self.extractFormattedText(from: content, dictationInput: request.dictationInput)),
                report: report,
                learn: { [lessons] in lessons.forEach { $0() } }
            )
        case .failure(let error):
            return StreamedCleanup(
                result: .failure(self.report(error, for: request, since: startTime)), report: report,
                learn: { [lessons] in lessons.forEach { $0() } }
            )
        }
    }

    /// The deadlines of a request that was given none. The second request's time follows from the
    /// text's length for a measured list, and otherwise from the route's own past answers. Both
    /// were timed with a key in use, so one that was not adds to it. What is added never costs
    /// the second request itself: it is left out when the timeout would come first.
    static func deadlines(
        for request: PreparedRequest, route: CleanupProviderRoute, isKeyCold: Bool = false
    ) -> ChatStreamDeadlines {
        let usual = route.hedgeDelay ?? ChatFirstTokenBudget.hedgeDelay(
            url: request.endpoint, model: request.body.model, route: route.budgetKey
        )
        let later = usual + (isKeyCold ? CleanupProviderRoute.coldKeyDelay : 0)
            + (route.hedgeDelay == nil ? 0 : CleanupProviderRoute.textDelay(words: request.transcriptWords))
        let isLater = later > usual && later < request.timeout
        var deadlines = streamDeadlines(timeout: request.timeout, hedgeDelay: isLater ? later : usual)
        deadlines.hedgeOnFailureAfter = isLater ? usual : nil
        return deadlines
    }

    /// The streamed request's deadlines for a `timeout`: the longest wait for the first token
    /// and the longest gap between chunks. A hedge that could not start before the first-token
    /// deadline is left out.
    static func streamDeadlines(timeout: TimeInterval, hedgeDelay: TimeInterval) -> ChatStreamDeadlines {
        ChatStreamDeadlines(
            firstToken: timeout, idle: timeout, hedgeAfter: hedgeDelay < timeout ? hedgeDelay : nil
        )
    }

    /// Above this many words in the transcript, dictation cleanup on automatic routing asks for
    /// the provider with the highest throughput instead of the lowest latency.
    static let throughputRoutingWordThreshold = 150

    /// OpenRouter routing for dictation cleanup. "auto" (nothing chosen) sorts providers by
    /// speed: the quickest first token for a short or medium dictation, the most tokens per
    /// second for a long one, where writing the answer takes longer than starting it. Any
    /// other preference is the user's own choice and is returned as it is.
    static func dictationRouting(preference: String, transcriptWords: Int) -> String {
        let chosen = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chosen.isEmpty || chosen.lowercased() == "auto" else { return preference }
        return transcriptWords > throughputRoutingWordThreshold ? "throughput" : "latency"
    }

    /// Where a request for `settings` goes: the model's own gateway for a `vercel:` or `local:`
    /// model, otherwise `settings.endpoint`.
    private static func endpoint(for settings: LLMSettings) -> URL {
        let usesModelRoute = settings.model.hasPrefix(AppConfig.vercelModelPrefix)
            || settings.model.hasPrefix(LocalLLMServer.modelPrefix)
        return usesModelRoute ? AppConfig.llmRoute(for: settings.model).endpoint : settings.endpoint
    }

    /// Opens the connection `process` will use for `settings` ahead of the request, and uses
    /// OpenRouter's key once. A local model server has no handshake worth warming, and no key.
    func prewarmConnection(settings: LLMSettings) {
        guard !settings.model.hasPrefix(LocalLLMServer.modelPrefix) else { return }
        let endpoint = Self.endpoint(for: settings)
        client.prewarm(endpoint)
        client.warmKey(for: endpoint)
    }

    /// The dictation it was for is over: an early use of the key still under way ends.
    func cancelKeyWarmUp() { client.cancelKeyWarmUp() }

    func process(
        text: String,
        userPrompt: String,
        settings: LLMSettings,
        isDictationCleanup: Bool = false
    ) async throws -> String {
        try await process(
            text: text,
            userPrompt: userPrompt,
            settings: settings,
            imageAttachment: nil,
            isDictationCleanup: isDictationCleanup
        )
    }

    private static func reasoningOptions(for mode: OpenRouterReasoningMode) -> OpenRouterHTTPClient.ChatRequest.ReasoningOptions? {
        switch mode {
        case .omit:
            return nil
        case .off:
            return .disabled
        case .minimal, .low, .medium:
            return .init(effort: mode.rawValue, exclude: true)
        }
    }

    /// The gateway-dependent request fields, as one pure decision so it is testable.
    /// Vercel AI Gateway speaks the same OpenAI-compatible protocol with the same
    /// `provider/model` IDs, but OpenRouter's `provider.sort` routing and `reasoning`
    /// objects are not part of its schema, so both are omitted there, and for a local server.
    /// Routing: "auto" sends no provider preference on OpenRouter either; dictation cleanup
    /// resolves "auto" first (`dictationRouting`).
    static func gatewayRequestOptions(
        endpoint: URL,
        routingPref: String,
        reasoningMode: OpenRouterReasoningMode,
        isLocal: Bool = false
    ) -> (provider: OpenRouterHTTPClient.ChatRequest.ProviderOptions?,
          reasoning: OpenRouterHTTPClient.ChatRequest.ReasoningOptions?) {
        guard endpoint.host != "ai-gateway.vercel.sh",
              !isLocal else { return (nil, nil) }
        let provider: OpenRouterHTTPClient.ChatRequest.ProviderOptions?
        switch routingPref.lowercased() {
        case "throughput", "latency":
            provider = .init(sort: routingPref.lowercased())
        default:
            provider = nil
        }
        return (provider, reasoningOptions(for: reasoningMode))
    }

    /// `dictationInput`: the cleanup message sent, set only for dictation cleanup. Leaked
    /// leading `<think>` blocks are dropped then, unless that message itself has a think tag.
    /// A `finish_reason` of `error` throws whatever text came with it, as a stream's does.
    static func decodeContent(from data: Data, dictationInput: String? = nil) throws -> String {
        if let decoded = try? JSONDecoder().decode(ChatResponse.self, from: data),
           let choice = decoded.choices.first {
            try OpenRouterStreamParser.throwIfFailed(finishReason: choice.finish_reason)
            return extractFormattedText(from: choice.message.content, dictationInput: dictationInput)
        }
        if let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            throw ProviderError.http(
                status: decoded.error.code ?? 500,
                body: decoded.error.message
            )
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let first = choices.first {
            // Read before the message: a failed answer often has no content at all.
            try OpenRouterStreamParser.throwIfFailed(finishReason: first["finish_reason"] as? String)
            if let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                return extractFormattedText(from: content, dictationInput: dictationInput)
            }
        }
        throw ProviderError.decodingFailed
    }

    /// Strips leading think blocks only when the sent text has no think tag, the answer starts
    /// with one or more `<think>…</think>` blocks containing no "<", and what follows is
    /// non-empty with no think tag; otherwise the answer is returned untouched.
    static func strippingLeadingThinkBlocks(from response: String, input: String) -> String {
        let tags = ["<think", "</think"]
        func hasTag(_ text: String) -> Bool {
            tags.contains { text.range(of: $0, options: .caseInsensitive) != nil }
        }
        guard !hasTag(input),
              let blocks = response.range(of: #"^\s*(<think>[^<]*</think>\s*)+"#, options: .regularExpression)
        else { return response }
        let answer = response[blocks.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty || hasTag(answer) ? response : answer
    }

    /// Whitespace and a possibly split, empty output wrapper cannot win a hedge.
    static func hasAnswerPrefix(_ text: String) -> Bool {
        let prefix = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !prefix.isEmpty else { return false }
        for tag in ["output", "formatted_text"] {
            let open = "<\(tag)>"
            if open.hasPrefix(prefix) { return false }
            if prefix.hasPrefix(open) {
                let body = prefix.dropFirst(open.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return !body.isEmpty && !"</\(tag)>".hasPrefix(body)
            }
        }
        return true
    }

    static func extractFormattedText(from rawResponse: String, dictationInput: String?) -> String {
        let response = dictationInput.map { strippingLeadingThinkBlocks(from: rawResponse, input: $0) }
            ?? rawResponse
        // OUTPUT first, then the legacy FORMATTED_TEXT tag for backward compatibility.
        let tags = ["OUTPUT", "FORMATTED_TEXT"]
        for tag in tags {
            if let inner = wrappedText(in: response, tag: tag) { return inner }
        }
        for tag in tags {
            if let bare = strippingStrayWrapper(from: response, tag: tag) { return bare }
        }
        return response
    }

    /// The text of the first complete `<tag>…</tag>` pair. The closing tag is looked for only
    /// after the opening one, so a stray `</tag>` earlier in the answer is never paired with it.
    private static func wrappedText(in response: String, tag: String) -> String? {
        guard let open = response.range(of: "<\(tag)>", options: .caseInsensitive),
              let close = response.range(
                of: "</\(tag)>", options: .caseInsensitive,
                range: open.upperBound..<response.endIndex
              ) else { return nil }
        return response[open.upperBound..<close.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An answer without a complete pair, minus a stray half of the wrapper at its very start
    /// or end (`<OUTPUT>text`, `</OUTPUT>text<OUTPUT>`). A tag inside the text is part of it.
    /// Nil when there is no such tag.
    private static func strippingStrayWrapper(from response: String, tag: String) -> String? {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        var stripped = false
        for stray in ["<\(tag)>", "</\(tag)>"] {
            if let start = text.range(of: stray, options: [.caseInsensitive, .anchored]) {
                text.removeSubrange(start)
                stripped = true
            }
            if let end = text.range(of: stray, options: [.caseInsensitive, .anchored, .backwards]) {
                text.removeSubrange(end)
                stripped = true
            }
        }
        return stripped ? text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}
