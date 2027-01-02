import AVFoundation
import AVKit
import UIKit
import UniformTypeIdentifiers

struct MoriInlineFrameData {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let viewportWidth: CGFloat
    let viewportHeight: CGFloat
    let radius: CGFloat
    let visible: Bool

    init?(dict: [String: Any]) {
        func number(_ key: String) -> CGFloat {
            if let value = dict[key] as? NSNumber { return CGFloat(value.doubleValue) }
            if let value = dict[key] as? Double { return CGFloat(value) }
            if let value = dict[key] as? Int { return CGFloat(value) }
            return 0
        }
        func bool(_ key: String, fallback: Bool) -> Bool {
            if let value = dict[key] as? Bool { return value }
            if let value = dict[key] as? NSNumber { return value.boolValue }
            return fallback
        }

        let width = number("width")
        let height = number("height")
        guard width > 0, height > 0 else { return nil }
        self.x = number("x")
        self.y = number("y")
        self.width = width
        self.height = height
        self.viewportWidth = max(number("viewportWidth"), 1)
        self.viewportHeight = max(number("viewportHeight"), 1)
        self.radius = max(number("radius"), 0)
        self.visible = bool("visible", fallback: true)
    }
}

// MARK: - Resource loader (adds Referer/User-Agent and streams byte ranges)

