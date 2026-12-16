import Foundation

/// Model access over HTTP: the Anthropic Messages API, any OpenAI-compatible chat API, and
/// local servers (Ollama, LM Studio). These models have no tools; the prompt is sent exactly as
/// the caller wrote it, with nothing added, and the reply comes back as text.
enum AgentHTTP {
  struct Failure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  // MARK: URLs

  static func isLoopback(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
  }

  /// Paid keys only travel over HTTPS; the local provider only talks to this Mac.
  static func baseURL(for p: AgentProvider) throws -> URL {
    var text = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { text = p.kind.defaultBaseURL }
    while text.hasSuffix("/") { text.removeLast() }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), url.host != nil,
      url.user == nil, url.password == nil
    else {
      throw Failure(message: "The address \"\(text)\" isn't a valid URL.")
    }
    if p.kind == .localModel {
      guard isLoopback(url), scheme == "http" || scheme == "https" else {
        throw Failure(message: "Local model must be on this Mac (localhost).")
      }
    } else if scheme != "https" && !isLoopback(url) {
      throw Failure(message: "API keys are only sent over https.")
    }
    return url
  }

  // MARK: Session

  /// No cookies, no cache, no redirects (a redirect could carry the key to another host).
  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpCookieStorage = nil
    c.urlCache = nil
    c.httpShouldSetCookies = false
    // Long answers from slow local models can take many minutes before the first byte.
    // Rail never cuts work on a timer: cancelling the Task cancels the request.
    c.timeoutIntervalForRequest = 3600
    c.timeoutIntervalForResource = 7 * 24 * 3600
    return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
  }()

  // MARK: Requests

  static func complete(_ p: AgentProvider, key: String?, prompt: String) async throws -> String {
    let base = try baseURL(for: p)
    let model = p.model.trimmingCharacters(in: .whitespaces)
    guard !model.isEmpty else { throw Failure(message: "Choose a model in Settings.") }
    let effort = p.effort.trimmingCharacters(in: .whitespaces)
    var req: URLRequest
    var body: [String: Any]
    switch p.kind {
    case .anthropicAPI:
      guard let key else { throw Failure(message: "No API key saved.") }
      req = URLRequest(url: base.appendingPathComponent("messages"))
      req.setValue(key, forHTTPHeaderField: "x-api-key")
      req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      body = [
        "model": model, "max_tokens": 16000,
        "messages": [["role": "user", "content": prompt]],
      ]
      if !effort.isEmpty { body["output_config"] = ["effort": effort] }
    default:
      req = URLRequest(url: base.appendingPathComponent("chat/completions"))
      if let key { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
      body = [
        "model": model, "stream": false,
        "messages": [["role": "user", "content": prompt]],
      ]
      if !effort.isEmpty { body["reasoning_effort"] = effort }
    }
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "content-type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await session.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    guard (200..<300).contains(code), let obj else {
      throw Failure(message: errorMessage(code: code, obj: obj, data: data))
    }
    return try p.kind == .anthropicAPI ? anthropicText(obj) : openAIText(obj)
  }

  static func anthropicText(_ o: [String: Any]) throws -> String {
    if o["stop_reason"] as? String == "refusal" {
      throw Failure(message: "The model declined this request.")
    }
    let blocks = o["content"] as? [[String: Any]] ?? []
    let text = blocks.filter { $0["type"] as? String == "text" }.compactMap {
      $0["text"] as? String
    }.joined()
    guard !text.isEmpty else { throw Failure(message: "The model returned no text.") }
    return o["stop_reason"] as? String == "max_tokens"
      ? text + "\n\n(The answer was cut off at its length limit.)" : text
  }

  static func openAIText(_ o: [String: Any]) throws -> String {
    let choice = (o["choices"] as? [[String: Any]])?.first
    let msg = choice?["message"] as? [String: Any]
    guard let text = msg?["content"] as? String, !text.isEmpty else {
      throw Failure(message: "The model returned no text.")
    }
    return choice?["finish_reason"] as? String == "length"
      ? text + "\n\n(The answer was cut off at its length limit.)" : text
  }

  static func errorMessage(code: Int, obj: [String: Any]?, data: Data) -> String {
    let detail =
      ((obj?["error"] as? [String: Any])?["message"] as? String)
      ?? (obj?["error"] as? String)
      ?? String(decoding: data.prefix(300), as: UTF8.self)
    let lead: String
    switch code {
    case 401, 403: lead = "The API key was refused"
    case 404: lead = "Model or address not found"
    case 429: lead = "Rate or usage limit reached"
    case 500...599: lead = "The service had an error"
    default: lead = "Request failed (\(code))"
    }
    let d = Redact.text(detail).trimmingCharacters(in: .whitespacesAndNewlines)
    return d.isEmpty ? lead + "." : "\(lead): \(d.prefix(240))"
  }

  /// Models a local server offers (GET /models). Loopback only, never a paid service.
  static func localModels(_ p: AgentProvider) async -> [String]? {
    guard p.kind == .localModel, let base = try? baseURL(for: p) else { return nil }
    var req = URLRequest(url: base.appendingPathComponent("models"))
    req.timeoutInterval = 3
    guard let (data, resp) = try? await session.data(for: req),
      (resp as? HTTPURLResponse)?.statusCode == 200,
      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let list = obj["data"] as? [[String: Any]]
    else { return nil }
    return list.compactMap { $0["id"] as? String }.sorted()
  }
}
