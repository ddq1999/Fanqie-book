import SwiftUI
import UIKit

/// Ultra-smooth 120fps ProMotion Apple iBooks / MOGOpenBookSegue 3D hardcover book-closing transition.
/// Performance rules that guarantee locked 60/120fps:
/// 1. Captures ONE static GPU snapshot of the reader on `.began` -> ZERO SwiftUI diff/relayout during drag!
/// 2. Pre-lays out `frontCoverPivot` at fixed `closedSize` ONCE with a fixed `shadowPath` -> ZERO
///    `.frame`/`.bounds`/`UIBezierPath`/gradient reallocations during drag!
/// 3. Mutates ONLY `CATransform3D`, `layer.position`, and `alpha` on GPU Render Server layers.
/// 4. Cancels all in-flight animations on `.began` so rapid re-swipes NEVER freeze or stall.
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

    // Reader stage (uses live hostingController when idle; flat GPU snapshot while dragging)
    private let readerShadowWrapper = UIView()
    private let pageStackEdgeView = UIView()
    private var readerSnapshotView: UIView?
    private let pageDimOverlay = UIView()

    // Front hardcover hinged on LEFT spine (0, 0.5), FIXED bounds = closedSize
    private let frontCoverPivot = UIView()
    private let frontCoverFace = UIView()
    private let coverImageView = UIImageView()
    private let fallbackCoverView = UIView()
    private let fallbackTitleLabel = UILabel()
    private let fallbackAuthorLabel = UILabel()
    private let frontSpineShadow = CAGradientLayer()
    private let frontCoverShadeOverlay = UIView()

    // Warm cream inside flyleaf (visible while angle < -90°)
    private let insideFlyleafFace = UIView()
    private let insideSpineShadow = CAGradientLayer()

    private var hostingController: UIHostingController<ReaderView>!
    private var isDark: Bool
    private var isDismissing = false
    private var isPanActive = false
    private var hasAppearedOnce = false
    private var touchStartX: CGFloat = .greatestFiniteMagnitude
    private var lastLayoutSize: CGSize = .zero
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

        // 1. Dim scrim over real bookshelf underneath
        scrimView.backgroundColor = .black
        scrimView.alpha = 0
        scrimView.isUserInteractionEnabled = false
        view.addSubview(scrimView)

        // 2. Live reader view (sits untouched when idle for 120fps scrolling)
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
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.hostingController = host

        // 3. Dedicated GPU animation stage (hidden when idle -> ZERO overhead during reading!)
        readerShadowWrapper.backgroundColor = .clear
        readerShadowWrapper.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        readerShadowWrapper.layer.shadowColor = UIColor.black.cgColor
        readerShadowWrapper.layer.shadowOffset = CGSize(width: 0, height: 14)
        readerShadowWrapper.layer.shadowRadius = 22
        readerShadowWrapper.layer.shadowOpacity = 0.34
        readerShadowWrapper.layer.allowsEdgeAntialiasing = true
        readerShadowWrapper.isUserInteractionEnabled = false
        readerShadowWrapper.isHidden = true
        view.addSubview(readerShadowWrapper)

        setupPageStackEdge()
        readerShadowWrapper.addSubview(pageStackEdgeView)

        pageDimOverlay.backgroundColor = .black
        pageDimOverlay.alpha = 0
        pageDimOverlay.layer.cornerRadius = 10
        pageDimOverlay.layer.cornerCurve = .continuous
        pageDimOverlay.isUserInteractionEnabled = false
        readerShadowWrapper.addSubview(pageDimOverlay)

        // 4. Hardcover front cover (fixed 3:4 bounds, pre-computed shadowPath)
        setupCoverPivot()
        view.addSubview(frontCoverPivot)
        frontCoverPivot.isHidden = true

        // 5. Full-height left-region pan gesture (left 45% width, top to bottom)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        view.addGestureRecognizer(pan)

        preloadCoverImage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        scrimView.frame = bounds

        if !isPanActive && !isDismissing {
            hostingController.view.frame = bounds
            if lastLayoutSize != bounds.size {
                lastLayoutSize = bounds.size
                layoutStaticBookGeometry(for: bounds.size)
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasAppearedOnce else { return }
        hasAppearedOnce = true

        let w = max(view.bounds.width, 320)
        hostingController.view.layer.transform = CATransform3DMakeTranslation(w * 0.14, 0, 0)
        hostingController.view.alpha = 0
        scrimView.alpha = 0
        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            usingSpringWithDamping: 0.94,
            initialSpringVelocity: 0.2,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.hostingController.view.layer.transform = CATransform3DIdentity
            self.hostingController.view.alpha = 1
            self.scrimView.alpha = 0.55
        }
    }

    func updateTheme(isDark: Bool) {
        self.isDark = isDark
    }

    // MARK: - Fixed One-Time Geometry Setup (Zero Allocation During Drag!)

    private func closedBookSize(for screen: CGSize) -> CGSize {
        let w = round(min(screen.width * 0.62, 260))
        let h = round(w / 0.72) // True ~3:4 hardcover ratio -> never crops cover art/titles
        return CGSize(width: w, height: min(h, round(screen.height * 0.56)))
    }

    private func setupPageStackEdge() {
        pageStackEdgeView.backgroundColor = UIColor(red: 243/255, green: 239/255, blue: 231/255, alpha: 1)
        pageStackEdgeView.layer.cornerRadius = 10
        pageStackEdgeView.layer.cornerCurve = .continuous
        pageStackEdgeView.layer.borderColor = UIColor.black.withAlphaComponent(0.14).cgColor
        pageStackEdgeView.layer.borderWidth = 0.75
        pageStackEdgeView.isUserInteractionEnabled = false
    }

    private func setupCoverPivot() {
        frontCoverPivot.backgroundColor = .clear
        frontCoverPivot.isUserInteractionEnabled = false
        frontCoverPivot.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        frontCoverPivot.layer.allowsEdgeAntialiasing = true
        frontCoverPivot.layer.shadowColor = UIColor.black.cgColor
        frontCoverPivot.layer.shadowOffset = CGSize(width: 8, height: 12)
        frontCoverPivot.layer.shadowRadius = 20
        frontCoverPivot.layer.shadowOpacity = 0.38

        // Front cover face (full 3:4 artwork)
        frontCoverFace.backgroundColor = UIColor(red: 0.14, green: 0.14, blue: 0.17, alpha: 1)
        frontCoverFace.layer.cornerRadius = 10
        frontCoverFace.layer.cornerCurve = .continuous
        frontCoverFace.clipsToBounds = true
        frontCoverFace.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        frontCoverFace.layer.borderWidth = 0.6

        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        frontCoverFace.addSubview(coverImageView)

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

        frontCoverShadeOverlay.backgroundColor = .black
        frontCoverShadeOverlay.alpha = 0
        frontCoverFace.addSubview(frontCoverShadeOverlay)

        frontCoverPivot.addSubview(frontCoverFace)

        // Warm cream inside flyleaf (visible while angle < -90°)
        insideFlyleafFace.backgroundColor = UIColor(red: 244/255, green: 240/255, blue: 232/255, alpha: 1)
        insideFlyleafFace.layer.cornerRadius = 10
        insideFlyleafFace.layer.cornerCurve = .continuous
        insideFlyleafFace.clipsToBounds = true
        insideFlyleafFace.layer.borderColor = UIColor.black.withAlphaComponent(0.10).cgColor
        insideFlyleafFace.layer.borderWidth = 0.5

        insideSpineShadow.colors = [
            UIColor.black.withAlphaComponent(0.24).cgColor,
            UIColor.clear.cgColor
        ]
        insideSpineShadow.startPoint = CGPoint(x: 0, y: 0.5)
        insideSpineShadow.endPoint = CGPoint(x: 1, y: 0.5)
        insideFlyleafFace.layer.addSublayer(insideSpineShadow)

        frontCoverPivot.addSubview(insideFlyleafFace)
        insideFlyleafFace.isHidden = true
    }

    private func layoutStaticBookGeometry(for screen: CGSize) {
        let closed = closedBookSize(for: screen)
        let closedRect = CGRect(origin: .zero, size: closed)

        // Fixed bounds for the reader stage matching the closed 3:4 book footprint
        readerShadowWrapper.bounds = closedRect
        readerShadowWrapper.layer.shadowPath = UIBezierPath(roundedRect: closedRect, cornerRadius: 10).cgPath
        pageStackEdgeView.frame = CGRect(x: 3, y: 3, width: closed.width + 4, height: closed.height + 1)
        pageDimOverlay.frame = closedRect

        // Fixed bounds for the 3D hardcover pivot (NEVER resized during drag!)
        frontCoverPivot.bounds = closedRect
        frontCoverPivot.layer.shadowPath = UIBezierPath(roundedRect: closedRect, cornerRadius: 10).cgPath
        layoutCoverSubviews(size: closed)
    }

    private func layoutCoverSubviews(size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        frontCoverFace.frame = rect
        coverImageView.frame = rect
        fallbackCoverView.frame = rect
        frontCoverShadeOverlay.frame = rect
        insideFlyleafFace.frame = rect
        frontSpineShadow.frame = CGRect(x: 0, y: 0, width: min(18, size.width * 0.08), height: size.height)
        insideSpineShadow.frame = CGRect(x: 0, y: 0, width: min(26, size.width * 0.14), height: size.height)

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

    // MARK: - Snapshot Management (Zero SwiftUI Relayout During 120fps Drag!)

    private func prepareSnapshotStageIfNeeded() {
        let size = view.bounds.size
        if lastLayoutSize != size {
            lastLayoutSize = size
            layoutStaticBookGeometry(for: size)
        }

        // Reuse existing snapshot if user grabbed again mid-animation!
        if readerSnapshotView == nil {
            hostingController.view.isHidden = false
            let closed = closedBookSize(for: size)
            if let snap = hostingController.view.snapshotView(afterScreenUpdates: false) {
                snap.frame = CGRect(origin: .zero, size: closed)
                snap.contentMode = .scaleAspectFill
                snap.clipsToBounds = true
                snap.layer.cornerRadius = 10
                snap.layer.cornerCurve = .continuous
                snap.isUserInteractionEnabled = false
                readerShadowWrapper.insertSubview(snap, belowSubview: pageDimOverlay)
                readerSnapshotView = snap
            }
        }

        hostingController.view.isHidden = true
        readerShadowWrapper.isHidden = false
    }

    private func teardownSnapshotStage() {
        hostingController.view.isHidden = false
        hostingController.view.alpha = 1
        hostingController.view.layer.transform = CATransform3DIdentity
        readerShadowWrapper.isHidden = true
        frontCoverPivot.isHidden = true
        readerSnapshotView?.removeFromSuperview()
        readerSnapshotView = nil
    }

    private func cancelInFlightAnimations() {
        scrimView.layer.removeAllAnimations()
        readerShadowWrapper.layer.removeAllAnimations()
        pageStackEdgeView.layer.removeAllAnimations()
        pageDimOverlay.layer.removeAllAnimations()
        frontCoverPivot.layer.removeAllAnimations()
        frontCoverShadeOverlay.layer.removeAllAnimations()
        hostingController.view.layer.removeAllAnimations()
    }

    // MARK: - Pure GPU 120fps Transform Update (ZERO Frame/Bounds/Path Changes!)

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

        // Smooth ease-out curve from full-screen open book -> centered 3:4 closed hardcover
        let shrinkEased = 1.0 - pow(1.0 - p, 1.75)
        let scaleXStart = W / max(closed.width, 1)
        let scaleYStart = H / max(closed.height, 1)
        // Uniform cover/page scale quickly settles cleanly toward true 3:4 ratio (zero ugly distortion)
        let curScaleX = scaleXStart + (1.0 - scaleXStart) * shrinkEased
        let curScaleY = scaleYStart + (1.0 - scaleYStart) * shrinkEased

        let spineX = ((W - closed.width) * 0.5) * shrinkEased
        let centerY = H * (0.50 - 0.04 * shrinkEased)

        // 1. Background dim scrim fades to reveal real bookshelf underneath
        scrimView.alpha = 0.55 * (1.0 - 0.72 * p)

        // 2. Reader page GPU transform (pure scale + position!)
        readerShadowWrapper.layer.position = CGPoint(x: spineX, y: centerY)
        readerShadowWrapper.layer.transform = CATransform3DMakeScale(curScaleX, curScaleY, 1.0)
        readerShadowWrapper.alpha = 1.0
        pageDimOverlay.alpha = 0.58 * p
        pageStackEdgeView.alpha = min(1.0, max(0, (p - 0.14) / 0.30))

        // 3. Hardcover front cover (pure CATransform3D rotation + scale on FIXED 3:4 bounds!)
        if p > 0.006 {
            frontCoverPivot.isHidden = false
            frontCoverPivot.alpha = min(1.0, p / 0.06)

            let startAngle: CGFloat = -2.23 // ~-128°
            let angleP = min(1.0, p / 0.94)
            let easedAngleP = 1.0 - pow(1.0 - angleP, 1.35)
            let angle = startAngle * (1.0 - easedAngleP) // -> 0° flat closed!

            let showingInside = angle < -CGFloat.pi / 2.0
            frontCoverFace.isHidden = showingInside
            insideFlyleafFace.isHidden = !showingInside

            // Keep front cover art un-stretched once it flips into view (gentle 1.26 -> 1.0 uniform settle)
            let normFromFlat = min(1.0, abs(angle) / (CGFloat.pi / 2.0))
            frontCoverShadeOverlay.alpha = showingInside ? 0 : (0.32 * normFromFlat)

            var t = CATransform3DIdentity
            t.m34 = -1.0 / 950.0
            if showingInside {
                // Inside cream flyleaf matches the reader spine height cleanly
                t = CATransform3DScale(t, curScaleX, curScaleY, 1.0)
            } else {
                // Full 3:4 front cover settles smoothly with ZERO horizontal/vertical cropping or squish
                let uniformScale = 1.0 + (min(scaleXStart, scaleYStart) - 1.0) * (1.0 - shrinkEased)
                t = CATransform3DScale(t, uniformScale, uniformScale, 1.0)
            }
            t = CATransform3DRotate(t, angle, 0, 1, 0)

            frontCoverPivot.layer.position = CGPoint(x: spineX, y: centerY)
            frontCoverPivot.layer.transform = t
        } else {
            frontCoverPivot.isHidden = true
            frontCoverPivot.alpha = 0
            frontCoverPivot.layer.transform = CATransform3DIdentity
        }

        if disableImplicitActions {
            CATransaction.commit()
        }
    }

    // MARK: - Responsive, Non-Stalling Left-Side Gesture Handling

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

        let trans = pan.translation(in: view)
        let vel = pan.velocity(in: view)
        // Forgiving rightward check: never stalls on a momentary zero-velocity initial sample
        let movingRight = trans.x > 2 || vel.x > 30
        guard movingRight else { return false }
        let dx = max(abs(trans.x), abs(vel.x) * 0.016)
        let dy = max(abs(trans.y), abs(vel.y) * 0.016)
        let ratio: CGFloat = touchStartX <= 64 ? 0.72 : 1.05
        return dx > dy * ratio
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard touchStartX <= leftTriggerWidth, !isDismissing else { return false }
        return otherGestureRecognizer.view is UIScrollView
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let w = max(view.bounds.width, 1)
        let tx = max(0, pan.translation(in: view).x)
        let vx = pan.velocity(in: view).x
        let progress = min(max(tx / (w * 0.56), 0), 1)

        switch pan.state {
        case .began:
            cancelInFlightAnimations()
            isPanActive = true
            prepareSnapshotStageIfNeeded()
            applyBookClose(progress: progress, disableImplicitActions: true)

        case .changed:
            applyBookClose(progress: progress, disableImplicitActions: true)

        case .ended, .cancelled, .failed:
            isPanActive = false
            touchStartX = .greatestFiniteMagnitude
            let shouldClose = pan.state == .ended && (progress > 0.28 || (vx > 380 && tx > 18))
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
        cancelInFlightAnimations()
        isDismissing = true
        prepareSnapshotStageIfNeeded()
        applyBookClose(progress: 0.01, disableImplicitActions: true)

        UIView.animateKeyframes(withDuration: 0.38, delay: 0, options: [.calculationModeCubic]) {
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
            UIView.animateKeyframes(withDuration: 0.30, delay: 0, options: [.calculationModeCubic]) {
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
            let dur = max(0.14, Double(1.0 - startProgress) * 0.24)
            UIView.animate(withDuration: dur, delay: 0, options: [.curveEaseOut]) {
                self.applyBookClose(progress: 1.0, disableImplicitActions: false)
            } completion: { _ in
                self.flyClosedBookToShelf()
            }
        }
    }

    private func flyClosedBookToShelf() {
        let targetGlobal = store.isShelfTabVisible ? store.shelfCoverFrames[launch.bookId] : nil
        let hasValidTarget = targetGlobal.map { rect in
            rect.width > 20 && rect.height > 20 && view.bounds.intersects(rect)
        } ?? false

        if let rect = targetGlobal, hasValidTarget {
            let localRect = view.convert(rect, from: nil)
            let closed = closedBookSize(for: view.bounds.size)
            let sx = localRect.width / max(closed.width, 1)
            let sy = localRect.height / max(closed.height, 1)
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.92,
                initialSpringVelocity: 0.2,
                options: [.curveEaseInOut]
            ) {
                self.scrimView.alpha = 0
                self.readerShadowWrapper.alpha = 0
                self.pageStackEdgeView.alpha = 0

                // Pure GPU transform to land onto exact shelf slot (zero relayout!)
                self.frontCoverPivot.layer.position = CGPoint(x: localRect.minX, y: localRect.midY)
                self.frontCoverPivot.layer.transform = CATransform3DMakeScale(sx, sy, 1.0)
                self.frontCoverPivot.layer.shadowOpacity = 0.08
                self.frontSpineShadow.opacity = 0
            } completion: { _ in
                self.frontCoverPivot.isHidden = true
                self.onDismiss()
            }
        } else {
            UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseIn]) {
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
            withDuration: 0.26,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.25,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.applyBookClose(progress: 0.0, disableImplicitActions: false)
        } completion: { finished in
            if finished && !self.isPanActive && !self.isDismissing {
                self.teardownSnapshotStage()
            }
        }
    }
}
