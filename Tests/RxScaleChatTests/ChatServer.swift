import Foundation
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

let chatConversation = "conversation-0001"

/// The routes of `chatConversation`, as the stub server names them.
let redeemRoute = "POST /v1/patient/chat/token/redeem"
let messagesRoute = "GET /v1/patient/chat/conversations/conversation-0001/messages"
let sendRoute = "POST /v1/patient/chat/conversations/conversation-0001/messages"
let readRoute = "POST /v1/patient/chat/conversations/conversation-0001/read"
let typingRoute = "POST /v1/patient/chat/conversations/conversation-0001/typing"
let typingStatusRoute = "GET /v1/patient/chat/conversations/conversation-0001/typing"

/// A request as the stub server received it.
struct ChatStubRequest: Sendable {
    /// `METHOD /encoded/path`, without the query.
    let route: String
    let url: URL
    let headers: [String: String]
    let body: Data

    /// When it arrived, on the uptime clock.
    let at: TimeInterval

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

    /// The raw query, or `nil` without one.
    var rawQuery: String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
    }

    /// The body parsed as a JSON object; `nil` without one.
    var json: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body, options: [])) as? [String: Any]
    }
}

/// What the stub answers: an HTTP response, or a transport failure.
enum ChatStubAnswer: Sendable {
    case response(status: Int, headers: [String: String], body: Data)
    case failure(URLError.Code)

    /// A JSON response.
    static func json(_ text: String, status: Int = 200) -> ChatStubAnswer {
        .response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }

    /// An HTML page, as a front end answers.
    static func html(_ status: Int) -> ChatStubAnswer {
        .response(status: status, headers: ["Content-Type": "text/html"], body: Data("<html><body>\(status)</body></html>".utf8))
    }
}

/// A fake API on a host of its own: each test makes one, so requests of a test that already ended
/// never reach the next test's server. Each route is answered by its handler, after its delay; a
/// route without one gets `404 {"error": "Resource not found"}`. Every request is recorded.
final class ChatServer: @unchecked Sendable {
    private static let registryLock = NSLock()
    private static var registry: [String: ChatServer] = [:]
    private static var made = 0

    let host: String
    private let lock = NSLock()
    private var handlers: [String: (handle: @Sendable (ChatStubRequest) -> ChatStubAnswer, delay: TimeInterval)] = [:]
    private var received: [ChatStubRequest] = []

    init() {
        Self.registryLock.lock()
        Self.made += 1
        host = "chat-\(Self.made).example.com"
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

    static func server(for host: String) -> ChatServer? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry[host]
    }

    /// Answers `route` with what `handle` makes of each request, after `delay` seconds.
    func answer(_ route: String, delay: TimeInterval = 0, _ handle: @escaping @Sendable (ChatStubRequest) -> ChatStubAnswer) {
        lock.lock()
        handlers[route] = (handle: handle, delay: delay)
        lock.unlock()
    }

    /// Answers `route` with `answer` every time, after `delay` seconds.
    func answer(_ route: String, _ answer: ChatStubAnswer, delay: TimeInterval = 0) {
        self.answer(route, delay: delay) { _ in answer }
    }

    /// Answers the messages route with `messages`, in the API's shape.
    func messages(_ messages: [ChatMessage], delay: TimeInterval = 0) {
        answer(messagesRoute, .json(serverJSON(messages)), delay: delay)
    }

    /// Answers a send with the message at `sequence`, echoing its client_message_uuid.
    func accepts(_ sequence: Int, delay: TimeInterval = 0) {
        answer(sendRoute, delay: delay) { request in
            let uuid = request.json?["client_message_uuid"] as? String ?? ""
            let uid = String(format: "message-%04d", sequence)
            return .json(
                "{\"uid\":\"\(uid)\",\"sequence_number\":\(sequence),\"client_message_uuid\":\"\(uuid)\",\"created_at\":\(1_800_000_000 + 60 * sequence)}",
                status: 201
            )
        }
    }

    var requests: [ChatStubRequest] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    /// Whether the test set an answer for `route`.
    func hasHandler(_ route: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return handlers[route] != nil
    }

    func count(_ route: String, query: (String?) -> Bool = { _ in true }) -> Int {
        requests.filter { $0.route == route && query($0.rawQuery) }.count
    }

