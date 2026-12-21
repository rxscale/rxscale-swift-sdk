import Foundation

/// A request as the route stub received it.
struct RouteRequest {
    let route: String
    let url: URL
    let headers: [String: String]
    let body: Data?
    let timeoutInterval: TimeInterval

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The query parameters, decoded.
    var query: [String: String] {
        var parameters: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            parameters[item.name] = item.value ?? ""
        }
        return parameters
    }
}

/// What the stub answers: an HTTP response, or a transport failure.
enum RouteReply {
    case response(status: Int, headers: [String: String], body: Data?)
    case failure(URLError)
}

/// The fake server behind `RouteStubProtocol`: answers each request from the queue of its route
/// (`METHOD /encoded/path`) and records every request in arrival order. Tests run one at a time,
/// so there is one current server.
///
/// The answers of `held` routes wait until `release()`; after that they come at once. A held
/// request whose load the session stopped, for example because its task was cancelled, is never
/// answered.
final class RouteServer: @unchecked Sendable {
    private static let currentLock = NSLock()
    private static var currentServer: RouteServer?

    static var current: RouteServer? {
        currentLock.lock()
        defer { currentLock.unlock() }
        return currentServer
    }

    private let lock = NSLock()
    private var queues: [String: [RouteReply]]
    private var received: [RouteRequest] = []
    private let held: Set<String>
    private var released = false
    private var waiting: [DispatchWorkItem] = []
    private var heldCount = 0

    init(routes: [String: [RouteReply]], held: Set<String> = []) {
        self.queues = routes
        self.held = held
    }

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

    var requests: [RouteRequest] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    func receive(_ request: RouteRequest) -> RouteReply {
        lock.lock()
        defer { lock.unlock() }
        received.append(request)
        guard var queue = queues[request.route], !queue.isEmpty else {
            return .response(status: 599, headers: [:], body: Data("no response left for \(request.route)".utf8))
        }
        let reply = queue.removeFirst()
        queues[request.route] = queue
        return reply
    }

    /// How many requests of held routes arrived before `release()`.
    var heldArrivals: Int {
        lock.lock()
        defer { lock.unlock() }
        return heldCount
    }

    /// Keeps `answer` of a request to `route` until `release()`; `false` when `route` is not held,
    /// or no longer.
    func hold(_ route: String, _ answer: DispatchWorkItem) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard held.contains(route), !released else {
            return false
        }
        heldCount += 1
        waiting.append(answer)
        return true
    }

    /// Answers the held requests whose loads still run, and from now on held routes at once.
    func release() {
        lock.lock()
        released = true
        let answers = waiting
        waiting = []
        lock.unlock()
        for answer in answers {
            DispatchQueue.global().async(execute: answer)
        }
    }

    /// A session configuration whose requests all go to the current route server. Its timeout is
    /// the SDK's own, 30 s, so a request that arrives with another timeout set it itself.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubProtocol.self]
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        return configuration
    }
}

/// Serves every request of a stubbed session from `RouteServer.current`.
final class RouteStubProtocol: URLProtocol {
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
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        let method = request.httpMethod ?? "GET"
        let recorded = RouteRequest(
            route: method + " " + path,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request),
            timeoutInterval: request.timeoutInterval
        )
        guard let server = RouteServer.current else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let reply = server.receive(recorded)
        let answer = DispatchWorkItem { [weak self] in
            self?.answer(reply, url: url)
        }
        pendingLock.lock()
        pending = answer
        pendingLock.unlock()
        if !server.hold(recorded.route, answer) {
            answer.perform()
        }
    }

    override func stopLoading() {
        pendingLock.lock()
        let answer = pending
        pending = nil
        pendingLock.unlock()
        answer?.cancel()
    }

    private func answer(_ reply: RouteReply, url: URL) {
        switch reply {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: Self.failing(error, url: url))
        case .response(let status, let headers, let body):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let body = body, !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// `error` naming the request's full URL, as URLSession's own errors do.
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
