import SwiftUI
import UIKit

/// Hardware-accelerated 3D book-cover closing transition matching the official Fanqie Novel video:
/// - Front cover's RIGHT edge (spine) is mathematically locked to the LEFT edge of the shrinking reader page.
/// - As you swipe right from the left edge, the cover swings closed (+78° -> 0° flat) while the whole book
///   scales down to reveal your real bookshelf underneath (100% reversible 1:1 at 60/120fps CoreAnimation).
/// - On release/dismiss, the flat cover flies and shrinks straight onto its exact bookshelf cover slot.
struct BookCoverReaderHost: UIViewControllerRepresentable {
    let launch: ReaderLaunchContext
    @ObservedObject var store: BookshelfStore
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> BookCoverContainerViewController {
        BookCoverContainerViewController(launch: launch, store: store, onDismiss: onDismiss)
    }

    func updateUIViewController(_ uiViewController: BookCoverContainerViewController, context: Context) {
        uiViewController.updateTheme(isDark: store.isDarkMode)
    }
}

final class BookCoverContainerViewController: UIViewController, UIGestureRecognizerDelegate {
    private let launch: ReaderLaunchContext
    private let store: BookshelfStore
    private let onDismiss: () -> Void

    private let scrimView = UIView()
    private let readerShadowWrapper = UIView()
    private let readerClipView = UIView()

    // Cover hinged on its RIGHT edge (spine) attached flush to the reader page's left edge
    private let bookCardView = UIView()
    private let bookCoverImageView = UIImageView()
    private let fallbackCoverView = UIView()
    private let fallbackTitleLabel = UILabel()
    private let fallbackAuthorLabel = UILabel()
    private let spineCreaseLayer = CAGradientLayer()

    private var hostingController: UIHostingController<ReaderView>!
    private var isDark: Bool
    private var isDismissing = false
    private var isPanActive = false
    private var hasAppearedOnce = false
    private var touchStartX: CGFloat = .greatestFiniteMagnitude
    private var coverTask: Task<Void, Never>?

    init(launch: ReaderLaunchContext, store: BookshelfStore, onDismiss: @escaping () -> Void) {
        self.launch = launch
        self.store = store
        self.onDismiss = onDismiss
        self.isDark = store.isDarkMode
        super.init(nibName: nil, bundle: nil)
        view.backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        coverTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = false

        // 1. Background dim scrim revealing the real bookshelf underneath
        scrimView.backgroundColor = UIColor.black
        scrimView.alpha = 0
        scrimView.isUserInteractionEnabled = false
        view.addSubview(scrimView)

        // 2. Reader page container anchored at LEFT-CENTER (0.0, 0.5) so spine X is exact!
        readerShadowWrapper.backgroundColor = .clear
        readerShadowWrapper.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        readerShadowWrapper.layer.shadowColor = UIColor.black.cgColor
        readerShadowWrapper.layer.shadowOffset = CGSize(width: 6, height: 10)
        readerShadowWrapper.layer.shadowRadius = 20
        readerShadowWrapper.layer.shadowOpacity = 0
        readerShadowWrapper.layer.allowsEdgeAntialiasing = true
        view.addSubview(readerShadowWrapper)

        readerClipView.backgroundColor = .clear
        readerClipView.layer.masksToBounds = true
        readerClipView.layer.cornerCurve = .continuous
        readerClipView.layer.cornerRadius = 0
        readerShadowWrapper.addSubview(readerClipView)

        let readerView = ReaderView(
            launch: launch,
            store: store,
            onRequestClose: { [weak self] in
                self?.animateClose()
            }
        )
        let host = UIHostingController(rootView: readerView)
        host.view.backgroundColor = .clear
        addChild(host)
        readerClipView.addSubview(host.view)
        host.didMove(toParent: self)
        self.hostingController = host

        // 3. 3D Front Cover hinged on RIGHT edge (1.0, 0.5) glued to reader page's left edge
        setupBookCardView()
        view.addSubview(bookCardView)
        bookCardView.isHidden = true

        // 4. Native left-edge pan gesture (36pt zone, zero delay for vertical scrolling)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        view.addGestureRecognizer(pan)

        preloadCoverImage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        scrimView.frame = bounds

        if !isPanActive && !isDismissing {
            readerShadowWrapper.bounds = bounds
            readerShadowWrapper.layer.position = CGPoint(x: 0, y: bounds.height * 0.5)
            readerShadowWrapper.layer.transform = CATransform3DIdentity
            readerClipView.frame = bounds
            hostingController.view.frame = readerClipView.bounds
            layoutBookCardGeometry(for: bounds.size)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasAppearedOnce else { return }
        hasAppearedOnce = true

        // Snappy open transition
        let w = max(view.bounds.width, 320)
        let h = max(view.bounds.height, 640)
        readerShadowWrapper.bounds = view.bounds
        readerShadowWrapper.layer.position = CGPoint(x: w * 0.20, y: h * 0.5)
        readerShadowWrapper.alpha = 0
        scrimView.alpha = 0
        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            usingSpringWithDamping: 0.94,
            initialSpringVelocity: 0.2,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.readerShadowWrapper.layer.position = CGPoint(x: 0, y: h * 0.5)
            self.readerShadowWrapper.alpha = 1
            self.scrimView.alpha = 0.55
        }
    }

