import SwiftUI
import UIKit

/// Hardware-accelerated 120fps reader host supporting two user-selectable close animations:
/// 1. `.book3D`: Apple iBooks / MOGOpenBookSegue 3D hardcover book close (zero snapshot squishing,
///    continuous uniform scale across the -90° inside->cover flip, flies onto exact shelf slot).
/// 2. `.simpleSlide`: Minimalist 120fps iOS interactive right-slide dismiss.
struct BookCoverReaderHost: UIViewControllerRepresentable {
    let launch: ReaderLaunchContext
    @ObservedObject var store: BookshelfStore
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> BookCoverContainerViewController {
        BookCoverContainerViewController(launch: launch, store: store, onDismiss: onDismiss)
    }

    func updateUIViewController(_ uiViewController: BookCoverContainerViewController, context: Context) {
        uiViewController.updatePreferences(isDark: store.isDarkMode, closeStyle: store.readerCloseStyle)
    }
}

final class BookCoverContainerViewController: UIViewController, UIGestureRecognizerDelegate {
    private let launch: ReaderLaunchContext
    private let store: BookshelfStore
    private let onDismiss: () -> Void

    private let scrimView = UIView()

    // 3D book page stage (uniform scale + clipped true-aspect snapshot -> ZERO vertical squishing!)
    private let readerShadowWrapper = UIView()
    private let pageStackEdgeView = UIView()
    private let readerClipView = UIView()
    private var readerSnapshotView: UIView?
    private let pageDimOverlay = UIView()

    // Simple-slide full-screen snapshot stage
    private let slideWrapper = UIView()
    private var slideSnapshotView: UIView?

    // Front hardcover hinged on LEFT spine (0, 0.5), FIXED 3:4 bounds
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
    private var closeStyle: ReaderCloseStyle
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
        self.closeStyle = store.readerCloseStyle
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

        // 2. Live reader view (untouched when idle -> locked 120fps reading scroll)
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

        // 3. Dedicated 3D book animation stage (hidden when idle)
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

        readerClipView.backgroundColor = .clear
        readerClipView.clipsToBounds = true
        readerClipView.layer.cornerRadius = 10
        readerClipView.layer.cornerCurve = .continuous
        readerShadowWrapper.addSubview(readerClipView)

        pageDimOverlay.backgroundColor = .black
        pageDimOverlay.alpha = 0
        pageDimOverlay.isUserInteractionEnabled = false
        readerClipView.addSubview(pageDimOverlay)

        // 4. Hardcover front cover (fixed 3:4 bounds, pre-computed shadowPath)
        setupCoverPivot()
        view.addSubview(frontCoverPivot)
        frontCoverPivot.isHidden = true

        // 5. Simple-slide stage (hidden when idle)
        slideWrapper.backgroundColor = .clear
        slideWrapper.layer.shadowColor = UIColor.black.cgColor
        slideWrapper.layer.shadowOffset = CGSize(width: -8, height: 0)
        slideWrapper.layer.shadowRadius = 18
        slideWrapper.layer.shadowOpacity = 0.28
        slideWrapper.isUserInteractionEnabled = false
        slideWrapper.isHidden = true
        view.addSubview(slideWrapper)

        // 6. Full-height left-region pan gesture (left 45% width, top to bottom)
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
            slideWrapper.frame = bounds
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

    func updatePreferences(isDark: Bool, closeStyle: ReaderCloseStyle) {
        self.isDark = isDark
        self.closeStyle = closeStyle
    }

    // MARK: - Fixed One-Time Geometry Setup

    private func closedBookSize(for screen: CGSize) -> CGSize {
        let w = round(min(screen.width * 0.62, 260))
        let h = round(w / 0.72) // True ~3:4 hardcover ratio -> never crops cover art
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

        readerShadowWrapper.bounds = closedRect
        readerShadowWrapper.layer.shadowPath = UIBezierPath(roundedRect: closedRect, cornerRadius: 10).cgPath
        pageStackEdgeView.frame = CGRect(x: 3, y: 3, width: closed.width + 4, height: closed.height + 1)
        readerClipView.frame = closedRect
        pageDimOverlay.frame = closedRect

        frontCoverPivot.bounds = closedRect
        frontCoverPivot.layer.shadowPath = UIBezierPath(roundedRect: closedRect, cornerRadius: 10).cgPath
        layoutCoverSubviews(size: closed)

        slideWrapper.layer.shadowPath = UIBezierPath(rect: CGRect(origin: .zero, size: screen)).cgPath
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
        // Resolve with launch.sourceKind so Fanqie covers ALWAYS resolve even when Qimao is active!
        guard let url = BookSourceClient.shared.resolveImageURL(launch.coverURL, sourceKind: launch.sourceKind) else { return }
        if let cached = ImageCacheManager.shared.cachedImage(for: url) {
            applyCoverImage(cached)
            return
        }
        coverTask = Task { [weak self] in
            if let img = await ImageCacheManager.shared.loadImage(from: url) {
                await MainActor.run {
                    self?.applyCoverImage(img)
                }
            }
        }
    }

