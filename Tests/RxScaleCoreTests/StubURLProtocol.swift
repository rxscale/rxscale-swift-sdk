import Foundation

/// A request as the stub server received it.
struct RecordedRequest {
    let method: String
    let url: URL
    let headers: [String: String]
    let body: Data?

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// What the stub answers: an HTTP response, a transport failure, or nothing.
enum StubReply {
    case response(status: Int, headers: [String: String], body: Data?)
    case failure(URLError)

    /// No answer: the session's timeout, or the request's, has to end the request. If neither does,
    /// the stub fails it after `StubURLProtocol.stallWatchdog` seconds with
    /// `URLError.resourceUnavailable`, so that a test sees the missing timeout instead of hanging.
    case stall
}

/// The fake server behind `StubURLProtocol`: answers requests from a queue, in order, and
/// records them. Tests run one at a time, so there is one current server.
final class StubServer: @unchecked Sendable {
    private static let currentLock = NSLock()
    private static var currentServer: StubServer?

    static var current: StubServer? {
        currentLock.lock()
        defer { currentLock.unlock() }
        return currentServer
    }

    private let lock = NSLock()
    private var replies: [StubReply]
    private let respond: (@Sendable (RecordedRequest) -> StubReply)?
    private var received: [RecordedRequest] = []

    init(replies: [StubReply]) {
        self.replies = replies
        self.respond = nil
    }

    /// A server that answers every request with `respond(request)` instead of from a queue.
    init(respond: @escaping @Sendable (RecordedRequest) -> StubReply) {
        self.replies = []
        self.respond = respond
    }

    /// Makes this the server of every stubbed session until `stop()`.
    func start() {
        Self.currentLock.lock()
        Self.currentServer = self
        Self.currentLock.unlock()
    }

    func stop() {
        Self.currentLock.lock()
        if Self.currentServer === self {
            Self.currentServer = nil
        }
        Self.currentLock.unlock()
    }

    var requests: [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    func receive(_ request: RecordedRequest) -> StubReply {
        lock.lock()
        defer { lock.unlock() }
        received.append(request)
        if let respond = respond {
            return respond(request)
        }
        if replies.isEmpty {
            return .response(status: 599, headers: [:], body: Data("no response left in the fixture".utf8))
        }
        return replies.removeFirst()
    }

    /// A session configuration whose requests all go to the current stub server.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        return configuration
    }
}

/// Serves every request of a stubbed session from `StubServer.current`.
///
/// A `3xx` with a `Location` is a redirect, as an HTTP stack reports it: the session asks its
/// delegate whether to follow. When the delegate follows, the session stops this load and sends the
/// redirected request, which reaches the stub server as one more request. When it refuses, the `3xx`
/// is the answer: the stub delivers it a moment later, unless the session stopped the load first.
final class StubURLProtocol: URLProtocol {
    /// How long a redirect waits for the session's decision before the stub delivers the `3xx`.
    private static let redirectDecisionTime: TimeInterval = 0.1

    /// How long a stalled request waits before the stub gives up on the session's timeout.
    static let stallWatchdog: TimeInterval = 10

    private let pendingLock = NSLock()
    private var pending: DispatchWorkItem?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        guard let server = StubServer.current else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch server.receive(recorded) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: Self.failing(error, url: url))
        case .stall:
            later(after: Self.stallWatchdog) { stub in
                stub.client?.urlProtocol(stub, didFailWithError: URLError(.resourceUnavailable))
            }
        case .response(let status, let headers, let body):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            guard (300...399).contains(status), let target = Self.redirectTarget(of: response, from: url) else {
                deliver(response, body)
                return
            }
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            later(after: Self.redirectDecisionTime) { stub in
                stub.deliver(response, body)
            }
        }
    }

    override func stopLoading() {
        pendingLock.lock()
        let item = pending
        pending = nil
        pendingLock.unlock()
        item?.cancel()
    }

    private func deliver(_ response: HTTPURLResponse, _ body: Data?) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body = body, !body.isEmpty {
            client?.urlProtocol(self, didLoad: body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    /// Runs `action` after `seconds` on another queue, unless the session stops the load first.
    private func later(after seconds: TimeInterval, _ action: @escaping (StubURLProtocol) -> Void) {
        let item = DispatchWorkItem { [weak self] in
            guard let stub = self else {
                return
            }
            action(stub)
        }
        pendingLock.lock()
        pending = item
        pendingLock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// The absolute URL a redirect's `Location` names, relative to `url`.
    private static func redirectTarget(of response: HTTPURLResponse, from url: URL) -> URL? {
        guard let location = response.value(forHTTPHeaderField: "Location") else {
            return nil
        }
        return URL(string: location, relativeTo: url)?.absoluteURL
    }

    /// `error` naming the request's full URL, query included, as URLSession's own errors do.
    private static func failing(_ error: URLError, url: URL) -> URLError {
        var userInfo = (error as NSError).userInfo
        userInfo[NSURLErrorFailingURLErrorKey] = url
        userInfo[NSURLErrorFailingURLStringErrorKey] = url.absoluteString
        return URLError(error.code, userInfo: userInfo)
    }

    /// URLSession hands the body to a protocol as a stream, not as `httpBody`.
    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }
}