    func updateTheme(isDark: Bool) {
        self.isDark = isDark
    }

    // MARK: - Cover Card Setup

    private func setupBookCardView() {
        bookCardView.backgroundColor = .clear
        bookCardView.isUserInteractionEnabled = false
        // RIGHT-edge hinge so the cover's right spine locks seamlessly onto the reader page's left edge
        bookCardView.layer.anchorPoint = CGPoint(x: 1.0, y: 0.5)
        bookCardView.layer.allowsEdgeAntialiasing = true
        bookCardView.layer.shadowColor = UIColor.black.cgColor
        bookCardView.layer.shadowOffset = CGSize(width: -6, height: 10)
        bookCardView.layer.shadowRadius = 18
        bookCardView.layer.shadowOpacity = 0.36

        bookCoverImageView.contentMode = .scaleAspectFill
        bookCoverImageView.clipsToBounds = true
        bookCoverImageView.layer.cornerRadius = 10
        bookCoverImageView.layer.cornerCurve = .continuous
        bookCoverImageView.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        bookCoverImageView.layer.borderWidth = 0.75
        bookCoverImageView.backgroundColor = UIColor(white: 0.95, alpha: 1)
        bookCardView.addSubview(bookCoverImageView)

        // Clean typographic fallback cover while image loads or if missing
        fallbackCoverView.layer.cornerRadius = 10
        fallbackCoverView.layer.cornerCurve = .continuous
        fallbackCoverView.clipsToBounds = true
        let grad = CAGradientLayer()
        grad.colors = [
            UIColor(red: 0.21, green: 0.19, blue: 0.17, alpha: 1).cgColor,
            UIColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1).cgColor
        ]
        grad.startPoint = CGPoint(x: 0, y: 0)
        grad.endPoint = CGPoint(x: 1, y: 1)
        grad.name = "fallbackGrad"
        fallbackCoverView.layer.insertSublayer(grad, at: 0)

        let accentBar = UIView()
        accentBar.backgroundColor = UIColor(red: 240/255, green: 112/255, blue: 48/255, alpha: 1)
        accentBar.layer.cornerRadius = 2
        accentBar.tag = 101
        fallbackCoverView.addSubview(accentBar)

