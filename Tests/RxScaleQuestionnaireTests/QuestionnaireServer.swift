import Foundation
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

let questionnaireBaseURL = URL(string: "https://api.example.com")!
let questionnaireRoute = "GET /v4/anamnesis/questionnaires/questionnaire-0001"
let productsRoute = "GET /v4/anamnesis/questionnaires/questionnaire-0001/products"
let submissionsRoute = "POST /v4/anamnesis/questionnaires/questionnaire-0001/submissions"

/// An `RxScale` on the example host whose requests reach only the current `QuestionnaireServer`;
/// retries do not wait.
func stubbedRxScale(logger: RxLogger? = nil) -> RxScale {
    RxScale(
        configuration: RxScaleConfiguration(environment: .custom(questionnaireBaseURL), logger: logger),
        protocolClasses: [QuestionnaireStubProtocol.self],
        sleep: { _ in }
    )
}

/// Thread-safe list for values recorded from `@Sendable` closures.
final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/// A request as the stub server received it.
struct StubRequest {
    /// `METHOD /encoded/path`, without the query.
    let route: String
    let url: URL
    let headers: [String: String]
    let body: Data?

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

    /// The body parsed as JSON; `nil` without a JSON body.
    var json: JSONValue? {
        body.flatMap { JSONValue(data: $0) }
    }
}

/// What the stub answers: an HTTP response, or a transport failure.
enum StubAnswer {
    case response(status: Int, headers: [String: String], body: Data?)
    case failure(URLError)

    /// A JSON response.
    static func json(_ text: String, status: Int = 200) -> StubAnswer {
        .response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }
}

/// The fake API behind `QuestionnaireStubProtocol`: answers each request from the queue of its route
/// (`METHOD /encoded/path`) and records every request in arrival order. A route without an answer
/// left gets `599`. Tests run one at a time, so there is one current server.
///
/// An answer added with `held: true` waits until `releaseHeld()`, so a test sees the screen
/// between the request and its answer. A held request whose load the session stopped, for example
/// because its task was cancelled, is never answered.
final class QuestionnaireServer: @unchecked Sendable {
    private static let currentLock = NSLock()
    private static var currentServer: QuestionnaireServer?

    static var current: QuestionnaireServer? {
        currentLock.lock()
        defer { currentLock.unlock() }
        return currentServer
    }

    private let lock = NSLock()
    private var queues: [String: [(answer: StubAnswer, held: Bool)]] = [:]
    private var received: [StubRequest] = []
    private var heldAnswers: [DispatchWorkItem] = []

    init(routes: [String: [StubAnswer]] = [:]) {
        for (route, answers) in routes {
            queues[route] = answers.map { (answer: $0, held: false) }
        }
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

    /// Queues `answer` for the next request to `route` after the ones already queued.
    func answer(_ route: String, _ answer: StubAnswer, held: Bool = false) {
        lock.lock()
        queues[route, default: []].append((answer: answer, held: held))
        lock.unlock()
    }

    /// Answers the held requests that arrived, and their loads still run.
    func releaseHeld() {
        lock.lock()
        let answers = heldAnswers
        heldAnswers = []
        lock.unlock()
        for answer in answers {
            DispatchQueue.global().async(execute: answer)
        }
    }

    var requests: [StubRequest] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    /// How many requests reached `route`.
    func count(_ route: String) -> Int {
        requests.filter { $0.route == route }.count
    }

    /// The answer for `request`, and whether it waits for `releaseHeld()`.
    func receive(_ request: StubRequest) -> (answer: StubAnswer, held: Bool) {
        lock.lock()
        defer { lock.unlock() }
        received.append(request)
        guard var queue = queues[request.route], !queue.isEmpty else {
            return (.response(status: 599, headers: [:], body: Data("no answer left for \(request.route)".utf8)), false)
        }
        let next = queue.removeFirst()
        queues[request.route] = queue
        return next
    }

    func keep(_ answer: DispatchWorkItem) {
        lock.lock()
        heldAnswers.append(answer)
        lock.unlock()
    }
}

/// Serves every request of a stubbed session (`stubbedRxScale()`) from `QuestionnaireServer.current`.
final class QuestionnaireStubProtocol: URLProtocol {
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
        let recorded = StubRequest(
            route: (request.httpMethod ?? "GET") + " " + path,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        guard let server = QuestionnaireServer.current else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (reply, held) = server.receive(recorded)
        let answer = DispatchWorkItem { [weak self] in
            self?.answer(reply, url: url)
        }
        pendingLock.lock()
        pending = answer
        pendingLock.unlock()
        if held {
            server.keep(answer)
        } else {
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

    private func answer(_ reply: StubAnswer, url: URL) {
        switch reply {
        case .failure(let error):
            var userInfo = (error as NSError).userInfo
            userInfo[NSURLErrorFailingURLErrorKey] = url
            userInfo[NSURLErrorFailingURLStringErrorKey] = url.absoluteString
            client?.urlProtocol(self, didFailWithError: URLError(error.code, userInfo: userInfo))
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
