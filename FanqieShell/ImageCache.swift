import CryptoKit
import SwiftUI
import UIKit

/// Persistent memory + disk image cache for book covers and inline chapter illustrations.
/// Eliminates AsyncImage flicker across tab switches and supports offline cover viewing + true retry.
final class ImageCacheManager {
    static let shared = ImageCacheManager()

    private let memory = NSCache<NSString, UIImage>()
    private let diskDir: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        memory.countLimit = 180
        memory.totalCostLimit = 48 * 1024 * 1024 // 48 MB memory cap

        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        diskDir = caches.appendingPathComponent("fq_img_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.urlCache = nil // managed by our own disk cache
        session = URLSession(configuration: cfg)
    }

    private func diskKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func diskURL(for url: URL) -> URL {
        diskDir.appendingPathComponent(diskKey(for: url))
    }

    func cachedImage(for url: URL) -> UIImage? {
        let key = url.absoluteString as NSString
        if let mem = memory.object(forKey: key) {
            return mem
        }
        let path = diskURL(for: url)
        if let data = try? Data(contentsOf: path), let img = UIImage(data: data) {
            memory.setObject(img, forKey: key, cost: data.count)
            return img
        }
        return nil
    }

    func loadImage(from url: URL, forceReload: Bool = false) async -> UIImage? {
        let keyStr = url.absoluteString
        if !forceReload, let cached = cachedImage(for: url) {
            return cached
        }

        lock.lock()
        if !forceReload, let existing = inFlight[keyStr] {
            lock.unlock()
            return await existing.value
        }

        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            // Attach Fanqie headers if hitting Fanqie proxy/host
            if url.path.contains("/api/proxy/image") {
                for (k, v) in BookSourceClient.shared.fanqieRequestHeaders {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
            guard let (data, resp) = try? await self.session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let img = UIImage(data: data) else {
                return nil
            }
            let nsKey = keyStr as NSString
            self.memory.setObject(img, forKey: nsKey, cost: data.count)
            try? data.write(to: self.diskURL(for: url), options: .atomic)
            return img
        }

        inFlight[keyStr] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        if inFlight[keyStr] == task {
            inFlight.removeValue(forKey: keyStr)
        }
        lock.unlock()
        return result
    }

    func cacheSizeBytes() -> Int64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for u in urls {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    func clearCache() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }
}

/// Drop-in cached image view with instant memory hit, disk persistence, and real retry support.
struct CachedImageView<Placeholder: View, Failure: View>: View {
    let url: URL?
    let contentMode: ContentMode
    let retryToken: Int
    @ViewBuilder let placeholder: () -> Placeholder
    @ViewBuilder let failure: () -> Failure

    @State private var image: UIImage?
    @State private var didFail = false
    @State private var loadedURLString: String?

    init(
        url: URL?,
        contentMode: ContentMode = .fill,
        retryToken: Int = 0,
        @ViewBuilder placeholder: @escaping () -> Placeholder,
        @ViewBuilder failure: @escaping () -> Failure
    ) {
        self.url = url
        self.contentMode = contentMode
        self.retryToken = retryToken
        self.placeholder = placeholder
        self.failure = failure
        if let url, let cached = ImageCacheManager.shared.cachedImage(for: url) {
            _image = State(initialValue: cached)
            _loadedURLString = State(initialValue: url.absoluteString)
        }
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if didFail {
                failure()
            } else {
                placeholder()
            }
        }
        .task(id: "\(url?.absoluteString ?? "")|\(retryToken)") {
            guard let url else {
                image = nil
                didFail = true
                return
            }
            let force = retryToken > 0 && didFail
            if !force, loadedURLString == url.absoluteString, image != nil {
                return
            }
            if !force, let cached = ImageCacheManager.shared.cachedImage(for: url) {
                image = cached
                didFail = false
                loadedURLString = url.absoluteString
                return
            }
            didFail = false
            if let loaded = await ImageCacheManager.shared.loadImage(from: url, forceReload: force) {
                image = loaded
                didFail = false
                loadedURLString = url.absoluteString
            } else {
                image = nil
                didFail = true
            }
        }
    }
}
