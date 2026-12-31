import SwiftUI
import UIKit

/// Hardware-accelerated 3D book-cover closing transition inspired by official Fanqie Novel.
/// Drives `CATransform3D` directly on CoreAnimation layers inside `UIPanGestureRecognizer`
/// so SwiftUI NEVER re-renders during drag -> locked 60/120fps silky smooth interaction.
struct BookCoverReaderHost: UIViewControllerRepresentable {
    let launch: ReaderLaunchContext
    @ObservedObject var store: BookshelfStore
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> BookCoverContainerViewController {
        BookCoverContainerViewController(launch: launch, store: store, onDismiss: onDismiss)
    }

    func updateUIViewController(_ uiViewController: BookCoverContainerViewController, context: Context) {
        // Keep dark mode synced cleanly with background scrim tint if user toggles inside reader
        uiViewController.updateTheme(isDark: store.isDarkMode)
    }
}

final class BookCoverContainerViewController: UIViewController, UIGestureRecognizerDelegate {
    private let launch: ReaderLaunchContext
    private let store: BookshelfStore
    private let onDismiss: () -> Void

    private let scrimView = UIView()
    private let readerContainer = UIView()
    private let bookCardView = UIView()
    private let bookCoverImageView = UIImageView()
    private let fallbackCoverView = UIView()
    private let fallbackTitleLabel = UILabel()
    private let fallbackAuthorLabel = UILabel()
    private let spineShadowLayer = CAGradientLayer()
    private let pageEdgeView = UIView()

    private var hostingController: UIHostingController<ReaderView>!
    private var isDark: Bool
    private var isDismissing = false
    private var isPanActive = false
    private var hasAppearedOnce = false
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

        // 2. Reader content container (transformed directly via GPU layer)
        readerContainer.backgroundColor = .clear
        readerContainer.layer.shadowColor = UIColor.black.cgColor
        readerContainer.layer.shadowOffset = CGSize(width: -8, height: 0)
        readerContainer.layer.shadowRadius = 18
        readerContainer.layer.shadowOpacity = 0
        readerContainer.layer.allowsEdgeAntialiasing = true
        view.addSubview(readerContainer)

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
        readerContainer.addSubview(host.view)
        host.didMove(toParent: self)
        self.hostingController = host

        // 3. 3D Hardcover Book Cover overlay (hidden until swipe/close begins -> zero idle cost)
        setupBookCardView()
        view.addSubview(bookCardView)
        bookCardView.isHidden = true

        // 4. Left-edge pan gesture (works up to 34pt from left edge, zero delay for vertical scroll)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        view.addGestureRecognizer(pan)

        // 5. Preload cover image immediately so swipe never waits for network
        preloadCoverImage()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        scrimView.frame = bounds

