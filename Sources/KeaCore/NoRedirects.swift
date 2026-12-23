import Foundation

/// A session with this as its delegate stays at the address it was sent to. A server that answers "go to this other
/// address" gets no second request, so a key, and what a model is given to read, are never carried on to a place
/// the user did not name.
public final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() { super.init() }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
