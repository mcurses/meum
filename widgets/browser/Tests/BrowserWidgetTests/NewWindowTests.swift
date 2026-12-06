import WebKit
import XCTest
@testable import BrowserWidget

/// A page's script must not open windows without a click: each would land as a tab in the default browser.
@MainActor
final class NewWindowTests: XCTestCase {
    final class Counter: NSObject, WKUIDelegate, WKNavigationDelegate {
        var asked = 0
        var loaded = false
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            asked += 1
            return nil
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
    }

    /// How often WebKit asks for a new window while a page calls window.open on its own, without a click.
    private func windowsAsked(restricted: Bool) -> Int {
        let config = WKWebViewConfiguration()
        if restricted { BrowserWidget.restrictWindows(config.preferences) } else {
            config.preferences.javaScriptCanOpenWindowsAutomatically = true
        }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), configuration: config)
        let counter = Counter()
        web.uiDelegate = counter
        web.navigationDelegate = counter
        web.loadHTMLString("""
            <script>window.open('https://example.invalid/a'); setTimeout(() => window.open('https://example.invalid/b'), 10)</script>
            """, baseURL: URL(string: "https://example.invalid/"))
        // until the page loaded, then half a second for the timer's window.open
        let end = Date().addingTimeInterval(5)
        while Date() < end, !counter.loaded { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        return counter.asked
    }

    func testScriptedWindowOpenWithoutAClickOpensNothing() {
        XCTAssertEqual(windowsAsked(restricted: false), 2, "the probe sees a scripted window.open when it is allowed")
        XCTAssertEqual(windowsAsked(restricted: true), 0)
    }
}
