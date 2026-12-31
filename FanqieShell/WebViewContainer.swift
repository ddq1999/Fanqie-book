import SwiftUI
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct WebViewContainer: UIViewRepresentable {
    let initialURL: URL
    @ObservedObject var store: BookshelfStore

    private static let injectedScript = #"""
    (function() {
      if (window.__fqShellInstalled) return;
      window.__fqShellInstalled = true;

      var post = function(name, payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name]) {
            window.webkit.messageHandlers[name].postMessage(payload);
          }
        } catch (e) {}
      };

      function parseRGB(str) {
        if (!str) return null;
        var m = str.match(/rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)(?:\s*,\s*([\d.]+))?\s*\)/i);
        if (!m) return null;
        var a = m[4] === undefined ? 1 : parseFloat(m[4]);
        if (isNaN(a) || a < 0.85) return null;
        return { r: parseFloat(m[1]), g: parseFloat(m[2]), b: parseFloat(m[3]) };
      }

      var lastBgKey = "";
      function syncTheme() {
        try {
          var bg = null;
          var nodes = [];
          var topEl = document.elementFromPoint(Math.max(1, window.innerWidth / 2), 2);
          while (topEl && topEl !== document) {
            nodes.push(topEl);
            topEl = topEl.parentElement;
          }
          if (document.body) nodes.push(document.body);
          if (document.documentElement) nodes.push(document.documentElement);

          for (var i = 0; i < nodes.length; i++) {
            var cs = window.getComputedStyle(nodes[i]);
            var rgb = parseRGB(cs && cs.backgroundColor);
            if (rgb) { bg = rgb; break; }
          }
          if (!bg) {
            var isDarkCls = document.documentElement.classList.contains("dark");
            bg = isDarkCls ? { r: 13, g: 13, b: 15 } : { r: 250, g: 248, b: 245 };
          }
          var lum = (0.299 * bg.r + 0.587 * bg.g + 0.114 * bg.b) / 255.0;
          var dark = lum < 0.5;
          var key = Math.round(bg.r) + "," + Math.round(bg.g) + "," + Math.round(bg.b) + "," + (dark ? 1 : 0);
          if (key === lastBgKey) return;
          lastBgKey = key;
          post("themeChanged", { r: bg.r / 255.0, g: bg.g / 255.0, b: bg.b / 255.0, dark: dark });
        } catch (e) {}
      }

      var lastHistory = "";
      function syncHistory(force) {
        try {
          var raw = localStorage.getItem("fanqie_reading_history_v1") || "[]";
          if (!force && raw === lastHistory) return;
          lastHistory = raw;
          post("historySync", {
            history: raw,
            readerSettings: localStorage.getItem("fanqie_reader_settings_v1") || "",
            siteTheme: localStorage.getItem("fanqie_site_theme_v1") || ""
          });
        } catch (e) {}
      }

      var lastPath = "";
      function syncRoute(force) {
        try {
          var p = window.location.pathname + window.location.search;
          if (!force && p === lastPath) return;
          lastPath = p;
          post("routeChanged", p);
          setTimeout(syncTheme, 60);
          setTimeout(syncTheme, 280);
          setTimeout(function() { syncHistory(false); }, 400);
        } catch (e) {}
      }

      window.__fqShellSnapshot = function() {
        syncRoute(true);
        syncHistory(true);
        syncTheme();
      };

      // Scheme A: Detect middle-area tap on reader pages to toggle Bookshelf + Bookmark pills
      function isReaderPath() {
        return /^\/book\/[^/]+\/read\/[^/]+/.test(window.location.pathname);
      }

      var touchStartY = 0;
      var touchStartX = 0;
      var touchMoved = false;
      document.addEventListener("touchstart", function(e) {
        if (e.touches && e.touches.length === 1) {
          touchStartX = e.touches[0].clientX;
          touchStartY = e.touches[0].clientY;
          touchMoved = false;
        }
      }, { passive: true, capture: true });

      document.addEventListener("touchmove", function(e) {
        if (e.touches && e.touches.length === 1) {
          if (Math.abs(e.touches[0].clientX - touchStartX) > 10 || Math.abs(e.touches[0].clientY - touchStartY) > 10) {
            touchMoved = true;
          }
        }
      }, { passive: true, capture: true });

      document.addEventListener("click", function(e) {
        setTimeout(syncTheme, 120);
        setTimeout(function() { syncRoute(false); syncHistory(false); }, 400);

        if (!isReaderPath() || touchMoved) return;
        try {
          var target = e.target;
          if (target && target.closest && target.closest('a, button, input, textarea, select, [role="button"], dialog, aside, nav')) {
            return;
          }
          var sel = window.getSelection ? String(window.getSelection()) : "";
          if (sel && sel.length > 0) return;

          var h = window.innerHeight || 800;
          var y = e.clientY || 0;
          if (y >= h * 0.20 && y <= h * 0.80) {
            post("readerTap", "toggle");
          }
        } catch (err) {}
      }, true);

      // Hide reader overlay smoothly as soon as user starts scrolling
      var lastScrollY = window.scrollY || 0;
      window.addEventListener("scroll", function() {
        if (!isReaderPath()) return;
        var curY = window.scrollY || 0;
        if (Math.abs(curY - lastScrollY) > 22) {
          lastScrollY = curY;
          post("readerTap", "hide");
        }
      }, { passive: true });

      // Hook localStorage.setItem to catch history & theme updates instantaneously
      try {
        var origSetItem = Storage.prototype.setItem;
        Storage.prototype.setItem = function(k, v) {
          origSetItem.apply(this, arguments);
          if (k === "fanqie_reading_history_v1" || k === "fanqie_reader_settings_v1" || k === "fanqie_site_theme_v1") {
            setTimeout(function() { syncHistory(true); }, 20);
            if (k !== "fanqie_reading_history_v1") {
              lastBgKey = "";
              setTimeout(syncTheme, 30);
              setTimeout(syncTheme, 200);
            }
          }
        };
      } catch (e) {}

      ["pushState", "replaceState"].forEach(function(fn) {
        var orig = history[fn];
        if (!orig) return;
        history[fn] = function() {
          var res = orig.apply(this, arguments);
          setTimeout(function() { syncRoute(false); }, 20);
          return res;
        };
      });
      window.addEventListener("popstate", function() { syncRoute(false); });
      window.addEventListener("hashchange", function() { syncRoute(false); });

      var themeTimer = null;
      function scheduleTheme() {
        if (themeTimer) return;
        themeTimer = setTimeout(function() {
          themeTimer = null;
          syncTheme();
        }, 80);
      }

      function attachObservers() {
        try {
          if (document.documentElement) {
            new MutationObserver(scheduleTheme).observe(document.documentElement, {
              attributes: true, attributeFilter: ["class", "style", "data-theme"]
            });
          }
          if (document.body) {
            new MutationObserver(scheduleTheme).observe(document.body, {
              attributes: true, attributeFilter: ["class", "style"]
            });
          }
        } catch (e) {}
      }

      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", function() {
          attachObservers();
          syncTheme();
          syncRoute(true);
          syncHistory(true);
        });
      } else {
        attachObservers();
        syncTheme();
        syncRoute(true);
        syncHistory(true);
      }

      window.addEventListener("load", function() {
        syncTheme();
        syncRoute(true);
        syncHistory(true);
      });
      setInterval(function() {
        syncTheme();
        syncHistory(false);
        syncRoute(false);
      }, 2000);
    })();
    """#

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true

        let controller = config.userContentController
        let handler = WeakScriptMessageHandler(context.coordinator)
        controller.add(handler, name: "themeChanged")
        controller.add(handler, name: "historySync")
        controller.add(handler, name: "routeChanged")
        controller.add(handler, name: "readerTap")

        let script = WKUserScript(source: Self.injectedScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        controller.addUserScript(script)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = context.coordinator

        context.coordinator.webView = webView
        webView.load(URLRequest(url: initialURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastSnapshotToken != store.refreshSnapshotToken {
            context.coordinator.lastSnapshotToken = store.refreshSnapshotToken
            webView.evaluateJavaScript("window.__fqShellSnapshot && window.__fqShellSnapshot();", completionHandler: nil)
        }

        if let restore = store.pendingWebRestore {
            DispatchQueue.main.async {
                store.pendingWebRestore = nil
                context.coordinator.applyWebRestore(restore, to: webView)
            }
        }

        if let targetURL = store.pendingNavigationURL {
            DispatchQueue.main.async {
                store.pendingNavigationURL = nil
                webView.load(URLRequest(url: targetURL))
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        let ucc = uiView.configuration.userContentController
        ucc.removeScriptMessageHandler(forName: "themeChanged")
        ucc.removeScriptMessageHandler(forName: "historySync")
        ucc.removeScriptMessageHandler(forName: "routeChanged")
        ucc.removeScriptMessageHandler(forName: "readerTap")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let store: BookshelfStore
        weak var webView: WKWebView?
        var lastSnapshotToken: Int = 0

        init(store: BookshelfStore) {
            self.store = store
        }

        func applyWebRestore(_ backup: BookshelfBackup, to webView: WKWebView) {
            var payload: [String: String] = [:]
            if let h = backup.webHistoryJSON, !h.isEmpty { payload["fanqie_reading_history_v1"] = h }
            if let s = backup.webReaderSettingsJSON, !s.isEmpty { payload["fanqie_reader_settings_v1"] = s }
            if let t = backup.webSiteTheme, !t.isEmpty { payload["fanqie_site_theme_v1"] = t }
            guard !payload.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: payload),
                  let json = String(data: data, encoding: .utf8) else { return }
            let js = """
            (function(map) {
              try {
                for (var k in map) { localStorage.setItem(k, map[k]); }
                window.location.reload();
              } catch (e) {}
            })(\(json));
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "themeChanged":
                guard let dict = message.body as? [String: Any],
                      let r = (dict["r"] as? NSNumber)?.doubleValue,
                      let g = (dict["g"] as? NSNumber)?.doubleValue,
                      let b = (dict["b"] as? NSNumber)?.doubleValue,
                      let dark = (dict["dark"] as? NSNumber)?.boolValue else { return }
                Task { @MainActor in
                    store.applyTheme(red: r, green: g, blue: b, isDark: dark)
                }
            case "historySync":
                if let dict = message.body as? [String: Any] {
                    let raw = (dict["history"] as? String) ?? "[]"
                    let settings = (dict["readerSettings"] as? String) ?? ""
                    let theme = (dict["siteTheme"] as? String) ?? ""
                    Task { @MainActor in
                        store.lastWebReaderSettingsJSON = settings
                        store.lastWebSiteTheme = theme
                        store.syncFromWebHistoryJSON(raw)
                    }
                } else if let raw = message.body as? String {
                    Task { @MainActor in
                        store.syncFromWebHistoryJSON(raw)
                    }
                }
            case "routeChanged":
                guard let path = message.body as? String else { return }
                Task { @MainActor in
                    store.updateRoute(path)
                }
            case "readerTap":
                let action = (message.body as? String) ?? "toggle"
                Task { @MainActor in
                    if action == "hide" {
                        store.hideReaderOverlay()
                    } else {
                        store.toggleReaderOverlay()
                    }
                }
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let path = webView.url?.path {
                Task { @MainActor in
                    store.updateRoute(path)
                }
            }
            webView.evaluateJavaScript("window.__fqShellSnapshot && window.__fqShellSnapshot();", completionHandler: nil)
        }
    }
}
