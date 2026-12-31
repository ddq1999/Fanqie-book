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
          post("historySync", raw);
        } catch (e) {}
      }

      var lastPath = "";
      function syncRoute() {
        try {
          var p = window.location.pathname + window.location.search;
          if (p === lastPath) return;
          lastPath = p;
          post("routeChanged", p);
          setTimeout(syncTheme, 60);
          setTimeout(syncTheme, 280);
          setTimeout(function() { syncHistory(false); }, 350);
        } catch (e) {}
      }

      // Hook localStorage.setItem to catch history & theme updates instantaneously
      try {
        var origSetItem = Storage.prototype.setItem;
        Storage.prototype.setItem = function(k, v) {
          origSetItem.apply(this, arguments);
          if (k === "fanqie_reading_history_v1") {
            setTimeout(function() { syncHistory(false); }, 20);
          } else if (k === "fanqie_site_theme_v1" || k === "fanqie_reader_settings_v1") {
            lastBgKey = "";
            setTimeout(syncTheme, 30);
            setTimeout(syncTheme, 200);
          }
        };
      } catch (e) {}

      // Hook SPA navigation
      ["pushState", "replaceState"].forEach(function(fn) {
        var orig = history[fn];
        if (!orig) return;
        history[fn] = function() {
          var res = orig.apply(this, arguments);
          setTimeout(syncRoute, 20);
          return res;
        };
      });
      window.addEventListener("popstate", syncRoute);
      window.addEventListener("hashchange", syncRoute);

      // Observe theme / DOM changes on root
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
          syncRoute();
          syncHistory(true);
        });
      } else {
        attachObservers();
        syncTheme();
        syncRoute();
        syncHistory(true);
      }

      window.addEventListener("load", function() {
        syncTheme();
        syncRoute();
        syncHistory(true);
      });
      document.addEventListener("click", function() {
        setTimeout(syncTheme, 120);
        setTimeout(function() { syncHistory(false); }, 400);
      }, true);
      setInterval(function() {
        syncTheme();
        syncHistory(false);
        syncRoute();
      }, 2500);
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
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let store: BookshelfStore
        weak var webView: WKWebView?

        init(store: BookshelfStore) {
            self.store = store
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
                guard let raw = message.body as? String else { return }
                Task { @MainActor in
                    store.syncFromWebHistoryJSON(raw)
                }
            case "routeChanged":
                guard let path = message.body as? String else { return }
                Task { @MainActor in
                    store.currentRoute = ParsedRoute.parse(path)
                }
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let path = webView.url?.path {
                Task { @MainActor in
                    store.currentRoute = ParsedRoute.parse(path)
                }
            }
            webView.evaluateJavaScript("try { localStorage.getItem('fanqie_reading_history_v1') || '[]'; } catch(e) { '[]'; }") { [weak self] result, _ in
                if let raw = result as? String {
                    Task { @MainActor in
                        self?.store.syncFromWebHistoryJSON(raw)
                    }
                }
            }
        }
    }
}
