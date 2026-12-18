import Foundation
import AreyouokCore

struct DeepSeekDirectProvider: VitalityAdvisorProvider, DecisionAdvisorProvider, TrendAdvisorProvider,
                               MetricsAnalysisProvider, ImprovementPlanProvider {
    let endpoint: URL
    let model: String
    let apiKey: String

    func response(for summary: AdvisorSummary, language: AppLanguage) async throws -> String {
        try await send(prompt: AdvisorPrompt.build(summary, language: language), maxTokens: 768,
                       systemPrompt: summary.feeling == .unreported ? nil : HealthCommunicationStyle.systemPrompt(in: language))
    }

    func response(for summary: AdvisorSummary, question: String, language: AppLanguage) async throws -> String {
        try await send(prompt: DecisionPrompt.build(summary: summary, question: question, language: language), maxTokens: 384, systemPrompt: HealthCommunicationStyle.systemPrompt(in: language))
    }

    func response(for summary: TrendSummary, language: AppLanguage) async throws -> String {
        try await send(prompt: TrendPrompt.build(summary, language: language), maxTokens: 768, systemPrompt: HealthCommunicationStyle.systemPrompt(in: language))
    }

    func metricsResponse(for summary: AdvisorSummary, language: AppLanguage) async throws -> String {
        try await send(prompt: MetricsAnalysisPrompt.build(summary, language: language), maxTokens: 768, systemPrompt: HealthCommunicationStyle.systemPrompt(in: language))
    }

    func planResponse(for summary: AdvisorSummary, horizon: ImprovementPlanHorizon, trend: TrendSummary?, language: AppLanguage) async throws -> String {
        try await send(prompt: ImprovementPlanPrompt.build(summary: summary, horizon: horizon, trend: trend, language: language), maxTokens: 1024, systemPrompt: HealthCommunicationStyle.systemPrompt(in: language))
    }

    private func send(prompt: String, maxTokens: Int,
                      systemPrompt: String?) async throws -> String {
        try Task.checkCancellation()
        var messages: [CompletionRequest.Message] = []
        if let systemPrompt {
            messages.append(.init(role: "system", content: systemPrompt))
        }
        messages.append(.init(role: "user", content: prompt))
        let body = CompletionRequest(model: model, messages: messages, max_tokens: maxTokens)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 12
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw DeepSeekError.invalidReply }
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw DeepSeekError.authentication
        case 402: throw DeepSeekError.insufficientBalance
        case 429: throw DeepSeekError.rateLimited
        default: throw DeepSeekError.http(response.statusCode)
        }
        guard let result = try? JSONDecoder().decode(CompletionResponse.self, from: data),
              let content = result.choices.first?.message.content else { throw DeepSeekError.invalidReply }
        return content
    }

    private struct CompletionRequest: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        let model: String
        let messages: [Message]
        let stream = false
        let max_tokens: Int
        let response_format = ["type": "json_object"]
    }

    private struct CompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        let choices: [Choice]
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

enum DeepSeekError: LocalizedError {
    case authentication, insufficientBalance, rateLimited, http(Int), invalidReply

    var errorDescription: String? { message(in: .zhHans) }

    func message(in language: AppLanguage) -> String? {
        switch self {
        case .authentication: language.ui("DeepSeek 未通过身份验证，请检查 API Key 和服务地址。")
        case .insufficientBalance: language.ui("DeepSeek 余额不足。")
        case .rateLimited: language.ui("DeepSeek 请求频率受限，请稍后再试。")
        case .http(let status): language.ui("分析服务返回 HTTP %@。", status)
        case .invalidReply: language.ui("分析服务的返回格式无法读取。")
        }
    }
}

enum RemoteProxyAdvisorProvider {
    // The proxy can implement VitalityAdvisorProvider when a backend is available.
}