final class MoriStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let customScheme = "mori-stream"

    let workQueue = DispatchQueue(label: "com.mori.inline.stream.loader")

    private let originalScheme: String
    private let headers: [String: String]
    private var session: URLSession!
    private var contextsByTask: [Int: LoadingContext] = [:]
    private var contextsByRequest: [ObjectIdentifier: LoadingContext] = [:]

    private final class LoadingContext {
        let loadingRequest: AVAssetResourceLoadingRequest
        let offset: Int64
        let requestedLength: Int64
        let infoOnly: Bool
        var task: URLSessionDataTask?
        var skipBytes: Int64 = 0
        var deliveredBytes: Int64 = 0
        var contentInfoFilled = false
        var finished = false

        init(
            loadingRequest: AVAssetResourceLoadingRequest,
            offset: Int64,
            requestedLength: Int64,
            infoOnly: Bool
        ) {
            self.loadingRequest = loadingRequest
            self.offset = offset
            self.requestedLength = requestedLength
            self.infoOnly = infoOnly
        }
    }

    init(url: URL, headers: [String: String]) {
        self.originalScheme = url.scheme ?? "https"
        self.headers = headers
        super.init()

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldUsePipelining = true
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300

        let delegateQueue = OperationQueue()
        delegateQueue.name = "com.mori.inline.stream.session"
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func makeAssetURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.scheme = Self.customScheme
        return components.url ?? url
    }

    private func restoreURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.scheme = originalScheme
        return components.url
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let requestURL = loadingRequest.request.url, let realURL = restoreURL(requestURL) else {
            loadingRequest.finishLoading(
                with: NSError(
                    domain: "MoriStream",
                    code: -1000,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid stream URL"]
                )
            )
            return false
        }

        let dataRequest = loadingRequest.dataRequest
        let infoOnly = dataRequest == nil
        let offset = Int64(dataRequest?.requestedOffset ?? 0)
        let length = Int64(dataRequest?.requestedLength ?? 0)

        var request = URLRequest(url: realURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        var mergedHeaders = headers
        if mergedHeaders["User-Agent"] == nil && mergedHeaders["user-agent"] == nil {
            mergedHeaders["User-Agent"] =
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        }
        for (key, value) in mergedHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        if infoOnly {
            request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        } else if length > 0 {
            let end = offset + max(length, 1) - 1
            request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        } else {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }

        let task = session.dataTask(with: request)
        let context = LoadingContext(
            loadingRequest: loadingRequest,
            offset: offset,
            requestedLength: length,
            infoOnly: infoOnly
        )
        context.task = task
        contextsByTask[task.taskIdentifier] = context
        contextsByRequest[ObjectIdentifier(loadingRequest)] = context
        task.resume()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        guard let context = contextsByRequest.removeValue(forKey: ObjectIdentifier(loadingRequest)) else {
            return
        }
        context.finished = true
        if let task = context.task {
            contextsByTask.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        workQueue.async { [weak self] in
            self?.handle(response: response, for: dataTask)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        workQueue.async { [weak self] in
            self?.handle(data: data, for: dataTask)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        workQueue.async { [weak self] in
            self?.handleCompletion(for: task, error: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirected = request
        for (key, value) in headers {
            redirected.setValue(value, forHTTPHeaderField: key)
        }
        completionHandler(redirected)
    }

    private func handle(response: URLResponse, for task: URLSessionDataTask) {
        guard let context = contextsByTask[task.taskIdentifier], !context.finished else {
            return
        }
        guard let http = response as? HTTPURLResponse else {
            finishContext(
                for: task,
                error: NSError(
                    domain: "MoriStream",
                    code: -1001,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid stream response"]
                ),
                cancelTask: true
            )
            return
        }

        let status = http.statusCode
        if context.infoOnly {
            guard status == 200 || status == 206 else {
                finishContext(
                    for: task,
                    error: NSError(
                        domain: "MoriStream",
                        code: status,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"]
                    ),
                    cancelTask: true
                )
                return
            }
            fillContentInfo(context, response: http)
            finishContext(for: task, error: nil, cancelTask: true)
            return
        }

        guard status == 200 || status == 206 else {
            finishContext(
                for: task,
                error: NSError(
                    domain: "MoriStream",
                    code: status,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"]
                ),
                cancelTask: true
            )
            return
        }

        if status == 200 && context.offset > 0 {
            // Server ignored Range; discard bytes before the requested offset.
            context.skipBytes = context.offset
        }
        fillContentInfo(context, response: http)
    }

    private func handle(data: Data, for task: URLSessionDataTask) {
        guard let context = contextsByTask[task.taskIdentifier], !context.finished, !context.infoOnly,
              let dataRequest = context.loadingRequest.dataRequest else {
            return
        }

        var chunk = data
        if context.skipBytes > 0 {
            if Int64(chunk.count) <= context.skipBytes {
                context.skipBytes -= Int64(chunk.count)
                return
            }
            let drop = Int(context.skipBytes)
            chunk = Data(chunk.dropFirst(drop))
            context.skipBytes = 0
        }

        if context.requestedLength > 0 {
            let remaining = context.requestedLength - context.deliveredBytes
            if remaining <= 0 {
                finishContext(for: task, error: nil, cancelTask: true)
                return
            }
            if Int64(chunk.count) > remaining {
                chunk = Data(chunk.prefix(Int(remaining)))
            }
        }

        guard !chunk.isEmpty else { return }
        dataRequest.respond(with: chunk)
        context.deliveredBytes += Int64(chunk.count)

        if context.requestedLength > 0 && context.deliveredBytes >= context.requestedLength {
            finishContext(for: task, error: nil, cancelTask: true)
        }
    }

    private func handleCompletion(for task: URLSessionTask, error: Error?) {
        guard let context = contextsByTask[task.taskIdentifier] else { return }
        if context.finished {
            contextsByTask.removeValue(forKey: task.taskIdentifier)
            contextsByRequest.removeValue(forKey: ObjectIdentifier(context.loadingRequest))
            return
        }
        if let error = error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finishContext(for: task, error: nil)
            } else {
                finishContext(for: task, error: error)
            }
        } else {
            finishContext(for: task, error: nil)
        }
    }

    private func fillContentInfo(_ context: LoadingContext, response: HTTPURLResponse) {
        guard !context.contentInfoFilled, let info = context.loadingRequest.contentInformationRequest else {
            return
        }

        let mime = response.mimeType ?? "video/mp4"
        info.contentType = UTType(mimeType: mime)?.identifier ?? UTType.movie.identifier

        var total: Int64 = 0
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let tail = contentRange[contentRange.index(after: slash)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            total = Int64(tail) ?? 0
        }
        if total <= 0, let contentLength = response.value(forHTTPHeaderField: "Content-Length"),
           let parsed = Int64(contentLength) {
            total = parsed
        }
        if total <= 0 {
            total = response.expectedContentLength
        }
        if total > 0 {
            info.contentLength = total
        }
        info.isByteRangeAccessSupported = true
        context.contentInfoFilled = true
    }

    private func finishContext(for task: URLSessionTask, error: Error?, cancelTask: Bool = false) {
        guard let context = contextsByTask.removeValue(forKey: task.taskIdentifier) else { return }
        contextsByRequest.removeValue(forKey: ObjectIdentifier(context.loadingRequest))
        guard !context.finished else { return }
        context.finished = true
        if cancelTask {
            context.task?.cancel()
        }
        if let error = error {
            context.loadingRequest.finishLoading(with: error)
        } else {
            context.loadingRequest.finishLoading()
        }
    }
}

// MARK: - Inline player view

final class MoriInlinePlayerView: UIView, UIGestureRecognizerDelegate {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var onPlayPause: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onMuteToggle: (() -> Void)?
    var onFullscreen: (() -> Void)?

    private let gradientLayer = CAGradientLayer()
    private let bottomBar = UIStackView()
    private let playPauseButton = UIButton(type: .system)
    private let currentLabel = UILabel()
    private let slider = UISlider()
    private let durationLabel = UILabel()
    private let muteButton = UIButton(type: .system)
    private let fullscreenButton = UIButton(type: .system)
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let bigPlayButton = UIButton(type: .system)

    private var duration: Double = 0
    private var isScrubbing = false
    private var isPlaying = false
    private var isLoading = true
    private var controlsVisible = true
    private var hideWorkItem: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        hideWorkItem?.cancel()
    }

    private func setup() {
        backgroundColor = .black
        clipsToBounds = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.black.cgColor
        isUserInteractionEnabled = true

        gradientLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.78).cgColor
        ]
        gradientLayer.locations = [0, 1]
        layer.addSublayer(gradientLayer)

        bottomBar.axis = .horizontal
        bottomBar.alignment = .center
        bottomBar.spacing = 8
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomBar)

        configureButton(playPauseButton, symbol: "pause.fill", size: 16)
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        playPauseButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        playPauseButton.heightAnchor.constraint(equalToConstant: 28).isActive = true

        for label in [currentLabel, durationLabel] {
            label.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .center
            label.text = "0:00"
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 36).isActive = true
        }

        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.35)
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.value = 0
        slider.isEnabled = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderValueChanged), for: .valueChanged)
        slider.addTarget(
            self,
            action: #selector(sliderTouchUp),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )

        configureButton(muteButton, symbol: "speaker.wave.2.fill", size: 15)
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
        muteButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        muteButton.heightAnchor.constraint(equalToConstant: 28).isActive = true

        configureButton(fullscreenButton, symbol: "arrow.up.left.and.arrow.down.right", size: 14)
        fullscreenButton.addTarget(self, action: #selector(fullscreenTapped), for: .touchUpInside)
        fullscreenButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        fullscreenButton.heightAnchor.constraint(equalToConstant: 28).isActive = true

        [playPauseButton, currentLabel, slider, durationLabel, muteButton, fullscreenButton]
            .forEach { bottomBar.addArrangedSubview($0) }

        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            bottomBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            bottomBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bottomBar.heightAnchor.constraint(equalToConstant: 30)
        ])

        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.backgroundColor = UIColor(red: 234 / 255, green: 88 / 255, blue: 12 / 255, alpha: 1)
        badgeContainer.layer.cornerRadius = 6
        badgeContainer.layer.masksToBounds = true
        addSubview(badgeContainer)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .heavy)
        badgeLabel.textColor = .white
        badgeLabel.text = "预览"
        badgeContainer.addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            badgeContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            badgeContainer.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 4),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -4)
        ])

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        bigPlayButton.translatesAutoresizingMaskIntoConstraints = false
        bigPlayButton.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        bigPlayButton.layer.cornerRadius = 29
        bigPlayButton.layer.borderWidth = 1
        bigPlayButton.layer.borderColor = UIColor.white.withAlphaComponent(0.38).cgColor
        bigPlayButton.tintColor = .white
        bigPlayButton.setImage(
            UIImage(
                systemName: "play.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .bold)
            ),
            for: .normal
        )
        bigPlayButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        addSubview(bigPlayButton)
        NSLayoutConstraint.activate([
            bigPlayButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            bigPlayButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            bigPlayButton.widthAnchor.constraint(equalToConstant: 58),
            bigPlayButton.heightAnchor.constraint(equalToConstant: 58)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)

        updatePlaybackUI()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gradientHeight = min(64, bounds.height)
        gradientLayer.frame = CGRect(
            x: 0,
            y: max(0, bounds.height - gradientHeight),
            width: bounds.width,
            height: gradientHeight
        )
    }

    private func configureButton(_ button: UIButton, symbol: String, size: CGFloat) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.tintColor = .white
        button.setImage(
            UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            ),
            for: .normal
        )
    }

    func attach(player: AVPlayer) {
        playerLayer.player = player
    }

    func detachPlayer() {
        playerLayer.player = nil
    }

    func setBadge(_ text: String) {
        badgeLabel.text = text
    }

    func setLoading(_ loading: Bool) {
        isLoading = loading
        if loading {
            cancelHideControls()
            setControlsVisible(true, animated: true)
        } else if isPlaying {
            scheduleHideControls()
        }
        updatePlaybackUI()
    }

    func setPlaying(_ playing: Bool) {
        isPlaying = playing
        if playing {
            scheduleHideControls()
        } else {
            cancelHideControls()
            setControlsVisible(true, animated: true)
        }
        updatePlaybackUI()
    }

    func setMuted(_ muted: Bool) {
        let symbol = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        muteButton.setImage(
            UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            ),
            for: .normal
        )
    }

    func updateTime(current: Double, duration: Double) {
        self.duration = duration.isFinite && duration > 0 ? duration : 0
        durationLabel.text = formatTime(self.duration)
        slider.isEnabled = self.duration > 0
        if self.duration > 0 {
            if !isScrubbing {
                let progress = Float(max(0, min(1, current / self.duration)))
                slider.value = progress
                currentLabel.text = formatTime(max(0, current))
            }
        } else {
            slider.value = 0
            currentLabel.text = "0:00"
        }
    }

    private func updatePlaybackUI() {
        let playSymbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseButton.setImage(
            UIImage(
                systemName: playSymbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            ),
            for: .normal
        )
        if isLoading {
            spinner.startAnimating()
            bigPlayButton.isHidden = true
        } else {
            spinner.stopAnimating()
            bigPlayButton.isHidden = isPlaying
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        controlsVisible = visible
        let apply = {
            self.bottomBar.alpha = visible ? 1 : 0
            self.gradientLayer.opacity = visible ? 1 : 0
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: apply)
        } else {
            apply()
        }
    }

    private func cancelHideControls() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    private func scheduleHideControls() {
        cancelHideControls()
        guard isPlaying, !isLoading, !isScrubbing else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isPlaying, !self.isScrubbing else { return }
            self.setControlsVisible(false, animated: true)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    @objc private func playPauseTapped() {
        setControlsVisible(true, animated: true)
        onPlayPause?()
    }

    @objc private func muteTapped() {
        setControlsVisible(true, animated: true)
        onMuteToggle?()
        if isPlaying { scheduleHideControls() }
    }

    @objc private func fullscreenTapped() {
        onFullscreen?()
    }

    @objc private func sliderTouchDown() {
        isScrubbing = true
        cancelHideControls()
        setControlsVisible(true, animated: false)
    }

    @objc private func sliderValueChanged() {
        guard duration > 0 else { return }
        currentLabel.text = formatTime(Double(slider.value) * duration)
    }

    @objc private func sliderTouchUp() {
        guard isScrubbing else { return }
        isScrubbing = false
        let target = Double(slider.value) * duration
        onSeek?(target)
        if isPlaying { scheduleHideControls() }
    }

    @objc private func handleTap() {
        if controlsVisible && isPlaying {
            setControlsVisible(false, animated: true)
        } else {
            setControlsVisible(true, animated: true)
            if isPlaying { scheduleHideControls() }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        if touched is UIControl { return false }
        if touched === bottomBar || touched.isDescendant(of: bottomBar) { return false }
        return true
    }
}

// MARK: - Inline player controller

final class InlineOverlayHostView: UIView {
    weak var interactiveView: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let target = interactiveView, !isHidden, alpha > 0.01 else { return nil }
        let pointInTarget = convert(point, to: target)
        guard target.bounds.contains(pointInTarget) else { return nil }
        return super.hitTest(point, with: event)
    }
}

