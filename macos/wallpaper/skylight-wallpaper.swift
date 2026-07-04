// skylight-wallpaper.swift
// Renders a Skylight instance (local or Dockerized) as a live desktop
// wallpaper. Sits just above the macOS system wallpaper, below all normal
// windows and desktop icons — your existing desktop is unaffected.
//
// Build:
//   swiftc skylight-wallpaper.swift -o skylight-wallpaper \
//     -framework Cocoa -framework WebKit
// Run (URL comes from the SKYLIGHT_URL env var, set by launchd):
//   SKYLIGHT_URL=http://127.0.0.1:3000/ ./skylight-wallpaper

import Cocoa
import WebKit

let urlString = ProcessInfo.processInfo.environment["SKYLIGHT_URL"] ?? "http://127.0.0.1:3000/"
// A plain `let` built from an immediately-invoked closure, not `guard let` —
// top-level script-mode `guard let` bindings can't be closed over by a class
// declared later in the same file ("class declaration cannot close over
// value defined in outer scope"); this form can.
let SKYLIGHT_URL: URL = {
    guard let u = URL(string: urlString) else {
        fputs("SKYLIGHT_URL is not a valid URL: \(urlString)\n", stderr)
        exit(1)
    }
    return u
}()
let CHECK_URL = SKYLIGHT_URL.appendingPathComponent("api/health")

let debugLogPath = NSTemporaryDirectory() + "skylight-wallpaper-debug.log"
func debugLog(_ msg: String) {
    let line = "\(Date()) \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: debugLogPath),
           let fh = FileHandle(forWritingAtPath: debugLogPath) {
            fh.seekToEndOfFile()
            fh.write(data)
            fh.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: debugLogPath))
        }
    }
}

// Retry until the server is up (launchd/Docker startup ordering isn't guaranteed)
let RETRY_INTERVAL: TimeInterval = 3

// Window level: below desktop icons, above the system wallpaper image.
// desktopIconWindow = -2147483603; one below puts us between wallpaper and icons.
let WALLPAPER_LEVEL = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)

class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var webViews: [WKWebView] = []
    var windows:  [NSWindow]  = []
    var serverReady = false

    func applicationDidFinishLaunching(_ n: Notification) {
        debugLog("launching, target URL: \(SKYLIGHT_URL.absoluteString)")
        buildWindows()
        waitForServer()
        startReloadTimer()

        // Re-render on screen layout changes (plugging in an external display)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    // MARK: - Window setup

    func buildWindows() {
        for win in windows { win.close() }
        windows.removeAll()
        webViews.removeAll()

        for screen in NSScreen.screens {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false,
                screen: screen
            )
            // AppKit quirk: NSWindow(contentRect:screen:) miscomputes the frame
            // (multiplies by the wrong screen's backingScaleFactor) when the
            // target screen isn't the key window's screen and has a different
            // scale factor than it — reproducible on mixed-DPI multi-monitor
            // setups (e.g. Retina built-in + non-Retina external). Forcing
            // setFrame explicitly after init corrects it.
            win.setFrame(screen.frame, display: false)
            win.level = WALLPAPER_LEVEL
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.ignoresMouseEvents = true

            let cfg = WKWebViewConfiguration()
            cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

            // Frame must be relative to the content view (0,0), NOT global screen coords.
            let localFrame = CGRect(origin: .zero, size: screen.frame.size)
            let wv = WKWebView(frame: localFrame, configuration: cfg)
            wv.autoresizingMask = [.width, .height]
            wv.setValue(false, forKey: "drawsBackground")   // transparent chrome
            wv.navigationDelegate = self
            wv.allowsBackForwardNavigationGestures = false

            win.contentView = wv
            win.orderFront(nil)
            windows.append(win)
            webViews.append(wv)
        }
    }

    @objc func screensChanged() {
        buildWindows()
        if serverReady { loadAll() }
    }

    // MARK: - Server readiness

    func waitForServer() {
        func poll() {
            let t = URLSession.shared.dataTask(with: CHECK_URL) { [weak self] _, resp, _ in
                let ok = (resp as? HTTPURLResponse)?.statusCode == 200
                DispatchQueue.main.async {
                    if ok {
                        self?.serverReady = true
                        self?.loadAll()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + RETRY_INTERVAL) { poll() }
                    }
                }
            }
            t.resume()
        }
        poll()
    }

    func loadAll() {
        let req = URLRequest(url: SKYLIGHT_URL, cachePolicy: .reloadIgnoringLocalCacheData)
        webViews.forEach { $0.load(req) }
    }

    // MARK: - Navigation delegate (proves content actually loaded per screen)

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let idx = webViews.firstIndex(of: webView) ?? -1
        debugLog("webView[\(idx)] didFail: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let idx = webViews.firstIndex(of: webView) ?? -1
        debugLog("webView[\(idx)] didFailProvisional: \(error.localizedDescription)")
    }

    // MARK: - Periodic reload (recover from stale WebSocket)
    // A 5-minute reload is a last-resort safety net; Skylight's own WS
    // reconnects on its own well before this would ever fire.
    func startReloadTimer() {
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.webViews.forEach { $0.reload() }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon, no menu bar
app.run()
