import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let titleLabel = UILabel()
    private let linkLabel = UILabel()
    private let hintLabel = UILabel()
    private let copyButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let buttonRow = UIStackView()

    private var extractedLink: String?
    private var didStart = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart else { return }
        didStart = true
        extractSharedLink { [weak self] link in
            DispatchQueue.main.async {
                self?.handleExtracted(link)
            }
        }
    }

    private func setupUI() {
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = UIColor(red: 229 / 255, green: 169 / 255, blue: 60 / 255, alpha: 1)
        spinner.startAnimating()

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "正在打开 Mori…"
        titleLabel.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        titleLabel.textAlignment = .center

        linkLabel.translatesAutoresizingMaskIntoConstraints = false
        linkLabel.font = UIFont.systemFont(ofSize: 13)
        linkLabel.textColor = .secondaryLabel
        linkLabel.textAlignment = .center
        linkLabel.numberOfLines = 2
        linkLabel.lineBreakMode = .byTruncatingMiddle

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.text = "无法自动打开 Mori。请复制链接后回到 Mori 粘贴解析。"
        hintLabel.font = UIFont.systemFont(ofSize: 13)
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.isHidden = true

        copyButton.setTitle("复制链接", for: .normal)
        copyButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)

        closeButton.setTitle("关闭", for: .normal)
        closeButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.axis = .horizontal
        buttonRow.spacing = 12
        buttonRow.distribution = .fillEqually
        buttonRow.addArrangedSubview(copyButton)
        buttonRow.addArrangedSubview(closeButton)
        buttonRow.isHidden = true

        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel, linkLabel, hintLabel, buttonRow])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func extractSharedLink(completion: @escaping (String?) -> Void) {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var textCandidates: [String] = []

        for item in items {
            if let text = item.attributedContentText?.string { textCandidates.append(text) }
            if let title = item.attributedTitle?.string { textCandidates.append(title) }
        }

        let providers = items.flatMap { $0.attachments ?? [] }
        if providers.isEmpty {
            completion(firstLink(in: textCandidates))
            return
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [String] = []

        func append(_ value: String) {
            guard !value.isEmpty else { return }
            lock.lock()
            collected.append(value)
            lock.unlock()
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { value, _ in
                    if let url = value as? URL {
                        append(url.absoluteString)
                    } else if let url = value as? NSURL, let absolute = url.absoluteString {
                        append(absolute)
                    } else if let text = value as? String {
                        append(text)
                    }
                    group.leave()
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { value, _ in
                    if let text = value as? String {
                        append(text)
                    } else if let attributed = value as? NSAttributedString {
                        append(attributed.string)
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let all = collected + textCandidates
            completion(self.firstLink(in: all))
        }
    }

    private func firstLink(in strings: [String]) -> String? {
        let pattern = #"https?://[^\s<>"'，。！？、；：（）【】《》]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        for text in strings {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, options: [], range: range),
                  let swiftRange = Range(match.range, in: text) else { continue }
            var link = String(text[swiftRange])
            link = link.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}>\""))
            if link.hasPrefix("http://") || link.hasPrefix("https://") {
                return link
            }
        }
        return nil
    }

    private func handleExtracted(_ link: String?) {
        guard let link = link, !link.isEmpty else {
            spinner.stopAnimating()
            titleLabel.text = "没有找到可解析的链接"
            linkLabel.text = "请确认分享内容里包含视频页面链接"
            hintLabel.text = "回到来源 App 重新分享，或在 Mori 里直接粘贴链接。"
            hintLabel.isHidden = false
            closeButton.setTitle("关闭", for: .normal)
            buttonRow.isHidden = false
            return
        }

        extractedLink = link
        linkLabel.text = link

        var components = URLComponents()
        components.scheme = "mori"
        components.host = "parse"
        components.queryItems = [URLQueryItem(name: "url", value: link)]
        guard let deepLink = components.url else {
            showFallback()
            return
        }
        openMainApp(deepLink)
    }

    private func openMainApp(_ url: URL) {
        if let context = extensionContext {
            context.open(url) { [weak self] success in
                DispatchQueue.main.async {
                    if success {
                        self?.finishAndClose()
                    } else if self?.openViaResponderChain(url) == true {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            self?.finishAndClose()
                        }
                    } else {
                        self?.showFallback()
                    }
                }
            }
            return
        }
        if openViaResponderChain(url) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.finishAndClose()
            }
        } else {
            showFallback()
        }
    }

    /// UIKit keeps UIApplication out of app extensions, but the responder chain still reaches it.
    /// `openURL:` is legacy but works for this self-signed personal build.
    private func openViaResponderChain(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:")
        let appClass: AnyClass? = NSClassFromString("UIApplication")
        var responder: UIResponder? = self
        while let current = responder {
            if let appClass = appClass,
               current.isKind(of: appClass),
               current.responds(to: selector) {
                _ = current.perform(selector, with: url)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func showFallback() {
        spinner.stopAnimating()
        titleLabel.text = "无法自动打开 Mori"
        hintLabel.isHidden = false
        buttonRow.isHidden = false
    }

    private func finishAndClose() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func copyTapped() {
        UIPasteboard.general.string = extractedLink
        copyButton.setTitle("已复制", for: .normal)
    }

    @objc private func closeTapped() {
        finishAndClose()
    }
}