        if !isPanActive && !isDismissing {
            readerContainer.frame = bounds
            hostingController.view.frame = readerContainer.bounds
            layoutBookCardGeometry(for: bounds.size)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasAppearedOnce else { return }
        hasAppearedOnce = true

        // Crisp, instant slide-in open transition from the right
        let w = max(view.bounds.width, 320)
        readerContainer.layer.transform = CATransform3DMakeTranslation(w * 0.24, 0, 0)
        readerContainer.alpha = 0
        scrimView.alpha = 0
        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.94,
            initialSpringVelocity: 0.2,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            self.readerContainer.layer.transform = CATransform3DIdentity
            self.readerContainer.alpha = 1
            self.scrimView.alpha = 0.52
        }
    }

    func updateTheme(isDark: Bool) {
        self.isDark = isDark
    }

    // MARK: - 3D Book Card Setup

    private func setupBookCardView() {
        bookCardView.backgroundColor = .clear
        bookCardView.isUserInteractionEnabled = false
        bookCardView.layer.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        bookCardView.layer.allowsEdgeAntialiasing = true
        bookCardView.layer.shadowColor = UIColor.black.cgColor
        bookCardView.layer.shadowOffset = CGSize(width: -10, height: 10)
        bookCardView.layer.shadowRadius = 22
        bookCardView.layer.shadowOpacity = 0.42

        // White/cream page-stack right edge bevel (gives real hardcover thickness like Fanqie)
        pageEdgeView.backgroundColor = UIColor(white: 0.96, alpha: 1)
        pageEdgeView.layer.cornerRadius = 10
        pageEdgeView.layer.borderColor = UIColor.black.withAlphaComponent(0.08).cgColor
        pageEdgeView.layer.borderWidth = 0.5
        pageEdgeView.layer.masksToBounds = true
        bookCardView.addSubview(pageEdgeView)

        // Cover image container
        bookCoverImageView.contentMode = .scaleAspectFill
        bookCoverImageView.clipsToBounds = true
        bookCoverImageView.layer.cornerRadius = 10
        bookCoverImageView.backgroundColor = UIColor(red: 0.16, green: 0.16, blue: 0.19, alpha: 1)
        bookCardView.addSubview(bookCoverImageView)

        // Stylish typographic fallback cover (shown cleanly if remote image isn't cached yet)
        fallbackCoverView.layer.cornerRadius = 10
        fallbackCoverView.clipsToBounds = true
        let grad = CAGradientLayer()
        grad.colors = [
            UIColor(red: 0.20, green: 0.18, blue: 0.16, alpha: 1).cgColor,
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
        fallbackTitleLabel.textColor = UIColor(white: 0.94, alpha: 1)
        fallbackTitleLabel.font = UIFont.systemFont(ofSize: 28, weight: .bold)
        fallbackTitleLabel.numberOfLines = 4
        fallbackTitleLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackTitleLabel)

        fallbackAuthorLabel.text = launch.author
        fallbackAuthorLabel.textColor = UIColor(white: 0.68, alpha: 1)
        fallbackAuthorLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        fallbackAuthorLabel.numberOfLines = 1
        fallbackAuthorLabel.textAlignment = .center
        fallbackCoverView.addSubview(fallbackAuthorLabel)

        bookCardView.addSubview(fallbackCoverView)

        // Subtle left-spine crease shading on top of cover
        spineShadowLayer.colors = [
            UIColor.black.withAlphaComponent(0.28).cgColor,
            UIColor.white.withAlphaComponent(0.14).cgColor,
            UIColor.clear.cgColor
        ]
        spineShadowLayer.locations = [0, 0.35, 1]
        spineShadowLayer.startPoint = CGPoint(x: 0, y: 0.5)
        spineShadowLayer.endPoint = CGPoint(x: 1, y: 0.5)
        bookCoverImageView.layer.addSublayer(spineShadowLayer)
    }

    private func layoutBookCardGeometry(for size: CGSize) {
        let cardW = round(size.width * 0.64)
        let cardH = round(min(size.height * 0.68, cardW * 1.62))
        let bevel: CGFloat = 7

        // Note: anchorPoint is (0, 0.5), so bounds sets size and position sets left-center hinge
        bookCardView.bounds = CGRect(x: 0, y: 0, width: cardW + bevel, height: cardH)
        bookCardView.layer.position = CGPoint(x: size.width * 0.22, y: size.height * 0.5)
        bookCardView.layer.shadowPath = UIBezierPath(roundedRect: bookCardView.bounds, cornerRadius: 11).cgPath

        pageEdgeView.frame = CGRect(x: 4, y: 1, width: cardW + bevel - 4, height: cardH - 2)
        let coverRect = CGRect(x: 0, y: 0, width: cardW, height: cardH)
        bookCoverImageView.frame = coverRect
        fallbackCoverView.frame = coverRect
        spineShadowLayer.frame = CGRect(x: 0, y: 0, width: 18, height: cardH)

        if let grad = fallbackCoverView.layer.sublayers?.first(where: { $0.name == "fallbackGrad" }) {
            grad.frame = coverRect
        }
        if let bar = fallbackCoverView.viewWithTag(101) {
            bar.frame = CGRect(x: (cardW - 36) / 2, y: cardH * 0.28, width: 36, height: 4)
        }
        fallbackTitleLabel.frame = CGRect(x: 20, y: cardH * 0.34, width: cardW - 40, height: cardH * 0.32)
        fallbackAuthorLabel.frame = CGRect(x: 20, y: cardH * 0.68, width: cardW - 40, height: 24)
    }

    private func preloadCoverImage() {
        let raw = launch.coverURL
        guard let url = BookSourceClient.shared.resolveImageURL(raw) else { return }

        // Instant hit from shared URLCache if already shown on bookshelf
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

    // MARK: - CoreAnimation 3D Progress Update (Zero SwiftUI Overhead)

    private func applyTransition(progress rawP: CGFloat, disableImplicitActions: Bool) {
        let p = min(max(rawP, 0), 1)
        let size = view.bounds.size
        let w = max(size.width, 1)
        let h = max(size.height, 1)

        if disableImplicitActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }

        // Reveal real bookshelf smoothly behind the reader
        scrimView.alpha = 0.52 * (1.0 - p)

        // Reader page content slides right & peeks beside the tilted cover, matching Fanqie screenshot
        let readerX = w * 0.92 * p
        readerContainer.layer.transform = CATransform3DMakeTranslation(readerX, 0, 0)
        readerContainer.layer.shadowOpacity = Float(0.28 * (1.0 - p))
        readerContainer.alpha = p < 0.72 ? 1.0 : max(0, 1.0 - (p - 0.72) / 0.28)

        // 3D Hardcover Book Cover hinged on left spine (negative Y angle pulls right edge closer to camera!)
        if p > 0.004 {
            bookCardView.isHidden = false
            let fadeIn = min(1.0, p / 0.09)
            let fadeOut = p > 0.80 ? max(0, (1.0 - p) / 0.20) : 1.0
            bookCardView.alpha = fadeIn * fadeOut

            // Spine slides from off-left -> ~22% screen width (mid-swipe showcase) -> settles slightly left on close
            let midX = w * 0.22
            let posX: CGFloat
            if p <= 0.48 {
                let t = p / 0.48
                let eased = 1.0 - pow(1.0 - t, 2.2)
                posX = -w * 0.14 + (midX + w * 0.14) * eased
            } else {
                let t = (p - 0.48) / 0.52
                posX = midX - (w * 0.12) * t
            }
            bookCardView.layer.position = CGPoint(x: posX, y: h * 0.5)

            // Perspective 3D tilt: negative angle -> right edge pops toward camera (taller), left spine recedes (shorter)
            var t = CATransform3DIdentity
            t.m34 = -1.0 / 700.0
            let scale: CGFloat
            if p <= 0.45 {
                let u = p / 0.45
                scale = 0.92 + 0.12 * u
            } else {
                let u = (p - 0.45) / 0.55
                scale = 1.04 - 0.44 * u
            }
            let angle = -0.10 - 0.46 * min(1.0, p * 1.15)
            t = CATransform3DScale(t, scale, scale, 1.0)
            t = CATransform3DRotate(t, angle, 0, 1, 0)
            bookCardView.layer.transform = t
        } else {
            bookCardView.isHidden = true
            bookCardView.alpha = 0
            bookCardView.layer.transform = CATransform3DIdentity
        }

        if disableImplicitActions {
            CATransaction.commit()
        }
    }

    // MARK: - Gesture Handling

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !isDismissing, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        // Do not intercept while a sheet (catalog / settings / comments) or zoom image is presented
        if presentedViewController != nil || hostingController.presentedViewController != nil {
            return false
        }
        let loc = pan.location(in: view)
        guard loc.x <= 36 else { return false }
        let vel = pan.velocity(in: view)
        // Must clearly intend a rightward horizontal swipe -> zero delay for vertical scrolling
        return vel.x > 0 && vel.x > abs(vel.y) * 1.1
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Once edge pan starts, freeze ScrollView immediately so gesture never fights scrolling
        return false
    }

    @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let w = max(view.bounds.width, 1)
        let tx = max(0, pan.translation(in: view).x)
        let vx = pan.velocity(in: view).x
        let progress = min(max(tx / (w * 0.78), 0), 1)

        switch pan.state {
        case .began:
            isPanActive = true
            layoutBookCardGeometry(for: view.bounds.size)
            applyTransition(progress: progress, disableImplicitActions: true)

        case .changed:
            applyTransition(progress: progress, disableImplicitActions: true)

        case .ended, .cancelled, .failed:
            isPanActive = false
            let shouldClose = pan.state == .ended && (progress > 0.28 || (vx > 420 && tx > 24))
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

        UIView.animateKeyframes(withDuration: 0.38, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0.0, relativeDuration: 0.45) {
                self.applyTransition(progress: 0.44, disableImplicitActions: false)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) {
                self.applyTransition(progress: 1.0, disableImplicitActions: false)
            }
        } completion: { _ in
            self.bookCardView.isHidden = true
            self.onDismiss()
        }
    }

    private func finishClosing(from startProgress: CGFloat) {
        isDismissing = true
        let remaining = max(0.20, Double(1.0 - startProgress) * 0.34)
        UIView.animate(
            withDuration: remaining,
            delay: 0,
            options: [.curveEaseIn]
        ) {
            self.applyTransition(progress: 1.0, disableImplicitActions: false)
        } completion: { _ in
            self.bookCardView.isHidden = true
            self.onDismiss()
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
                self.readerContainer.layer.transform = CATransform3DIdentity
                self.readerContainer.layer.shadowOpacity = 0
                self.readerContainer.alpha = 1
            }
        }
    }
}