        fallbackTitleLabel.text = launch.bookName
        fallbackTitleLabel.textColor = UIColor(white: 0.95, alpha: 1)
        fallbackTitleLabel.font = UIFont.systemFont(ofSize: 24, weight: .bold)
        fallbackTitleLabel.numberOfLines = 4
        fallbackTitleLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackTitleLabel)

        fallbackAuthorLabel.text = launch.author
        fallbackAuthorLabel.textColor = UIColor(white: 0.70, alpha: 1)
        fallbackAuthorLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        fallbackAuthorLabel.numberOfLines = 1
        fallbackAuthorLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackAuthorLabel)

        bookCardView.addSubview(fallbackCoverView)

        // Subtle spine fold highlight/shadow along the RIGHT edge (where it attaches to the page)
        spineCreaseLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.18).cgColor,
            UIColor.black.withAlphaComponent(0.28).cgColor
        ]
        spineCreaseLayer.locations = [0, 0.72, 1]
        spineCreaseLayer.startPoint = CGPoint(x: 0, y: 0.5)
        spineCreaseLayer.endPoint = CGPoint(x: 1, y: 0.5)
        bookCoverImageView.layer.addSublayer(spineCreaseLayer)
    }

    private func baseCoverSize(for size: CGSize) -> CGSize {
        // Matches official Fanqie proportions: at p=1 (scale=0.68), cover fills ~44% width x ~68% height
        let w = round(size.width * 0.64)
        let h = round(size.height)
        return CGSize(width: w, height: h)
    }

    private func layoutBookCardGeometry(for size: CGSize) {
        let coverSize = baseCoverSize(for: size)
        bookCardView.bounds = CGRect(origin: .zero, size: coverSize)
        layoutCoverSubviews(size: coverSize)
        bookCardView.layer.position = CGPoint(x: 0, y: size.height * 0.5)
    }

    private func layoutCoverSubviews(size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        bookCoverImageView.frame = rect
        fallbackCoverView.frame = rect
        spineCreaseLayer.frame = CGRect(x: max(0, size.width - 14), y: 0, width: 14, height: size.height)
        bookCardView.layer.shadowPath = UIBezierPath(roundedRect: rect, cornerRadius: bookCoverImageView.layer.cornerRadius).cgPath

        if let grad = fallbackCoverView.layer.sublayers?.first(where: { $0.name == "fallbackGrad" }) {
            grad.frame = rect
        }
        if let bar = fallbackCoverView.viewWithTag(101) {
            bar.frame = CGRect(x: (size.width - 32) / 2, y: size.height * 0.30, width: 32, height: 3.5)
        }
        fallbackTitleLabel.frame = CGRect(x: 16, y: size.height * 0.36, width: max(0, size.width - 32), height: size.height * 0.28)
        fallbackAuthorLabel.frame = CGRect(x: 16, y: size.height * 0.66, width: max(0, size.width - 32), height: 22)
    }

    private func preloadCoverImage() {
        guard let url = BookSourceClient.shared.resolveImageURL(launch.coverURL) else { return }
        let req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
        if let cached = URLCache.shared.cachedResponse(for: req),
           let img = UIImage(data: cached.data) {
            applyCoverImage(img)
            return
        }
        coverTask = Task { [weak self] in
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let img = UIImage(data: data) else { return }
            URLCache.shared.storeCachedResponse(CachedURLResponse(response: resp, data: data), for: req)
            await MainActor.run {
                self?.applyCoverImage(img)
            }
        }
    }

    private func applyCoverImage(_ img: UIImage) {
        bookCoverImageView.image = img
        fallbackCoverView.isHidden = true
    }

    // MARK: - 1:1 Frame-Locked CoreAnimation Update (Matches Official Video)

    private func applyTransition(progress rawP: CGFloat, disableImplicitActions: Bool) {
        let p = min(max(rawP, 0), 1)
        let size = view.bounds.size
        let w = max(size.width, 1)
        let h = max(size.height, 1)

        if disableImplicitActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }

        // Smooth ease-out curve for spine travel so cover swings right out effortlessly
        let eased = 1.0 - pow(1.0 - p, 1.45)

        // Real bookshelf fades from dimmed -> bright
        scrimView.alpha = 0.55 * (1.0 - p)

        // Shared spine geometry: both reader page left edge & cover right spine stay locked here
        let spineX = w * 0.45 * eased
        let centerY = h * (0.50 - 0.025 * p)
        let bookScale = 1.0 - 0.30 * p

        // 1. Reader page shrinks smoothly from left spine & reveals bookshelf on all 4 sides
        readerShadowWrapper.layer.position = CGPoint(x: spineX, y: centerY)
        readerShadowWrapper.layer.transform = CATransform3DMakeScale(bookScale, bookScale, 1.0)
        readerShadowWrapper.layer.shadowOpacity = Float(0.28 * min(1.0, p * 2.5))
        readerClipView.layer.cornerRadius = 14.0 * min(1.0, p * 2.0)

        // 2. Front cover hinged on RIGHT edge (anchorPoint 1.0, 0.5):
        // Positive Y rotation pulls LEFT edge (-x) toward camera (+z -> TALLER), exactly like the video!
        if p > 0.003 {
            bookCardView.isHidden = false
            bookCardView.alpha = min(1.0, p / 0.04)

            let angleProgress = min(1.0, p / 0.85)
            // Ease-out angle: +78 deg (almost standing off left edge) -> 0 deg (flat front-facing)
            let easedAngle = 1.0 - pow(1.0 - angleProgress, 1.8)
            let maxAngle: CGFloat = 1.36 // ~78°
            let angle = maxAngle * (1.0 - easedAngle)

            var t = CATransform3DIdentity
            t.m34 = -1.0 / 900.0
            t = CATransform3DScale(t, bookScale, bookScale, 1.0)
            t = CATransform3DRotate(t, angle, 0, 1, 0)

            bookCardView.layer.position = CGPoint(x: spineX, y: centerY)
            bookCardView.layer.transform = t
            spineCreaseLayer.opacity = Float(1.0 - easedAngle * 0.7)
        } else {
            bookCardView.isHidden = true
            bookCardView.alpha = 0
            bookCardView.layer.transform = CATransform3DIdentity
        }

        if disableImplicitActions {
            CATransaction.commit()
        }
    }

    // MARK: - Gesture Handling (Full-Height Left Region Trigger)

    private var leftTriggerWidth: CGFloat {
        // Covers the entire left side from top bar to home indicator (left 45% of screen width)
        max(120, view.bounds.width * 0.45)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !isDismissing else { return false }
        if presentedViewController != nil || hostingController.presentedViewController != nil {
            return false
        }
        let x = touch.location(in: view).x
        touchStartX = x
        // Only listen to touches starting inside the left 45% vertical strip (full height)
        return x >= 0 && x <= leftTriggerWidth
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !isDismissing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        if presentedViewController != nil || hostingController.presentedViewController != nil {
            return false
        }
        guard touchStartX <= leftTriggerWidth else { return false }
        let vel = pan.velocity(in: view)
        let trans = pan.translation(in: view)
        // Must move rightward
        guard vel.x > 0 && trans.x >= 0 else { return false }
        // Generous ratio near the left edge for casual one-handed thumb arcs; stricter further inward
        let ratio: CGFloat = touchStartX <= 64 ? 0.85 : 1.15
        return vel.x > abs(vel.y) * ratio
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Guarantees ScrollView inside ReaderView never steals a rightward swipe starting on the left side
        guard touchStartX <= leftTriggerWidth else { return false }
        return otherGestureRecognizer.view is UIScrollView
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let w = max(view.bounds.width, 1)
        let tx = max(0, pan.translation(in: view).x)
        let vx = pan.velocity(in: view).x
        // Complete flat cover close around ~56% screen drag, matching the official video comfortably
        let progress = min(max(tx / (w * 0.56), 0), 1)

        switch pan.state {
        case .began:
            isPanActive = true
            layoutBookCardGeometry(for: view.bounds.size)
            applyTransition(progress: progress, disableImplicitActions: true)

        case .changed:
            applyTransition(progress: progress, disableImplicitActions: true)

        case .ended, .cancelled, .failed:
            isPanActive = false
            let shouldClose = pan.state == .ended && (progress > 0.34 || (vx > 400 && tx > 22))
            if shouldClose {
                finishClosing(from: progress)
            } else {
                snapBackOpen()
            }

        default:
            break
        }
    }

    private func animateClose() {
        guard !isDismissing else { return }
        isDismissing = true
        layoutBookCardGeometry(for: view.bounds.size)
        applyTransition(progress: 0.01, disableImplicitActions: true)

        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            options: [.curveEaseOut]
        ) {
            self.applyTransition(progress: 1.0, disableImplicitActions: false)
        } completion: { _ in
            self.flyCoverToBookshelfSlot()
        }
    }

    private func finishClosing(from startProgress: CGFloat) {
        isDismissing = true
        if startProgress >= 0.92 {
            flyCoverToBookshelfSlot()
            return
        }
        let dur = max(0.12, Double(1.0 - startProgress) * 0.22)
        UIView.animate(
            withDuration: dur,
            delay: 0,
            options: [.curveEaseOut]
        ) {
            self.applyTransition(progress: 1.0, disableImplicitActions: false)
        } completion: { _ in
            self.flyCoverToBookshelfSlot()
        }
    }

    /// Final phase (matches video 07.200 -> 07.600): flat cover flies smoothly onto the exact shelf thumbnail!
    private func flyCoverToBookshelfSlot() {
        let targetGlobal = store.isShelfTabVisible ? store.shelfCoverFrames[launch.bookId] : nil
        let hasValidTarget = targetGlobal.map { rect in
            rect.width > 20 && rect.height > 20 && view.bounds.intersects(rect)
        } ?? false

        if let rect = targetGlobal, hasValidTarget {
            // Convert target to container coordinates
            let localRect = view.convert(rect, from: nil)
            UIView.animate(
                withDuration: 0.26,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0.2,
                options: [.curveEaseInOut]
            ) {
                self.scrimView.alpha = 0
                self.readerShadowWrapper.alpha = 0
                self.readerShadowWrapper.layer.transform = CATransform3DMakeScale(0.35, 0.35, 1.0)

                // Land flat onto exact shelf cover slot (anchorPoint is right-center 1.0, 0.5)
                self.bookCardView.layer.transform = CATransform3DIdentity
                self.bookCardView.bounds = CGRect(origin: .zero, size: localRect.size)
                self.bookCardView.layer.position = CGPoint(x: localRect.maxX, y: localRect.midY)
                self.bookCardView.layer.shadowOpacity = 0.08
                self.bookCoverImageView.layer.cornerRadius = 8
                self.fallbackCoverView.layer.cornerRadius = 8
                self.spineCreaseLayer.opacity = 0
                self.layoutCoverSubviews(size: localRect.size)
            } completion: { _ in
                self.bookCardView.isHidden = true
                self.onDismiss()
            }
        } else {
            // Book was opened from Discover or scrolled off-screen: gentle shrink & fade out
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                options: [.curveEaseIn]
            ) {
                self.scrimView.alpha = 0
                self.readerShadowWrapper.alpha = 0
                self.bookCardView.alpha = 0
                var t = CATransform3DIdentity
                t = CATransform3DScale(t, 0.38, 0.38, 1.0)
                self.bookCardView.layer.transform = t
            } completion: { _ in
                self.bookCardView.isHidden = true
                self.onDismiss()
            }
        }
    }

    private func snapBackOpen() {
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.25,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.applyTransition(progress: 0.0, disableImplicitActions: false)
        } completion: { _ in
            if !self.isPanActive && !self.isDismissing {
                self.bookCardView.isHidden = true
                self.readerShadowWrapper.layer.transform = CATransform3DIdentity
                self.readerShadowWrapper.layer.position = CGPoint(x: 0, y: self.view.bounds.height * 0.5)
                self.readerShadowWrapper.layer.shadowOpacity = 0
                self.readerClipView.layer.cornerRadius = 0
            }
        }
    }
}