final class MoriFullscreenPlayerViewController: AVPlayerViewController {
    var onDismiss: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent {
            onDismiss?()
        }
    }
}

final class MoriInlinePlayerController: NSObject {
    var onEvent: ((String, String, String) -> Void)?

    private weak var parentViewController: UIViewController?
    private weak var webView: UIView?

    private let overlayHost = InlineOverlayHostView()
    private let playerView = MoriInlinePlayerView()

    private var loader: MoriStreamResourceLoader?
    private var asset: AVURLAsset?
    private var playerItem: AVPlayerItem?
    private var player: AVPlayer?

    private var currentId = ""
    private var lastFrame: MoriInlineFrameData?
    private var loopEnabled = true
    private var pendingAutoplay = false
    private var didFail = false
    private var isFullscreen = false
    private weak var fullscreenVC: MoriFullscreenPlayerViewController?

    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var periodicTimeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var timeoutWorkItem: DispatchWorkItem?

    init(parentViewController: UIViewController, webView: UIView) {
        self.parentViewController = parentViewController
        self.webView = webView
        super.init()

        overlayHost.backgroundColor = .clear
        overlayHost.isOpaque = false
        overlayHost.clipsToBounds = true
        overlayHost.isUserInteractionEnabled = true
        overlayHost.isHidden = true
        overlayHost.interactiveView = playerView
        overlayHost.addSubview(playerView)
        parentViewController.view.addSubview(overlayHost)

        playerView.onPlayPause = { [weak self] in self?.togglePlayPause() }
        playerView.onSeek = { [weak self] seconds in self?.seek(to: seconds) }
        playerView.onMuteToggle = { [weak self] in self?.toggleMute() }
        playerView.onFullscreen = { [weak self] in self?.presentFullscreen() }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(orientationChanged),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        cleanupObservers()
        overlayHost.removeFromSuperview()
    }

