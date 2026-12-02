import Foundation

/// Optional Socrata (Tyler Data & Insights) **app token**. A token is not a credential for private data: it only
/// identifies the application so Socrata throttles it separately from the shared anonymous pool. Everything this project
/// reads from Socrata portals is public, so every importer must keep working with no token at all.
///
/// Rules enforced here, in one place:
/// - the token is only ever attached to **https** requests for Socrata data endpoints (`/resource/…`, `/api/…`), never to
///   plain http, camera image hosts or arbitrary URLs;
/// - a token that is not plain alphanumeric (8–64 characters) is dropped rather than put in a header, which also blocks
///   header injection from a mis-pasted value;
/// - the token is never logged, journalled, stored in the repo or included in an error.
public enum SocrataAppToken {
    public static let headerName = "X-App-Token"

    /// Socrata app tokens are short alphanumeric strings.
    public static func isValid(_ token: String) -> Bool {
        (8...64).contains(token.count) && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Returns `request` with the token attached when, and only when, it is valid and the request is a Socrata data call.
    public static func apply(_ token: String?, to request: URLRequest) -> URLRequest {
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), isValid(token),
              let url = request.url, url.scheme == "https",
              url.path.hasPrefix("/resource/") || url.path.hasPrefix("/api/") else { return request }
        var out = request
        out.setValue(token, forHTTPHeaderField: headerName)
        return out
    }

    /// Socrata answers 429 when a caller exceeds its allowance; the remedy is a token or slower paging.
    public static func isThrottle(status: Int) -> Bool { status == 429 }
}
