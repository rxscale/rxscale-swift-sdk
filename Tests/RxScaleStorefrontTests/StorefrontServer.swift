import Foundation
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleStorefront

/// A request as the stub server received it.
struct StorefrontStubRequest: Sendable {
    /// `METHOD /encoded/path`, without the query.
    let route: String
    let url: URL
    let headers: [String: String]
    let body: Data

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
enum StorefrontStubAnswer: Sendable {
    case response(status: Int, headers: [String: String], body: Data)
    case failure(URLError.Code)

    /// A JSON response.
    static func json(_ text: String, status: Int = 200) -> StorefrontStubAnswer {
        .response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }
}

/// A fake API on a host of its own: each test makes one, so requests of a test that already ended
/// never reach the next test's server. Each route is answered by its handler; a route without one
/// gets `404 {"error": "Resource not found"}`. Every request is recorded.
final class StorefrontServer: @unchecked Sendable {
    private static let registryLock = NSLock()
    private static var registry: [String: StorefrontServer] = [:]
    private static var made = 0

    let host: String
    private let lock = NSLock()
    private var handlers: [String: @Sendable (StorefrontStubRequest) -> StorefrontStubAnswer] = [:]
    private var received: [StorefrontStubRequest] = []

    init() {
        Self.registryLock.lock()
        Self.made += 1
        host = "storefront-\(Self.made).example.com"
        Self.registryLock.unlock()
    }

    var baseURL: URL {
        URL(string: "https://\(host)")!
    }

    func start() {
        Self.registryLock.lock()
        Self.registry[host] = self
        Self.registryLock.unlock()
    }

    func stop() {
        Self.registryLock.lock()
        Self.registry[host] = nil
        Self.registryLock.unlock()
    }

    static func server(for host: String) -> StorefrontServer? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry[host]
    }

    /// Answers `route` with what `handle` makes of each request.
    func answer(_ route: String, _ handle: @escaping @Sendable (StorefrontStubRequest) -> StorefrontStubAnswer) {
        lock.lock()
        handlers[route] = handle
        lock.unlock()
    }

    /// Answers `route` with `answer` every time.
    func answer(_ route: String, _ answer: StorefrontStubAnswer) {
        self.answer(route) { _ in answer }
    }

    var requests: [StorefrontStubRequest] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    func count(_ route: String) -> Int {
        requests.filter { $0.route == route }.count
    }

    /// The answer for `request`.
    func receive(_ request: StorefrontStubRequest) -> StorefrontStubAnswer {
        lock.lock()
        defer { lock.unlock() }
        received.append(request)
        guard let handler = handlers[request.route] else {
            return .json("{\"error\":\"Resource not found\"}", status: 404)
        }
        return handler(request)
    }
}

/// Serves every request of a stubbed session from the `StorefrontServer` of the request's host.
final class StorefrontStubProtocol: URLProtocol {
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
        let recorded = StorefrontStubRequest(
            route: (request.httpMethod ?? "GET") + " " + path,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        guard let server = url.host.flatMap({ StorefrontServer.server(for: $0) }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch server.receive(recorded) {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: [NSURLErrorFailingURLErrorKey: url]))
        case .response(let status, let headers, let body):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    /// URLSession hands the body to a protocol as a stream, not as `httpBody`.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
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

/// An `RxScale` on `server`'s host whose requests reach only that server; retries do not wait.
func stubbedRxScale(_ server: StorefrontServer, storefront: RxStorefrontAddress?, logger: RxLogger? = nil) -> RxScale {
    RxScale(
        configuration: RxScaleConfiguration(
            environment: .custom(server.baseURL),
            storefront: storefront,
            logger: logger
        ),
        protocolClasses: [StorefrontStubProtocol.self],
        sleep: { _ in }
    )
}

/// A storefront client on `server` for the example storefront, keeping its requests in `tokens`.
func stubbedClient(
    _ server: StorefrontServer,
    storefront: RxStorefrontAddress? = RxStorefrontAddress(slug: exampleSlug, publishableKey: exampleKey),
    tokens: TrackingTokenStore = MemoryTrackingTokens(),
    logger: RxLogger? = nil
) -> StorefrontClient {
    let rx = stubbedRxScale(server, storefront: storefront, logger: logger)
    return StorefrontClient(http: rx.http, address: storefront, tokens: tokens)
}

/// The routes of the example storefront.
let configuratorRoute = "GET /v1/storefront/example-shop/configurator"
let verificationsRoute = "POST /v1/storefront/example-shop/verifications"
let confirmRoute = "POST /v1/storefront/example-shop/verifications/confirm"
let requestsRoute = "POST /v1/storefront/example-shop/requests"
let statusRoute = "GET /v1/storefront/example-shop/requests/tracking-token-0001"