    func play(config: [String: Any]) {
        guard
            let id = config["id"] as? String,
            !id.isEmpty,
            let urlString = config["url"] as? String,
            let url = URL(string: urlString),
            let frame = MoriInlineFrameData(dict: config)
        else {
            return
        }

        stopInternal()
        didFail = false
        currentId = id
        lastFrame = frame
        let headers = Self.stringHeaders(from: config["headers"])
        let badgeText = config["badgeText"] as? String ?? ""
        loopEnabled = Self.boolValue(config["loop"], fallback: true)
        pendingAutoplay = Self.boolValue(config["autoplay"], fallback: true)

        guard let parentVC = parentViewController, let webView = webView, let rootView = parentVC.view else {
            failCurrent("Preview host unavailable")
            return
        }

        if overlayHost.superview !== rootView {
            rootView.addSubview(overlayHost)
        }
        rootView.bringSubviewToFront(overlayHost)
        applyFrame(frame)

        playerView.setBadge(badgeText)
        playerView.setLoading(true)
        playerView.setPlaying(false)
        playerView.setMuted(false)
        playerView.updateTime(current: 0, duration: 0)

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        let streamLoader = MoriStreamResourceLoader(url: url, headers: headers)
        self.loader = streamLoader
        let assetURL = streamLoader.makeAssetURL(from: url)
        let asset = AVURLAsset(
            url: assetURL,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        asset.resourceLoader.setDelegate(streamLoader, queue: streamLoader.workQueue)
        self.asset = asset

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 2
        self.playerItem = item

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .none
        self.player = player
        playerView.attach(player: player)
        setupObservers(for: item, player: player)
        startTimeout()

        _ = webView
    }

    func updateFrame(dict: [String: Any]) {
        guard let id = dict["id"] as? String, !currentId.isEmpty, id == currentId,
              let frame = MoriInlineFrameData(dict: dict) else {
            return
        }
        lastFrame = frame
        applyFrame(frame)
    }

    func stop(id: String) {
        guard !id.isEmpty, id == currentId else { return }
        stopInternal()
    }

    func pause(id: String) {
        guard id == currentId else { return }
        player?.pause()
        syncPlaybackState()
    }

    func destroy() {
        stopInternal()
        onEvent = nil
        NotificationCenter.default.removeObserver(self)
        overlayHost.removeFromSuperview()
    }

    private static func stringHeaders(from raw: Any?) -> [String: String] {
        if let headers = raw as? [String: String] { return headers }
        if let headers = raw as? [String: Any] {
            var result: [String: String] = [:]
            for (key, value) in headers {
                if let text = value as? String {
                    result[key] = text
                }
            }
            return result
        }
        return [:]
    }

    private static func boolValue(_ raw: Any?, fallback: Bool) -> Bool {
        if let value = raw as? Bool { return value }
        if let value = raw as? NSNumber { return value.boolValue }
        return fallback
    }

    private func applyFrame(_ frame: MoriInlineFrameData) {
        guard let parentVC = parentViewController, let webView = webView, let rootView = parentVC.view else {
            return
        }

        if isFullscreen {
            overlayHost.isHidden = true
            return
        }

        let hostFrame = webView.convert(webView.bounds, to: rootView)
        if overlayHost.superview !== rootView {
            rootView.addSubview(overlayHost)
        }
        overlayHost.frame = hostFrame

        let viewportWidth = max(frame.viewportWidth, 1)
        let scale = webView.bounds.width > 0 ? webView.bounds.width / viewportWidth : 1
        let rectInHost = CGRect(
            x: frame.x * scale,
            y: frame.y * scale,
            width: max(frame.width * scale, 0),
            height: max(frame.height * scale, 0)
        )
        playerView.frame = rectInHost
        playerView.layer.cornerRadius = max(frame.radius * scale, 0)
        playerView.layer.masksToBounds = true

        let intersects = rectInHost.width > 1 && rectInHost.height > 1 && rectInHost.intersects(overlayHost.bounds)
        let shouldShow = frame.visible && intersects
        overlayHost.isHidden = !shouldShow

        if !frame.visible {
            player?.pause()
            syncPlaybackState()
        }
    }

    private func setupObservers(for item: AVPlayerItem, player: AVPlayer) {
        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            DispatchQueue.main.async {
                self?.handleItemStatusChange(item)
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new, .initial]) { [weak self] player, _ in
            DispatchQueue.main.async {
                self?.handleTimeControlChange(player.timeControlStatus)
            }
        }
        periodicTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            self?.handleTimeUpdate(time)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.handlePlaybackEnd()
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self?.failCurrent(error?.localizedDescription ?? "Playback failed")
        }
    }

    private func handleItemStatusChange(_ item: AVPlayerItem) {
        guard item === playerItem else { return }
        switch item.status {
        case .readyToPlay:
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            playerView.setLoading(false)
            let duration = item.duration.seconds
            if duration.isFinite && duration > 0 {
                playerView.updateTime(current: 0, duration: duration)
            }
            if pendingAutoplay {
                pendingAutoplay = false
                player?.play()
            } else {
                syncPlaybackState()
            }
        case .failed:
            failCurrent(item.error?.localizedDescription ?? "Unable to load video")
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleTimeControlChange(_ status: AVPlayer.TimeControlStatus) {
        guard player != nil else { return }
        switch status {
        case .playing:
            playerView.setLoading(false)
            playerView.setPlaying(true)
        case .waitingToPlayAtSpecifiedRate:
            playerView.setLoading(true)
            playerView.setPlaying(true)
        case .paused:
            if playerItem?.status == .readyToPlay {
                playerView.setLoading(false)
            }
            playerView.setPlaying(false)
        @unknown default:
            break
        }
    }

    private func handleTimeUpdate(_ time: CMTime) {
        guard let player = player else { return }
        let current = time.seconds
        guard current.isFinite else { return }
        var duration = player.currentItem?.duration.seconds ?? 0
        if !duration.isFinite || duration <= 0 {
            duration = player.currentItem?.asset.duration.seconds ?? 0
        }
        playerView.updateTime(
            current: max(0, current),
            duration: duration.isFinite ? max(0, duration) : 0
        )
    }

    private func handlePlaybackEnd() {
        if loopEnabled {
            player?.seek(to: .zero)
            player?.play()
        } else {
            playerView.setLoading(false)
            playerView.setPlaying(false)
        }
    }

    private func syncPlaybackState() {
        guard let player = player else { return }
        let playing = player.timeControlStatus == .playing || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if playerItem?.status != .readyToPlay && !playing {
            playerView.setPlaying(false)
            return
        }
        playerView.setLoading(player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        playerView.setPlaying(playing)
    }

    private func togglePlayPause() {
        guard let player = player else { return }
        if player.timeControlStatus == .paused {
            if let duration = player.currentItem?.duration.seconds,
               duration.isFinite,
               player.currentTime().seconds >= duration - 0.15 {
                player.seek(to: .zero)
            }
            if player.currentItem?.status == .readyToPlay {
                player.play()
            } else {
                pendingAutoplay = true
            }
        } else {
            pendingAutoplay = false
            player.pause()
        }
    }

    private func seek(to seconds: Double) {
        guard let player = player else { return }
        var target = max(0, seconds)
        if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 {
            target = min(target, duration)
        }
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func toggleMute() {
        guard let player = player else { return }
        player.isMuted.toggle()
        playerView.setMuted(player.isMuted)
    }

    private func presentFullscreen() {
        guard let player = player, let parentVC = parentViewController, fullscreenVC == nil else { return }
        let vc = MoriFullscreenPlayerViewController()
        vc.player = player
        vc.videoGravity = .resizeAspect
        vc.modalPresentationStyle = .fullScreen
        vc.modalTransitionStyle = .crossDissolve
        vc.onDismiss = { [weak self] in
            guard let self = self else { return }
            self.fullscreenVC = nil
            self.isFullscreen = false
            guard !self.currentId.isEmpty else { return }
            if let frame = self.lastFrame {
                self.applyFrame(frame)
            }
            self.syncPlaybackState()
        }
        fullscreenVC = vc
        isFullscreen = true
        overlayHost.isHidden = true
        parentVC.present(vc, animated: true, completion: nil)
    }

    private func startTimeout() {
        timeoutWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let item = self.playerItem else { return }
            if item.status != .readyToPlay {
                self.failCurrent("Preview timeout")
            }
        }
        timeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    private func failCurrent(_ message: String) {
        guard !didFail, !currentId.isEmpty else { return }
        didFail = true
        let failedId = currentId
        stopInternal()
        onEvent?(failedId, "error", message)
    }

    private func cleanupObservers() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let observer = periodicTimeObserver, let player = player {
            player.removeTimeObserver(observer)
        }
        periodicTimeObserver = nil
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        endObserver = nil
        if let observer = failureObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        failureObserver = nil
    }

    private func stopInternal() {
        cleanupObservers()

        if let vc = fullscreenVC {
            vc.onDismiss = nil
            vc.dismiss(animated: false, completion: nil)
            fullscreenVC = nil
        }
        isFullscreen = false

        player?.pause()
        playerView.detachPlayer()
        if let asset = asset {
            asset.resourceLoader.setDelegate(nil, queue: loader?.workQueue)
        }
        player = nil
        playerItem = nil
        asset = nil
        loader = nil
        overlayHost.isHidden = true
        currentId = ""
        pendingAutoplay = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    @objc private func appWillResignActive(_ notification: Notification) {
        player?.pause()
        syncPlaybackState()
    }

    @objc private func orientationChanged(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self, !self.currentId.isEmpty, let frame = self.lastFrame else { return }
            self.applyFrame(frame)
        }
    }
}