    private func applyCoverImage(_ img: UIImage) {
        coverImageView.image = img
        fallbackCoverView.isHidden = true
    }

    // MARK: - Snapshot Stage Management (Zero Squishing, Zero SwiftUI Relayout)

    private func prepareStageIfNeeded() {
        let size = view.bounds.size
        if lastLayoutSize != size {
            lastLayoutSize = size
            layoutStaticBookGeometry(for: size)
        }

        if closeStyle == .simpleSlide {
            if slideSnapshotView == nil {
                hostingController.view.isHidden = false
                if let snap = hostingController.view.snapshotView(afterScreenUpdates: false) {
                    snap.frame = CGRect(origin: .zero, size: size)
                    snap.isUserInteractionEnabled = false
                    slideWrapper.addSubview(snap)
                    slideSnapshotView = snap
                }
            }
            hostingController.view.isHidden = true
            readerShadowWrapper.isHidden = true
            frontCoverPivot.isHidden = true
            slideWrapper.isHidden = false
            return
        }

        // .book3D stage: preserve EXACT screen aspect ratio inside clipped 3:4 readerClipView -> ZERO vertical squish!
        if readerSnapshotView == nil {
            hostingController.view.isHidden = false
            let closed = closedBookSize(for: size)
            let snapH = closed.width * (max(size.height, 1) / max(size.width, 1))
            if let snap = hostingController.view.snapshotView(afterScreenUpdates: false) {
                snap.frame = CGRect(x: 0, y: (closed.height - snapH) * 0.5, width: closed.width, height: snapH)
                snap.isUserInteractionEnabled = false
                readerClipView.insertSubview(snap, belowSubview: pageDimOverlay)
                readerSnapshotView = snap
            }
        }

        // Keep live hostingController softly crossfading out over the first 6% of swipe so full height transitions invisibly
        slideWrapper.isHidden = true
        readerShadowWrapper.isHidden = false
    }

    private func teardownStage() {
        hostingController.view.isHidden = false
        hostingController.view.alpha = 1
        hostingController.view.layer.transform = CATransform3DIdentity
        readerShadowWrapper.isHidden = true
        frontCoverPivot.isHidden = true
        slideWrapper.isHidden = true
        slideWrapper.layer.transform = CATransform3DIdentity
        readerSnapshotView?.removeFromSuperview()
        readerSnapshotView = nil
        slideSnapshotView?.removeFromSuperview()
        slideSnapshotView = nil
    }

    private func cancelInFlightAnimations() {
        scrimView.layer.removeAllAnimations()
        readerShadowWrapper.layer.removeAllAnimations()
        pageStackEdgeView.layer.removeAllAnimations()
        pageDimOverlay.layer.removeAllAnimations()
        frontCoverPivot.layer.removeAllAnimations()
        frontCoverShadeOverlay.layer.removeAllAnimations()
        slideWrapper.layer.removeAllAnimations()
        hostingController.view.layer.removeAllAnimations()
    }

    // MARK: - Pure GPU 120fps Transform Updates

    private func applyTransition(progress rawP: CGFloat, disableImplicitActions: Bool) {
        if closeStyle == .simpleSlide {
            applySimpleSlide(progress: rawP, disableImplicitActions: disableImplicitActions)
        } else {
            applyBookClose(progress: rawP, disableImplicitActions: disableImplicitActions)
        }
    }

    private func applySimpleSlide(progress rawP: CGFloat, disableImplicitActions: Bool) {
        let p = min(max(rawP, 0), 1)
        let W = max(view.bounds.width, 1)
        if disableImplicitActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        scrimView.alpha = 0.45 * (1.0 - p)
        slideWrapper.layer.transform = CATransform3DMakeTranslation(W * p, 0, 0)
        slideWrapper.layer.shadowOpacity = Float(0.28 * (1.0 - p))
        if disableImplicitActions {
            CATransaction.commit()
        }
    }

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

