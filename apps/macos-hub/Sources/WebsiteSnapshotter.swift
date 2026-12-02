import AccountabilityKit
import Foundation
#if canImport(WebKit)
import WebKit

/// PDF rendering injected for testing; production uses `WKWebViewPDFRenderer`.
@MainActor
protocol WebsitePDFRendering: AnyObject {
    func pdfData(for url: URL) async throws -> Data
}

/// Website snapshot capture (item 5, 2026-12-01): render a confirmed finding's public web page on-device with
/// `WKWebView.createPDF` into an offscreen web view (non-persistent data store; nothing is sent anywhere by the Hub;
/// no telemetry) and hand back PDF bytes for the artifact vault. Only `https` URLs are rendered; social-profile
/// findings are never fetched (LEGAL-ETHICS addendum 2026-12-01 (2)).
@MainActor
final class WKWebViewPDFRenderer: NSObject, WebsitePDFRendering, WKNavigationDelegate {
    enum SnapshotError: Error { case notHTTPS, navigationFailed(String), timeout }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?

    func pdfData(for url: URL) async throws -> Data {
        guard url.scheme == "https", url.host != nil else { throw SnapshotError.notHTTPS }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        wv.navigationDelegate = self
        self.webView = wv
        defer { self.webView = nil }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            wv.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        }

        let data: Data = try await withCheckedThrowingContinuation { cont in
            wv.createPDF { result in
                switch result {
                case .success(let data): cont.resume(returning: data)
                case .failure(let error): cont.resume(throwing: error)
                }
            }
        }
        guard data.prefix(5) == Data("%PDF-".utf8) || !data.isEmpty else { throw SnapshotError.navigationFailed("empty PDF") }
        return data
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume(returning: ()); continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: SnapshotError.navigationFailed(error.localizedDescription)); continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: SnapshotError.navigationFailed(error.localizedDescription)); continuation = nil
    }
}
#endif