    /// The answer for `request`, and how long it waits.
    func receive(_ request: ChatStubRequest) -> (answer: ChatStubAnswer, delay: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        received.append(request)
        guard let handler = handlers[request.route] else {
            return (.json("{\"error\":\"Resource not found\"}", status: 404), 0)
        }
        return (handler.handle(request), handler.delay)
    }
}

/// The messages in the API's shape.
func serverJSON(_ messages: [ChatMessage]) -> String {
    let rows: [[String: Any]] = messages.map { message in
        let sender: String
        switch message.sender {
        case .patient:
            sender = "PATIENT"
        case .doctor:
            sender = "DOCTOR"
        case .other:
            sender = "ASSISTANT"
        }
        return [
            "uid": message.uid ?? "",
            "conversation_uid": chatConversation,
            "sequence_number": message.sequenceNumber ?? 0,
            "sender_type": sender,
            "sender_uid": "participant-0001",
            "message_type": "TEXT",
            "is_deleted": message.isDeleted,
            "created_at": Int64(message.createdAt.timeIntervalSince1970),
            "body": message.body,
        ]
    }
    let data = (try? JSONSerialization.data(withJSONObject: rows, options: [])) ?? Data("[]".utf8)
    return String(decoding: data, as: UTF8.self)
}

/// Serves every request of a stubbed session from the `ChatServer` of the request's host.
final class ChatStubProtocol: URLProtocol {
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
        let recorded = ChatStubRequest(
            route: (request.httpMethod ?? "GET") + " " + path,
            url: url,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request),
            at: ProcessInfo.processInfo.systemUptime
        )
        guard let server = url.host.flatMap({ ChatServer.server(for: $0) }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (reply, delay) = server.receive(recorded)
        let answer = DispatchWorkItem { [weak self] in
            self?.answer(reply, url: url)
        }
        pendingLock.lock()
        pending = answer
        pendingLock.unlock()
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: answer)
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

    private func answer(_ reply: ChatStubAnswer, url: URL) {
        switch reply {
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
func stubbedRxScale(_ server: ChatServer, logger: RxLogger? = nil, provider: (@Sendable (String) async throws -> String)? = nil) -> RxScale {
    RxScale(
        configuration: RxScaleConfiguration(
            environment: .custom(server.baseURL),
            chatTokenProvider: provider,
            logger: logger
        ),
        protocolClasses: [ChatStubProtocol.self],
        sleep: { _ in }
    )
}

/// Short intervals, so the tests run in real time.
let fastTimings = ChatTimings(poll: .milliseconds(100), resync: .seconds(1_000), typingThrottle: .seconds(4), maxBackoff: .seconds(60))

/// A session token for `chatConversation`, valid until 2100.
let sessionToken = testJWT(["exp": 4_102_444_800, "iat": 1_800_000_000, "conversation_uid": chatConversation])

/// Hands out `invite-0001`, `invite-0002`, … and counts them.
final class InviteProvider: @unchecked Sendable {
    private let lock = NSLock()
    private var handedOut = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return handedOut
    }

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        handedOut += 1
        return String(format: "invite-%04d", handedOut)
    }
}

/// A chat client on `server`, which redeems every invite for `sessionToken`, unless the test set
/// another answer for the redeem.
func stubbedChat(
    _ server: ChatServer,
    timings: ChatTimings = fastTimings,
    foreground: ChatForeground = ChatForeground(isForeground: true),
    clock: ChatClock = .continuous,
    logger: RxLogger? = nil,
    invites: InviteProvider = InviteProvider(),
    provider: (@Sendable (String) async throws -> String)? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
) -> ChatClient {
    if !server.hasHandler(redeemRoute) {
        server.answer(redeemRoute, .json("{\"session_token\":\"\(sessionToken)\",\"conversation_uid\":\"\(chatConversation)\"}"))
    }
    let tokens: @Sendable (String) async throws -> String = provider ?? { _ in invites.next() }
    let rx = stubbedRxScale(server, logger: logger, provider: tokens)
    return ChatClient(
        http: rx.http,
        chatTokenProvider: tokens,
        logger: logger,
        foreground: foreground,
        clock: clock,
        timings: timings,
        now: now
    )
}