        // UNIFORM scale shared across reader page, inside flyleaf, AND front cover!
        // -> 0% text squishing + 0% height jump across the -90° flip!
        let shrinkEased = 1.0 - pow(1.0 - p, 1.75)
        let startUniformScale = W / max(closed.width, 1)
        let bookScale = startUniformScale + (1.0 - startUniformScale) * shrinkEased

        let spineX = ((W - closed.width) * 0.5) * shrinkEased
        let centerY = H * (0.50 - 0.04 * shrinkEased)

        // Seamless full-height crossfade for the very first 6% of drag
        if p < 0.08 {
            hostingController.view.isHidden = false
            hostingController.view.alpha = max(0, 1.0 - p / 0.06)
        } else {
            hostingController.view.isHidden = true
            hostingController.view.alpha = 0
        }

        // 1. Background dim scrim fades to reveal real bookshelf underneath
        scrimView.alpha = 0.55 * (1.0 - 0.72 * p)

        // 2. Reader page GPU transform (100% uniform scale -> crisp un-squished text!)
        readerShadowWrapper.layer.position = CGPoint(x: spineX, y: centerY)
        readerShadowWrapper.layer.transform = CATransform3DMakeScale(bookScale, bookScale, 1.0)
        readerShadowWrapper.alpha = 1.0
        pageDimOverlay.alpha = 0.56 * p
        pageStackEdgeView.alpha = min(1.0, max(0, (p - 0.14) / 0.30))

        // 3. Hardcover front cover (identical uniform `bookScale` on both faces -> zero pop at -90°!)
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

            let normFromFlat = min(1.0, abs(angle) / (CGFloat.pi / 2.0))
            frontCoverShadeOverlay.alpha = showingInside ? 0 : (0.32 * normFromFlat)

            var t = CATransform3DIdentity
            t.m34 = -1.0 / 950.0
            t = CATransform3DScale(t, bookScale, bookScale, 1.0)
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

    // MARK: - Responsive Full-Height Left-Side Gesture Handling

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
        // Only hold back vertical ScrollView near the actual left screen edge so left-thumb vertical scrolling has ZERO hesitation!
        guard touchStartX <= 44, !isDismissing else { return false }
        return otherGestureRecognizer.view is UIScrollView
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let w = max(view.bounds.width, 1)
        let tx = max(0, pan.translation(in: view).x)
        let vx = pan.velocity(in: view).x
        let divisor: CGFloat = closeStyle == .simpleSlide ? 0.85 : 0.56
        let progress = min(max(tx / (w * divisor), 0), 1)

        switch pan.state {
        case .began:
            cancelInFlightAnimations()
            isPanActive = true
            prepareStageIfNeeded()
            applyTransition(progress: progress, disableImplicitActions: true)

        case .changed:
            applyTransition(progress: progress, disableImplicitActions: true)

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
        prepareStageIfNeeded()

        if closeStyle == .simpleSlide {
            applySimpleSlide(progress: 0.0, disableImplicitActions: true)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut]) {
                self.applySimpleSlide(progress: 1.0, disableImplicitActions: false)
            } completion: { _ in
                self.slideWrapper.isHidden = true
                self.onDismiss()
            }
            return
        }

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

        if closeStyle == .simpleSlide {
            let dur = max(0.14, Double(1.0 - startProgress) * 0.24)
            UIView.animate(withDuration: dur, delay: 0, options: [.curveEaseOut]) {
                self.applySimpleSlide(progress: 1.0, disableImplicitActions: false)
            } completion: { _ in
                self.slideWrapper.isHidden = true
                self.onDismiss()
            }
            return
        }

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
        let compositeKey = BookItem.makeCompositeKey(bookId: launch.bookId, sourceKind: launch.sourceKind)
        let targetGlobal = store.isShelfTabVisible
            ? (store.shelfCoverFrames[compositeKey] ?? store.shelfCoverFrames[launch.bookId])
            : nil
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
            self.applyTransition(progress: 0.0, disableImplicitActions: false)
        } completion: { finished in
            if finished && !self.isPanActive && !self.isDismissing {
                self.teardownStage()
            }
        }
    }
}
