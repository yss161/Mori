import Foundation
import UIKit
import WebKit

/// Loads a Douyin video page in an off-screen WKWebView, lets the page's own JS
/// sign and request `/aweme/v1/web/aweme/detail/`, and returns the full
/// `aweme_detail` object (including every `video.bit_rate` tier) to the app.
final class DouyinWebDetailParser: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private weak var hostView: UIView?
    private var webView: WKWebView?
    private var completion: (([String: Any]) -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?
    private var awemeId = ""
    private var finished = false

    init(hostView: UIView?) {
        self.hostView = hostView
        super.init()
    }

    deinit {
        timeoutWorkItem?.cancel()
        cleanupWebView()
    }

    func start(awemeId: String, completion: @escaping ([String: Any]) -> Void) {
        self.awemeId = awemeId
        self.completion = completion

        guard let url = URL(string: "https://www.douyin.com/video/\(awemeId)") else {
            finish(["ok": false, "error": "invalid douyin url"])
            return
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let controller = WKUserContentController()
        controller.add(WeakScriptMessageHandler(self), name: "moriDouyinDetail")
        controller.addUserScript(WKUserScript(source: Self.hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = controller

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        webView.isUserInteractionEnabled = false
        webView.alpha = 0.01
        webView.isOpaque = false
        webView.backgroundColor = .clear
        if let hostView = hostView {
            webView.frame = hostView.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            hostView.insertSubview(webView, at: 0)
        }
        self.webView = webView

        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(["ok": false, "error": "timeout"])
        }
        timeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)

        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    private func finish(_ result: [String: Any]) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        cleanupWebView()
        let callback = completion
        completion = nil
        DispatchQueue.main.async {
            callback?(result)
        }
    }

    private func cleanupWebView() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "moriDouyinDetail")
        webView?.removeFromSuperview()
        webView = nil
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        return ""
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "moriDouyinDetail", !finished else { return }

        var body: String?
        if let text = message.body as? String {
            body = text
        } else if let object = message.body as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let text = String(data: data, encoding: .utf8) {
            body = text
        }
        guard let text = body,
              let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let detail = root["aweme_detail"] as? [String: Any] else { return }

        let detailId = Self.stringValue(detail["aweme_id"])
        if !awemeId.isEmpty && !detailId.isEmpty && detailId != awemeId { return }

        finish(["ok": true, "awemeDetail": detail])
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        finish(["ok": false, "error": error.localizedDescription])
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        finish(["ok": false, "error": error.localizedDescription])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(["ok": false, "error": "web content process terminated"])
    }

    private static let hookScript = """
    (function() {
      if (window.__moriDouyinDetailHooked) return;
      window.__moriDouyinDetailHooked = true;

      function isDetailUrl(url) {
        return typeof url === 'string' && url.indexOf('/aweme/v1/web/aweme/detail/') !== -1;
      }

      function post(text) {
        try {
          if (!text || text.indexOf('aweme_detail') === -1) return;
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.moriDouyinDetail) {
            window.webkit.messageHandlers.moriDouyinDetail.postMessage(String(text));
          }
        } catch (e) {}
      }

      try {
        var origOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function(method, url) {
          try { this.__moriDouyinUrl = String(url || ''); } catch (e) {}
          return origOpen.apply(this, arguments);
        };
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.send = function() {
          try {
            if (isDetailUrl(this.__moriDouyinUrl)) {
              this.addEventListener('load', function() {
                try {
                  if (this.responseType === 'json') {
                    post(JSON.stringify(this.response));
                  } else if (this.responseType === '' || this.responseType === 'text') {
                    post(this.responseText);
                  }
                } catch (e) {}
              });
            }
          } catch (e) {}
          return origSend.apply(this, arguments);
        };
      } catch (e) {}

      try {
        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function(input, init) {
            var url = typeof input === 'string' ? input : (input && input.url ? input.url : '');
            var promise = origFetch.apply(this, arguments);
            if (isDetailUrl(url)) {
              try {
                promise.then(function(response) {
                  try { response.clone().text().then(post); } catch (e) {}
                }).catch(function() {});
              } catch (e) {}
            }
            return promise;
          };
        }
      } catch (e) {}
    })();
    """
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
