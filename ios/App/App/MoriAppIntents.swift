import Foundation
import UIKit
import WebKit
import AppIntents

// MARK: - Shortcuts action

@available(iOS 16.0, *)
struct ParseLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "解析视频链接"
    static var description = IntentDescription("使用 Mori 静默解析视频链接（抖音、B站、小红书、微博），返回标题和各画质下载地址。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "视频链接", description: "从抖音、B站、小红书、微博分享的链接或分享文案")
    var link: String

    static var parameterSummary: some ParameterSummary {
        Summary("解析 \(\.$link)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let result = await MoriIntentWebRunner.parse(rawText: link, timeout: 27.0)
        return .result(value: result)
    }
}

@available(iOS 16.0, *)
struct MoriAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ParseLinkIntent(),
            phrases: [
                "用 \(.applicationName) 解析视频链接",
                "Parse a video link with \(.applicationName)"
            ],
            shortTitle: "解析视频链接",
            systemImageName: "link"
        )
    }

    static var shortcutTileColor: ShortcutTileColor = .orange
}

// MARK: - Offscreen WKWebView runner that reuses Mori's bundled scrapers

@available(iOS 16.0, *)
final class MoriIntentWebRunner: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    private var webView: WKWebView?
    private var schemeHandler: MoriIntentSchemeHandler?
    private var session: URLSession?
    private var httpTasks: [String: URLSessionDataTask] = [:]
    private var loadCompletion: ((Error?) -> Void)?
    private var parseCompletion: ((Result<String, Error>) -> Void)?

    @MainActor
    static func parse(rawText: String, timeout: TimeInterval) async -> String {
        let runner = MoriIntentWebRunner()
        return await runner.run(rawText: rawText, timeout: timeout)
    }

    @MainActor
    private func run(rawText: String, timeout: TimeInterval) async -> String {
        let clean = Self.extractURL(from: rawText)
        guard !clean.isEmpty else {
            return Self.failureJSON(message: "没有找到有效的 http(s) 链接")
        }
        guard let platform = Self.detectDomesticPlatform(clean) else {
            return Self.failureJSON(message: "快捷指令暂只支持抖音、B站、小红书、微博", platform: "unknown")
        }

        do {
            try await loadPage(timeout: 10.0)
            let output = try await runParse(url: clean, timeout: timeout)
            tearDown()
            if let data = output.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (object["status"] as? Bool) == true {
                return output
            }
            if let data = output.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = object["message"] as? String, !message.isEmpty {
                return Self.failureJSON(message: message, platform: platform)
            }
            return Self.failureJSON(message: "解析失败：未返回有效结果", platform: platform)
        } catch {
            tearDown()
            return Self.failureJSON(message: error.localizedDescription, platform: platform)
        }
    }

    // MARK: Page loading

    @MainActor
    private func loadPage(timeout: TimeInterval) async throws {
        let config = WKWebViewConfiguration()
        let handler = MoriIntentSchemeHandler()
        self.schemeHandler = handler
        config.setURLSchemeHandler(handler, forURLScheme: "mori-intent")

        let controller = WKUserContentController()
        controller.add(self, name: "moriIntentBridge")
        controller.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = controller

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        self.webView = webView
        self.session = URLSession(configuration: .ephemeral)

        guard let url = URL(string: "mori-intent://localhost/intent.html") else {
            throw Self.makeError("无法创建解析页面地址")
        }

        let gate = ResumeGate()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.loadCompletion = { error in
                gate.tryResume {
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
            webView.load(URLRequest(url: url))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                gate.tryResume {
                    self?.loadCompletion = nil
                    continuation.resume(throwing: Self.makeError("解析页面加载超时"))
                }
            }
        }
    }

    @MainActor
    private func runParse(url: String, timeout: TimeInterval) async throws -> String {
        guard let webView = webView else {
            throw Self.makeError("解析页面未就绪")
        }
        let gate = ResumeGate()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            self.parseCompletion = { result in
                gate.tryResume {
                    continuation.resume(with: result)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                gate.tryResume {
                    self?.parseCompletion = nil
                    continuation.resume(throwing: Self.makeError("解析超时（超过 27 秒），该平台可能需要更长的转换时间"))
                }
            }
            Task { @MainActor in
                do {
                    // The JS page reports its JSON result back through the message handler;
                    // don't rely on callAsyncJavaScript's bridged return value.
                    _ = try await webView.callAsyncJavaScript(
                        "window.__moriIntentParse(url);",
                        arguments: ["url": url],
                        in: nil,
                        in: .page
                    )
                } catch {
                    gate.tryResume {
                        self.parseCompletion = nil
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func tearDown() {
        let tasks = httpTasks
        httpTasks.removeAll()
        tasks.values.forEach { $0.cancel() }
        session?.invalidateAndCancel()
        session = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "moriIntentBridge")
        webView?.navigationDelegate = nil
        webView = nil
        schemeHandler = nil
        loadCompletion = nil
        parseCompletion = nil
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let completion = loadCompletion
        loadCompletion = nil
        completion?(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let completion = loadCompletion
        loadCompletion = nil
        completion?(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let completion = loadCompletion
        loadCompletion = nil
        completion?(error)
    }

    // MARK: WKScriptMessageHandler (HTTP bridge used by scraperFetch)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "moriIntentBridge",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        if action == "result" {
            let result = body["result"] as? String ?? Self.failureJSON(message: "解析没有返回内容")
            let completion = parseCompletion
            parseCompletion = nil
            completion?(.success(result))
            return
        }

        guard action == "http",
              let reqId = body["reqId"] as? String,
              let requestString = body["request"] as? String,
              let requestData = requestString.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any],
              let urlString = request["url"] as? String,
              let url = URL(string: urlString) else { return }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = (request["method"] as? String) ?? "GET"
        if let headers = request["headers"] as? [String: Any] {
            for (key, value) in headers {
                urlRequest.setValue("\(value)", forHTTPHeaderField: key)
            }
        }
        if let bodyString = request["data"] as? String {
            urlRequest.httpBody = bodyString.data(using: .utf8)
        }
        let timeoutMs = (request["timeout"] as? NSNumber)?.doubleValue ?? 25000
        urlRequest.timeoutInterval = max(5, min(timeoutMs / 1000.0, 26))
        let responseType = request["responseType"] as? String

        let activeSession = session ?? URLSession(configuration: .ephemeral)
        let task = activeSession.dataTask(with: urlRequest) { [weak self] data, response, error in
            DispatchQueue.main.async {
                let http = response as? HTTPURLResponse
                var payload: [String: Any] = [:]
                if let error = error {
                    payload = ["status": 0, "error": error.localizedDescription]
                } else {
                    var headers: [String: String] = [:]
                    if let all = http?.allHeaderFields {
                        for (key, value) in all {
                            if let keyString = key as? String {
                                headers[keyString] = "\(value)"
                            }
                        }
                    }
                    let dataValue: Any
                    if responseType == "arraybuffer", let data = data {
                        dataValue = data.base64EncodedString()
                    } else {
                        dataValue = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    }
                    payload = [
                        "status": http?.statusCode ?? 0,
                        "headers": headers,
                        "data": dataValue,
                        "url": http?.url?.absoluteString ?? urlString
                    ]
                }
                self?.httpTasks[reqId] = nil
                if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
                   let json = String(data: jsonData, encoding: .utf8) {
                    let key = Self.jsStringLiteral(reqId)
                    let value = Self.jsStringLiteral(json)
                    let script = "(function(){var cb=(window.__moriNativeCallbacks||{})[\(key)];if(cb){cb(\(value));}})();"
                    self?.webView?.evaluateJavaScript(script, completionHandler: nil)
                }
            }
        }
        httpTasks[reqId] = task
        task.resume()
    }

    // MARK: Helpers

    private static let bridgeScript = """
    (function() {
        try {
            window.localStorage.getItem('__mori_probe__');
        } catch (e) {
            var mem = {};
            var memoryStorage = {
                getItem: function(k) { return Object.prototype.hasOwnProperty.call(mem, k) ? mem[k] : null; },
                setItem: function(k, v) { mem[k] = String(v); },
                removeItem: function(k) { delete mem[k]; },
                clear: function() { mem = {}; },
                key: function(i) { var keys = Object.keys(mem); return i >= 0 && i < keys.length ? keys[i] : null; }
            };
            Object.defineProperty(memoryStorage, 'length', {
                get: function() { return Object.keys(mem).length; }
            });
            try {
                Object.defineProperty(window, 'localStorage', { value: memoryStorage, configurable: true });
            } catch (e2) {}
        }
        window.__moriNativeCallbacks = window.__moriNativeCallbacks || {};
        window.MoriMainBridge = window.MoriMainBridge || {};
        window.MoriMainBridge.httpRequestAsync = function(reqJson, reqId) {
            window.webkit.messageHandlers.moriIntentBridge.postMessage({
                action: 'http',
                reqId: String(reqId),
                request: String(reqJson)
            });
        };
        window.MoriIntentBridge = {
            finish: function(result) {
                window.webkit.messageHandlers.moriIntentBridge.postMessage({
                    action: 'result',
                    result: String(result == null ? '' : result)
                });
            }
        };
    })();
    """

    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "MoriIntent", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func extractURL(from rawText: String) -> String {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "" }
        let pattern = #"https?://[^\s<>"'，。！？、；：（）【】《》]+"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let range = Range(match.range, in: text) {
            return String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}>\""))
        }
        return ""
    }

    private static func detectDomesticPlatform(_ urlString: String) -> String? {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return nil }
        if host.contains("douyin") || host.contains("iesdouyin") { return "douyin" }
        if host.contains("bilibili") || host.contains("b23.tv") || host.contains("bili.im") { return "bilibili" }
        if host.contains("xiaohongshu") || host.contains("rednote") || host.contains("xhslink") { return "rednote" }
        if host.contains("weibo") { return "weibo" }
        return nil
    }

    private static func failureJSON(message: String, platform: String = "unknown") -> String {
        let object: [String: Any] = ["status": false, "platform": platform, "message": message]
        if let data = try? JSONSerialization.data(withJSONObject: object),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "{\"status\":false,\"message\":\"解析失败\"}"
    }

    static func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let array = String(data: data, encoding: .utf8),
           array.count >= 2 {
            let start = array.index(after: array.startIndex)
            let end = array.index(before: array.endIndex)
            return String(array[start..<end])
        }
        return "\"\""
    }
}

