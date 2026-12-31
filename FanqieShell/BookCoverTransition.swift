import SwiftUI
import UIKit

/// Hardware-accelerated Apple iBooks / MOGOpenBookSegue-style 3D hardcover book-closing transition:
/// - Both the shrinking reader page AND the front cover share the EXACT same LEFT spine (`anchorPoint = 0, 0.5`).
/// - Swiping right from anywhere on the left 45% of the screen swings the hardcover cover from
///   `-128°` (warm cream inside flyleaf rising from left edge) through `-90°` (flips cleanly to the
///   FULL un-cropped 3:4 book cover art) down to `0°` (shut completely flat ON TOP OF the reader page),
///   revealing realistic ivory page-stack thickness and your real bookshelf underneath!
/// - On release (or tapping `<`), the closed 3D book flies smoothly into its exact bookshelf cover slot.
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

    // Right page (the live reader view) + cast shadow veil as cover closes over it
    private let readerShadowWrapper = UIView()
    private let pageStackEdgeView = UIView()
    private let readerClipView = UIView()
    private let pageDimOverlay = UIView()

    // Front hardcover hinged on the EXACT same LEFT spine as the reader page
    private let frontCoverPivot = UIView()
    private let frontCoverFace = UIView()
    private let coverImageView = UIImageView()
    private let fallbackCoverView = UIView()
    private let fallbackTitleLabel = UILabel()
    private let fallbackAuthorLabel = UILabel()
    private let frontSpineShadow = CAGradientLayer()
    private let frontCoverShadeOverlay = UIView()

    // Inside flyleaf (visible while cover angle < -90°)
    private let insideFlyleafFace = UIView()
    private let insideSpineShadow = CAGradientLayer()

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

        // 1. Dimmed scrim over the real bookshelf behind
        scrimView.backgroundColor = .black
        scrimView.alpha = 0
        scrimView.isUserInteractionEnabled = false
        view.addSubview(scrimView)

        // 2. Reader page (anchored at LEFT-CENTER 0.0, 0.5)
        readerShadowWrapper.backgroundColor = .clear
        readerShadowWrapper.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        readerShadowWrapper.layer.shadowColor = UIColor.black.cgColor
        readerShadowWrapper.layer.shadowOffset = CGSize(width: 0, height: 14)
        readerShadowWrapper.layer.shadowRadius = 24
        readerShadowWrapper.layer.shadowOpacity = 0
        readerShadowWrapper.layer.allowsEdgeAntialiasing = true
        view.addSubview(readerShadowWrapper)

        // Isometric paper-stack thickness edge peeking on the right & bottom of the shrinking book
        setupPageStackEdge()
        readerShadowWrapper.addSubview(pageStackEdgeView)
        pageStackEdgeView.alpha = 0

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

        // Soft cast shadow falling onto the reader page as the hardcover shuts over it
        pageDimOverlay.backgroundColor = .black
        pageDimOverlay.alpha = 0
        pageDimOverlay.isUserInteractionEnabled = false
        readerClipView.addSubview(pageDimOverlay)

        // 3. Hardcover front cover hinged on the EXACT same LEFT spine (0.0, 0.5)
        setupCoverPivot()
        view.addSubview(frontCoverPivot)
        frontCoverPivot.isHidden = true

        // 4. Full-height left-region pan gesture (left 45% width, top to bottom)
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
            hostingController.view.frame = bounds
            pageDimOverlay.frame = bounds
            pageStackEdgeView.frame = bounds
            layoutCoverGeometry(size: bounds.size)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasAppearedOnce else { return }
        hasAppearedOnce = true

        // Crisp subtle slide-in open transition
        let w = max(view.bounds.width, 320)
        let h = max(view.bounds.height, 640)
        readerShadowWrapper.bounds = view.bounds
        readerShadowWrapper.layer.position = CGPoint(x: w * 0.16, y: h * 0.5)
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

    // MARK: - Subview Setup

    private func setupPageStackEdge() {
        pageStackEdgeView.backgroundColor = UIColor(red: 242/255, green: 238/255, blue: 230/255, alpha: 1)
        pageStackEdgeView.layer.cornerRadius = 10
        pageStackEdgeView.layer.cornerCurve = .continuous
        pageStackEdgeView.layer.borderColor = UIColor.black.withAlphaComponent(0.14).cgColor
        pageStackEdgeView.layer.borderWidth = 0.75
        pageStackEdgeView.isUserInteractionEnabled = false
    }

    private func setupCoverPivot() {
        frontCoverPivot.backgroundColor = .clear
        frontCoverPivot.isUserInteractionEnabled = false
        // Shared LEFT spine hinge (matching MOGOpenBookSegue / Apple iBooks!)
        frontCoverPivot.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        frontCoverPivot.layer.allowsEdgeAntialiasing = true
        frontCoverPivot.layer.shadowColor = UIColor.black.cgColor
        frontCoverPivot.layer.shadowOffset = CGSize(width: 8, height: 10)
        frontCoverPivot.layer.shadowRadius = 20
        frontCoverPivot.layer.shadowOpacity = 0.38

        // --- Front Cover Face (shown when angle >= -90°, closing RIGHT onto the page) ---
        frontCoverFace.backgroundColor = UIColor(red: 0.14, green: 0.14, blue: 0.17, alpha: 1)
        frontCoverFace.layer.cornerRadius = 10
        frontCoverFace.layer.cornerCurve = .continuous
        frontCoverFace.clipsToBounds = true
        frontCoverFace.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        frontCoverFace.layer.borderWidth = 0.6

        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        frontCoverFace.addSubview(coverImageView)

        // Clean typographic fallback cover (if image missing / uncached)
        let grad = CAGradientLayer()
        grad.colors = [
            UIColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 1).cgColor,
            UIColor(red: 0.11, green: 0.11, blue: 0.14, alpha: 1).cgColor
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
        fallbackTitleLabel.font = UIFont.systemFont(ofSize: 22, weight: .bold)
        fallbackTitleLabel.numberOfLines = 4
        fallbackTitleLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackTitleLabel)

        fallbackAuthorLabel.text = launch.author
        fallbackAuthorLabel.textColor = UIColor(white: 0.70, alpha: 1)
        fallbackAuthorLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        fallbackAuthorLabel.numberOfLines = 1
        fallbackAuthorLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackAuthorLabel)

        frontCoverFace.addSubview(fallbackCoverView)

        // Subtle hardcover spine groove on LEFT edge
        frontSpineShadow.colors = [
            UIColor.black.withAlphaComponent(0.32).cgColor,
            UIColor.white.withAlphaComponent(0.18).cgColor,
            UIColor.black.withAlphaComponent(0.10).cgColor,
            UIColor.clear.cgColor
        ]
        frontSpineShadow.locations = [0, 0.25, 0.55, 1]
        frontSpineShadow.startPoint = CGPoint(x: 0, y: 0.5)
        frontSpineShadow.endPoint = CGPoint(x: 1, y: 0.5)
        frontCoverFace.layer.addSublayer(frontSpineShadow)

        // Dynamic light-angle shading as cover flips upward past -90°
        frontCoverShadeOverlay.backgroundColor = .black
        frontCoverShadeOverlay.alpha = 0
        frontCoverFace.addSubview(frontCoverShadeOverlay)

        frontCoverPivot.addSubview(frontCoverFace)

        // --- Inside Flyleaf Face (warm ivory endpaper shown when angle < -90°) ---
        insideFlyleafFace.backgroundColor = UIColor(red: 244/255, green: 240/255, blue: 232/255, alpha: 1)
        insideFlyleafFace.layer.cornerRadius = 10
        insideFlyleafFace.layer.cornerCurve = .continuous
        insideFlyleafFace.clipsToBounds = true
        insideFlyleafFace.layer.borderColor = UIColor.black.withAlphaComponent(0.10).cgColor
        insideFlyleafFace.layer.borderWidth = 0.5

        insideSpineShadow.colors = [
            UIColor.black.withAlphaComponent(0.26).cgColor,
            UIColor.clear.cgColor
        ]
        insideSpineShadow.startPoint = CGPoint(x: 0, y: 0.5)
        insideSpineShadow.endPoint = CGPoint(x: 1, y: 0.5)
        insideFlyleafFace.layer.addSublayer(insideSpineShadow)

        frontCoverPivot.addSubview(insideFlyleafFace)
        insideFlyleafFace.isHidden = true
    }

    private func closedBookSize(for screen: CGSize) -> CGSize {
        // Exact classic 3:4 hardcover ratio -> NEVER crops left/right title text!
        let w = round(min(screen.width * 0.62, 260))
        let h = round(w / 0.72)
        return CGSize(width: w, height: min(h, round(screen.height * 0.56)))
    }

    private func layoutCoverGeometry(size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        frontCoverPivot.bounds = rect
        frontCoverFace.frame = rect
        coverImageView.frame = rect
        fallbackCoverView.frame = rect
        frontCoverShadeOverlay.frame = rect
        insideFlyleafFace.frame = rect

        frontSpineShadow.frame = CGRect(x: 0, y: 0, width: min(20, size.width * 0.08), height: size.height)
        insideSpineShadow.frame = CGRect(x: 0, y: 0, width: min(28, size.width * 0.14), height: size.height)
        frontCoverPivot.layer.shadowPath = UIBezierPath(roundedRect: rect, cornerRadius: frontCoverFace.layer.cornerRadius).cgPath

        if let grad = fallbackCoverView.layer.sublayers?.first(where: { $0.name == "fallbackGrad" }) {
            grad.frame = rect
        }
        if let bar = fallbackCoverView.viewWithTag(101) {
            bar.frame = CGRect(x: (size.width - 30) / 2, y: size.height * 0.28, width: 30, height: 3.5)
        }
        fallbackTitleLabel.frame = CGRect(x: 16, y: size.height * 0.34, width: max(0, size.width - 32), height: size.height * 0.30)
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
        coverImageView.image = img
        fallbackCoverView.isHidden = true
    }

    // MARK: - CoreAnimation Hardcover Close Math (MOGOpenBookSegue Geometry)

    /// p: 0.0 (open reading) -> 1.0 (completely closed flat 3:4 hardcover book hovering over bookshelf)
    private func applyBookClose(progress rawP: CGFloat, disableImplicitActions: Bool) {
        let p = min(max(rawP, 0), 1)
        let screen = view.bounds.size
        let W = max(screen.width, 1)
        let H = max(screen.height, 1)
        let closed = closedBookSize(for: screen)

        if disableImplicitActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }

        // Smooth motion curve for the whole book settling from full screen -> centered 3:4 book
        let shrinkEased = 1.0 - pow(1.0 - p, 1.8)
        let currentW = W + (closed.width - W) * shrinkEased
        let currentH = H + (closed.height - H) * shrinkEased
        let spineX = ((W - closed.width) * 0.5) * shrinkEased
        let centerY = H * (0.50 - 0.04 * shrinkEased)

        // Reveal the real bookshelf behind smoothly
        scrimView.alpha = 0.55 * (1.0 - 0.72 * p)

        // 1. Reader page (uniform scale by width so text never squishes, clean rounded crop at top/bottom)
        let pageScale = currentW / W
        let unscaledClipH = currentH / max(pageScale, 0.01)
        readerShadowWrapper.bounds = CGRect(x: 0, y: 0, width: W, height: unscaledClipH)
        readerShadowWrapper.layer.position = CGPoint(x: spineX, y: centerY)
        readerShadowWrapper.layer.transform = CATransform3DMakeScale(pageScale, pageScale, 1.0)
        readerShadowWrapper.layer.shadowOpacity = Float(0.36 * min(1.0, p * 2.2))

        // Keep live reader view vertically centered inside shrinking clip window
        readerClipView.frame = readerShadowWrapper.bounds
        readerClipView.layer.cornerRadius = (10.0 / max(pageScale, 0.01)) * min(1.0, p * 2.5)
        hostingController.view.frame = CGRect(x: 0, y: (unscaledClipH - H) * 0.5, width: W, height: H)
        pageDimOverlay.frame = readerClipView.bounds
        pageDimOverlay.alpha = 0.58 * p

        // Isometric paper-stack thickness edge peeking right & bottom
        let edgeOffset = (6.5 / max(pageScale, 0.01)) * min(1.0, p * 1.8)
        pageStackEdgeView.frame = CGRect(
            x: edgeOffset * 0.45,
            y: edgeOffset * 0.55,
            width: W + edgeOffset * 0.55,
            height: unscaledClipH + edgeOffset * 0.15
        )
        pageStackEdgeView.layer.cornerRadius = (10.0 / max(pageScale, 0.01))
        pageStackEdgeView.alpha = min(1.0, max(0, (p - 0.12) / 0.35))

        // 2. Front hardcover hinged on EXACT SAME LEFT SPINE (0, 0.5)
        // Rotates from -128° (inside flyleaf) -> -90° (vertical flip) -> 0° (completely shut on top of page!)
        if p > 0.008 {
            frontCoverPivot.isHidden = false
            frontCoverPivot.alpha = min(1.0, p / 0.08)
            layoutCoverGeometry(size: CGSize(width: currentW, height: currentH))
            frontCoverPivot.layer.position = CGPoint(x: spineX, y: centerY)

            let startAngle: CGFloat = -2.23 // ~-128° (open to left)
            let angleP = min(1.0, p / 0.94)
            let easedAngleP = 1.0 - pow(1.0 - angleP, 1.35)
            let angle = startAngle * (1.0 - easedAngleP) // -> 0.0 (flat closed!)

            let showingInside = angle < -CGFloat.pi / 2.0
            frontCoverFace.isHidden = showingInside
            insideFlyleafFace.isHidden = !showingInside

            // Realistic lighting: darkest near upright (-90°), bright & clean when flat (0°)
            let normFromFlat = min(1.0, abs(angle) / (CGFloat.pi / 2.0))
            frontCoverShadeOverlay.alpha = showingInside ? 0 : (0.34 * normFromFlat)
            frontSpineShadow.opacity = Float(0.85 * (1.0 - 0.35 * (1.0 - normFromFlat)))

            var t = CATransform3DIdentity
            t.m34 = -1.0 / 950.0
            t = CATransform3DRotate(t, angle, 0, 1, 0)
            frontCoverPivot.layer.transform = t
            frontCoverPivot.layer.shadowOpacity = Float(0.38 * (1.0 - 0.25 * normFromFlat))
        } else {
            frontCoverPivot.isHidden = true
            frontCoverPivot.alpha = 0
            frontCoverPivot.layer.transform = CATransform3DIdentity
        }

        if disableImplicitActions {
            CATransaction.commit()
        }
    }

    // MARK: - Full-Height Left-Side Gesture Handling

    private var leftTriggerWidth: CGFloat {
        max(120, view.bounds.width * 0.45)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !isDismissing else { return false }
        if presentedViewController != nil || hostingController.presentedViewController != nil {
            return false
        }
        let x = touch.location(in: view).x
        touchStartX = x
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
        guard vel.x > 0 && trans.x >= 0 else { return false }
        let ratio: CGFloat = touchStartX <= 64 ? 0.85 : 1.15
        return vel.x > abs(vel.y) * ratio
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard touchStartX <= leftTriggerWidth else { return false }
        return otherGestureRecognizer.view is UIScrollView
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let w = max(view.bounds.width, 1)
        let tx = max(0, pan.translation(in: view).x)
        let vx = pan.velocity(in: view).x
        let progress = min(max(tx / (w * 0.58), 0), 1)

        switch pan.state {
        case .began:
            isPanActive = true
            applyBookClose(progress: progress, disableImplicitActions: true)

        case .changed:
            applyBookClose(progress: progress, disableImplicitActions: true)

        case .ended, .cancelled, .failed:
            isPanActive = false
            let shouldClose = pan.state == .ended && (progress > 0.30 || (vx > 400 && tx > 20))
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
        applyBookClose(progress: 0.01, disableImplicitActions: true)

        // Two-segment keyframe splits cleanly right at the -90° inside->cover flip point (~p=0.22)
        UIView.animateKeyframes(withDuration: 0.40, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.24) {
                self.applyBookClose(progress: 0.22, disableImplicitActions: false)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.24, relativeDuration: 0.76) {
                self.applyBookClose(progress: 1.0, disableImplicitActions: false)
            }
        } completion: { _ in
            self.flyClosedBookToShelf()
        }
    }

    private func finishClosing(from startProgress: CGFloat) {
        isDismissing = true
        if startProgress >= 0.94 {
            flyClosedBookToShelf()
            return
        }

        if startProgress < 0.22 {
            UIView.animateKeyframes(withDuration: 0.32, delay: 0, options: [.calculationModeCubic]) {
                UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.26) {
                    self.applyBookClose(progress: 0.23, disableImplicitActions: false)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.26, relativeDuration: 0.74) {
                    self.applyBookClose(progress: 1.0, disableImplicitActions: false)
                }
            } completion: { _ in
                self.flyClosedBookToShelf()
            }
        } else {
            let dur = max(0.14, Double(1.0 - startProgress) * 0.26)
            UIView.animate(withDuration: dur, delay: 0, options: [.curveEaseOut]) {
                self.applyBookClose(progress: 1.0, disableImplicitActions: false)
            } completion: { _ in
                self.flyClosedBookToShelf()
            }
        }
    }

    /// Closed 3D book flies smoothly down onto its exact bookshelf thumbnail slot!
    private func flyClosedBookToShelf() {
        let targetGlobal = store.isShelfTabVisible ? store.shelfCoverFrames[launch.bookId] : nil
        let hasValidTarget = targetGlobal.map { rect in
            rect.width > 20 && rect.height > 20 && view.bounds.intersects(rect)
        } ?? false

        if let rect = targetGlobal, hasValidTarget {
            let localRect = view.convert(rect, from: nil)
            UIView.animate(
                withDuration: 0.25,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0.2,
                options: [.curveEaseInOut]
            ) {
                self.scrimView.alpha = 0
                self.readerShadowWrapper.alpha = 0
                self.pageStackEdgeView.alpha = 0

                // Anchor is LEFT-CENTER (0.0, 0.5)
                self.frontCoverPivot.layer.transform = CATransform3DIdentity
                self.frontCoverPivot.layer.position = CGPoint(x: localRect.minX, y: localRect.midY)
                self.layoutCoverGeometry(size: localRect.size)
                self.frontCoverFace.layer.cornerRadius = 8
                self.frontCoverPivot.layer.shadowOpacity = 0.08
                self.frontSpineShadow.opacity = 0
            } completion: { _ in
                self.frontCoverPivot.isHidden = true
                self.onDismiss()
            }
        } else {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn]) {
                self.scrimView.alpha = 0
                self.readerShadowWrapper.alpha = 0
                self.frontCoverPivot.alpha = 0
                self.frontCoverPivot.layer.transform = CATransform3DMakeScale(0.45, 0.45, 1.0)
            } completion: { _ in
                self.frontCoverPivot.isHidden = true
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
            self.applyBookClose(progress: 0.0, disableImplicitActions: false)
        } completion: { _ in
            if !self.isPanActive && !self.isDismissing {
                self.frontCoverPivot.isHidden = true
                self.pageStackEdgeView.alpha = 0
                self.pageDimOverlay.alpha = 0
                self.readerShadowWrapper.layer.transform = CATransform3DIdentity
                self.readerShadowWrapper.bounds = self.view.bounds
                self.readerShadowWrapper.layer.position = CGPoint(x: 0, y: self.view.bounds.height * 0.5)
                self.readerShadowWrapper.layer.shadowOpacity = 0
                self.readerClipView.frame = self.view.bounds
                self.readerClipView.layer.cornerRadius = 0
                self.hostingController.view.frame = self.view.bounds
            }
        }
    }
}