// MARK: - Local file scheme for the hidden scraper page

final class MoriIntentSchemeHandler: NSObject, WKURLSchemeHandler {
    private let rootURL: URL

    override init() {
        let base = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        self.rootURL = base.appendingPathComponent("public", isDirectory: true).standardizedFileURL
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            finishEmpty(urlSchemeTask)
            return
        }
        var path = url.path
        if path.isEmpty || path == "/" {
            path = "/intent.html"
        }
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let fileURL = rootURL.appendingPathComponent(relative).standardizedFileURL
        guard fileURL.path.hasPrefix(rootURL.path + "/"),
              let data = try? Data(contentsOf: fileURL) else {
            finishEmpty(urlSchemeTask)
            return
        }
        let mime = Self.mimeType(for: fileURL.pathExtension.lowercased())
        let textEncoding: String? = (mime.hasPrefix("text/") || mime.contains("javascript") || mime.contains("json")) ? "utf-8" : nil
        let response = URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: textEncoding
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func finishEmpty(_ task: WKURLSchemeTask) {
        guard let url = task.request.url else {
            task.didFailWithError(NSError(domain: "MoriIntent", code: 404))
            return
        }
        let response = URLResponse(url: url, mimeType: "text/plain", expectedContentLength: 0, textEncodingName: "utf-8")
        task.didReceive(response)
        task.didFinish()
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html"
        case "js", "mjs": return "application/javascript"
        case "css": return "text/css"
        case "json": return "application/json"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        default: return "application/octet-stream"
        }
    }
}

private final class ResumeGate {
    private var resumed = false

    func tryResume(_ action: () -> Void) {
        guard !resumed else { return }
        resumed = true
        action()
    }
}
