import Foundation
@_spi(RxScaleInternal) import RxScaleCore

extension RxScale {
    /// The chat client of this `RxScale`: one instance per `RxScale`.
    public var chat: ChatClient {
        client(ChatClient.self) { rx in
            ChatClient(
                http: rx.http,
                chatTokenProvider: rx.configuration.chatTokenProvider,
                logger: rx.configuration.logger,
                foreground: .shared,
                clock: .continuous
            )
        }
    }
}

/// The chat between the patient and their doctor, one conversation at a time. Every call throws an
/// `RxError` when it fails, and `CancellationError` when the calling task is cancelled.
///
/// The SDK gets into a conversation with an invite from your
/// `RxScaleConfiguration.chatTokenProvider`, which your backend fetches from the RxScale Management
/// API. It redeems the invite for a session, which it keeps in memory only. Before the session runs
/// out, or when the API refuses it, the SDK asks your provider for a new invite. An invite works
/// once: give the SDK a new one on every call.
///
/// A conversation uid that cannot be sent in a URL path names no conversation: every call fails
/// with `RxError.notFound` without asking your provider. Without a chat token provider, every call
/// stops with a precondition failure before it sends anything.
public final class ChatClient: @unchecked Sendable {
    private static let redeemPath = "/v1/patient/chat/token/redeem"
    private static let conversationsPath = "/v1/patient/chat/conversations"

    /// The code of the API's `401` for a session it does not take (expired, revoked, or for another
    /// conversation).
    static let sessionRefused = "invalid_token"

    private let http: RxHttpClient
    private let chatTokenProvider: (@Sendable (_ conversationUid: String) async throws -> String)?
    private let logger: RxLogger?

    /// Whether the app is in the foreground: nothing is read in the background.
    let foreground: ChatForeground

    /// The clock of the intervals, which goes on while the device sleeps (`ChatClock.continuous`
    /// for the app's own client).
    let clock: ChatClock
    let timings: ChatTimings

    /// The time a message written on this device is dated with until the API accepted it.
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var conversations: [String: ChatConversation] = [:]

    init(
        http: RxHttpClient,
        chatTokenProvider: (@Sendable (_ conversationUid: String) async throws -> String)?,
        logger: RxLogger?,
        foreground: ChatForeground,
        clock: ChatClock,
        timings: ChatTimings = ChatTimings(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.chatTokenProvider = chatTokenProvider
        self.logger = logger
        self.foreground = foreground
        self.clock = clock
        self.timings = timings
        self.now = now
    }

    /// Opens the conversation `conversationUid` and returns its session. It asks your chat token
    /// provider for an invite and redeems it, unless a session that is still valid for more than 30
    /// seconds is open already. The other calls open the conversation themselves; call this to learn
    /// early whether the patient can get in.
    ///
    /// When the API refuses an invite (expired, used before, or for another conversation), the SDK
    /// asks your provider for one more; when that is refused too, this fails with
    /// `RxError.unauthorized`. The API refuses the invites of an organisation without chat the same
    /// way, without saying why: that is `RxError.unauthorized` too. A failure of your provider is
    /// `RxError.tokenProvider`.
    public func open(_ conversationUid: String) async throws -> ChatSession {
        let conversation = try self.conversation(conversationUid)
        let token = try await conversation.sessions.token()
        guard let expiresAt = jwtExpiresAt(token) else {
            throw RxError.server(status: 200)
        }
        return ChatSession(conversationUid: conversationUid, expiresAt: expiresAt)
    }

    /// The messages of `conversationUid`, oldest first, with the ones this device has not sent yet
    /// (`.sending`, `.failed`) at the end. It starts with the latest 100 messages and then reads
    /// every 4 seconds what came after the newest one while the app is in the foreground. Every 15
    /// seconds it reads the latest 100 again, so a message deleted meanwhile turns into its
    /// placeholder. Nothing is read while the app is in the background; back in the foreground it
    /// reads at once (on a clock that goes on while the device sleeps). Older history is not read.
    ///
    /// Reading starts when you start iterating the stream, not when you call `messages(_:)`, and
    /// the stream is for one reader. A reader that falls behind gets the newest list, not a
    /// backlog. Streams of one conversation share these reads, which stop when the last stream
    /// ends: end the iteration or cancel its task. The messages stay in memory, so a new stream
    /// starts with them.
    ///
    /// A read that fails with `RxError.network`, `.timeout`, `.rateLimited` or `.server` is
    /// skipped, and so is the API's fixed `400 {"error": "Bad request"}`, which it answers for some
    /// failures of its own: a read's inputs cannot be wrong. After a failed read the next one
    /// follows 4 seconds later, then twice as long after each further failure in a row (8, 16, 32
    /// seconds), at most 60 seconds; a read that works and the return to the foreground go back to
    /// 4 seconds. Any other error finishes the stream by throwing that error: another
    /// `.validation`, an answer the SDK cannot read (`.server` with a `2xx` status), and
    /// `RxError.featureUnavailable` with `chat` when chat is switched off for the organisation
    /// while the conversation is open.
    public func messages(_ conversationUid: String) -> AsyncThrowingStream<[ChatMessage], Error> {
        requireProvider()
        let reader = ChatFirstRead<[ChatMessage]> { [self] in
            AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let snapshots = self.snapshots(conversationUid)
                let task = Task {
                    var last: [ChatMessage]?
                    for await snapshot in snapshots {
                        if let failure = snapshot.failure {
                            continuation.finish(throwing: failure)
                            return
                        }
                        if let messages = snapshot.messages, messages != last {
                            last = messages
                            continuation.yield(messages)
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }

    /// Sends `text` to the doctor, without the white space around it, and returns the sent message.
    /// The message is in `messages(_:)` at once, as `.sending`. When the send fails, it stays there
    /// as `.failed` until `retry(_:message:)` sends it again; the SDK does not send it again by
    /// itself. A send whose task is cancelled ends as `.failed` too.
    ///
    /// Each message gets an id of its own (`ChatMessage.clientMessageUuid`), which the request
    /// repeats after a network failure or a `502`, `503` or `504`, and `retry(_:message:)` sends
    /// again: the API takes a message once, however often it arrives, and answers a repeat with the
    /// same message. A text that is empty after trimming or longer than 8192 characters (Unicode
    /// scalars) is refused with `RxError.validation` on the field `body`, without a request.
    public func send(_ conversationUid: String, text: String) async throws -> ChatMessage {
        let conversation = try self.conversation(conversationUid)
        let body = try messageBody(text)
        let message = ChatMessage(
            uid: nil,
            sequenceNumber: nil,
            sender: .patient,
            body: body,
            isDeleted: false,
            createdAt: now(),
            clientMessageUuid: UUID().uuidString.lowercased(),
            delivery: .sending
        )
        conversation.addPending(message)
        return try await deliver(message, in: conversation)
    }

    /// Sends again a `message` of `conversationUid` whose send failed (`.failed`, from
    /// `messages(_:)`), with its own `ChatMessage.clientMessageUuid`, and returns the sent message.
    /// When the first send had reached the API after all, the API answers with that message, and
    /// the conversation does not get it twice. Until then such a message shows twice in
    /// `messages(_:)`: as sent, read from the conversation, and as failed, because the
    /// conversation's messages do not carry the id this device gave it.
    ///
    /// A message that is not a failed message of this conversation (one being sent again already,
    /// for example) is refused with `RxError.validation` without a request.
    public func retry(_ conversationUid: String, message: ChatMessage) async throws -> ChatMessage {
        let conversation = try self.conversation(conversationUid)
        guard let uuid = message.clientMessageUuid, let sending = conversation.resend(uuid) else {
            throw RxError.validation(
                fields: [:],
                messages: ["Only a message of this conversation whose send failed can be sent again"]
            )
        }
        return try await deliver(sending, in: conversation)
    }

    /// Tells the doctor that the patient has read `conversationUid` up to the message with sequence
    /// number `upTo`. The marker never moves backwards: a number at or below the last one the API
    /// accepted from this device sends nothing, and so does one below 1. Calls for one conversation
    /// are sent one at a time; a call that failed does not move the marker.
    public func markRead(_ conversationUid: String, upTo: Int) async throws {
        let conversation = try self.conversation(conversationUid)
        guard upTo >= 1 else {
            return
        }
        try await conversation.withReadMarker { marked in
            if let marked = marked, upTo <= marked {
                return nil
            }
            let body = try jsonBody(ReadBody(upToSequence: upTo))
            _ = try await self.authorized(conversation) { bearer in
                self.conversationRequest("POST", "/read", conversation, bearer: bearer, body: body)
            }
            return upTo
        }
    }

    /// Tells the doctor that the patient is typing in `conversationUid`; call it as the patient
    /// types. The doctor sees it for a few seconds after each call. At most one call in 4 seconds is
    /// sent; the others return at once. A call that failed does not count.
    public func typing(_ conversationUid: String) async throws {
        let conversation = try self.conversation(conversationUid)
        guard let claim = conversation.claimTyping(throttle: timings.typingThrottle, now: clock.now()) else {
            return
        }
        do {
            _ = try await authorized(conversation) { bearer in
                self.conversationRequest("POST", "/typing", conversation, bearer: bearer)
            }
        } catch {
            conversation.releaseTyping(claim)
            throw error
        }
    }

    /// Whether the doctor is typing in `conversationUid`, read at once and then as often as the API
    /// asks (every 1.5 seconds while the doctor types, every 5 seconds otherwise) while the app is in
    /// the foreground; nothing is read in the background, and back in the foreground it reads at
    /// once. Each value differs from the one before.
    ///
    /// Reading starts when you start iterating the stream, which is for one reader; ending the
    /// iteration, or cancelling its task, stops the reads. A read that fails with `RxError.network`,
    /// `.timeout`, `.rateLimited`, `.server` or the API's fixed `400 "Bad request"` is skipped, as
    /// for `messages(_:)`. After a failed read the next one follows after the last interval but at
    /// least 5 seconds later, then twice as long after each further failure in a row, at most 60
    /// seconds; a read that works and the return to the foreground end that. Any other error
    /// finishes the stream by throwing that error.
    public func typingStatus(_ conversationUid: String) -> AsyncThrowingStream<Bool, Error> {
        requireProvider()
        let reader = ChatFirstRead<Bool> { [self] in
            AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                let task = Task {
                    do {
                        let conversation = try self.conversation(conversationUid)
                        await self.foreground.start()
                        var last: Bool?
                        try await pollTyping(
                            foreground: self.foreground,
                            clock: self.clock,
                            maxBackoff: self.timings.maxBackoff,
                            emit: { typing in
                                if typing != last {
                                    last = typing
                                    continuation.yield(typing)
                                }
                            },
                            fetch: {
                                let response = try await self.authorized(conversation) { bearer in
                                    self.conversationRequest("GET", "/typing", conversation, bearer: bearer)
                                }
                                return try response.decode(TypingWire.self)
                            }
                        )
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }

    /// The messages of `conversationUid` this device has not sent yet, sending or failed.
    func pendingMessages(_ conversationUid: String) -> [ChatMessage] {
        (try? conversation(conversationUid).pending()) ?? []
    }

    /// `messages(_:)` with the reads' failures that can pass and the failure that ended them, for
    /// the chat screen: it shows them instead of ending. The consumer is attached at once, when the
    /// stream is made. After a failure that ended the reads, a new stream starts them over, unless
    /// `restart` is `false`: the screen, shown again, then shows the failure again without asking
    /// your provider. A conversation uid that cannot be sent gives one snapshot with
    /// `RxError.notFound`.
    func snapshots(_ conversationUid: String, restart: Bool = true) -> AsyncStream<ChatSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let conversation: ChatConversation
            do {
                conversation = try self.conversation(conversationUid)
            } catch {
                let failure = (error as? RxError) ?? RxError.notFound
                continuation.yield(ChatSnapshot(messages: nil, failure: failure, failureNumber: 1, answered: true))
                continuation.finish()
                return
            }
            let id = conversation.attach(
                restart: restart,
                start: { generation in
                    Task {
                        await self.runSync(conversation, generation: generation)
                    }
                },
                subscriber: { snapshot in
                    continuation.yield(snapshot)
                }
            )
            continuation.onTermination = { _ in
                conversation.detach(id)
            }
        }
    }

    /// Reads `conversationUid` at once when its reads wait for the next one.
    func refresh(_ conversationUid: String) {
        (try? conversation(conversationUid))?.wakes.wake()
    }

    private func runSync(_ conversation: ChatConversation, generation: Int) async {
        do {
            await foreground.start()
            try await syncMessages(
                foreground: foreground,
                wakes: conversation.wakes,
                clock: clock,
                timings: timings,
                newest: { conversation.newestRead() },
                readWindow: { try await self.readMessages(conversation, after: nil) },
                readAfter: { after in try await self.readMessages(conversation, after: after) },
                emit: { event in conversation.apply(event, generation: generation) }
            )
        } catch let error as RxError {
            conversation.fail(error, generation: generation)
        } catch is CancellationError {
            // The last consumer stopped, or the reads started over.
        } catch {
            // Nothing the reads meet may leave them half-done: anything else ends them as an answer
            // the SDK cannot use. The type of the error only, never its text.
            log("chat_sync_failed", .error, ["error": String(describing: type(of: error))])
            conversation.fail(.server(status: 200), generation: generation)
        }
    }

    private func readMessages(_ conversation: ChatConversation, after: Int?) async throws -> [ChatMessage] {
        var query = ["limit": String(chatPageSize)]
        if let after = after {
            query["after_sequence"] = String(after)
        }
        let response = try await authorized(conversation) { bearer in
            self.conversationRequest("GET", "/messages", conversation, bearer: bearer, query: query)
        }
        return try response.decode([MessageWire].self).map { $0.model() }
    }

    private func deliver(_ message: ChatMessage, in conversation: ChatConversation) async throws -> ChatMessage {
        guard let uuid = message.clientMessageUuid else {
            preconditionFailure("a message this device sends has its client uuid")
        }
        var accepted = message
        do {
            let body = try jsonBody(SendBody(clientMessageUuid: uuid, body: message.body))
            let response = try await authorized(conversation) { bearer in
                self.conversationRequest(
                    "POST",
                    "/messages",
                    conversation,
                    bearer: bearer,
                    // The API takes a message once per client_message_uuid, so the request is safe to
                    // repeat: the HTTP stack repeats a POST with this header.
                    headers: ["Idempotency-Key": uuid],
                    body: body
                )
            }
            let wire = try response.decode(AcceptedWire.self)
            guard wire.clientMessageUuid == uuid else {
                throw RxError.server(status: response.status)
            }
            accepted.uid = wire.uid
            accepted.sequenceNumber = wire.sequenceNumber
            accepted.createdAt = Date(timeIntervalSince1970: TimeInterval(wire.createdAt))
            accepted.delivery = .sent
        } catch {
            conversation.markFailed(uuid)
            throw error
        }
        conversation.confirm(uuid, accepted: accepted)
        return accepted
    }

    /// Sends `request` with the conversation's session. On a `401` with the API's code for a
    /// refused session it opens a new session once and sends the request again; a second `401` is
    /// the result.
    private func authorized(_ conversation: ChatConversation, _ request: (String) -> RxRequest) async throws -> RxResponse {
        let session = try await conversation.sessions.token()
        do {
            return try await http.send(request("Bearer " + session))
        } catch RxError.unauthorized(let code) where code == Self.sessionRefused {
            // Only the API's refusal of the session asks for a new one; a 401 or 403 without its
            // code (a proxy's page, for example) would spend an invite for nothing.
            log("chat_session_refused", .info)
            await conversation.sessions.invalidate(session)
        }
        let renewed = try await conversation.sessions.token()
        return try await http.send(request("Bearer " + renewed))
    }

    private func conversationRequest(
        _ method: String,
        _ route: String,
        _ conversation: ChatConversation,
        bearer: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: RxRequestBody? = nil
    ) -> RxRequest {
        var sent = headers
        sent["Authorization"] = bearer
        return RxRequest(
            method: method,
            path: Self.conversationsPath + "/{conversation_uid}" + route,
            pathArguments: ["conversation_uid": conversation.uid],
            query: query,
            headers: sent,
            body: body
        )
    }

    /// Stops before anything is sent when the app configured no chat token provider.
    private func requireProvider() {
        guard chatTokenProvider != nil else {
            preconditionFailure("RxScaleConfiguration.chatTokenProvider is not set; the chat needs it")
        }
    }

    /// The one `ChatConversation` of `conversationUid`. A uid that cannot be one path segment names
    /// no conversation: `notFound`, without asking the provider.
    func conversation(_ conversationUid: String) throws -> ChatConversation {
        guard let provider = chatTokenProvider else {
            preconditionFailure("RxScaleConfiguration.chatTokenProvider is not set; the chat needs it")
        }
        guard isPathSegment(conversationUid) else {
            throw RxError.notFound
        }
        lock.lock()
        defer { lock.unlock() }
        if let existing = conversations[conversationUid] {
            return existing
        }
        // Weak: the conversations live in this client, and a client that is gone asks for nothing.
        let sessions = RxTokenCache { [weak self] in
            guard let client = self else {
                throw CancellationError()
            }
            return try await client.redeem(conversationUid, provider: provider)
        }
        let created = ChatConversation(uid: conversationUid, sessions: sessions)
        conversations[conversationUid] = created
        return created
    }

    /// A session for `conversationUid`: an invite from `provider`, redeemed. A refused invite (a
    /// `validation` answer of the redeem, or a session for another conversation) is followed by one
    /// more; when that one is refused too, the patient cannot get in: `RxError.unauthorized`.
    private func redeem(
        _ conversationUid: String,
        provider: @Sendable (_ conversationUid: String) async throws -> String
    ) async throws -> String {
        for attempt in 1...2 {
            let invite = try await self.invite(conversationUid, provider: provider)
            let body = try jsonBody(RedeemBody(token: invite))
            let response: RxResponse?
            do {
                response = try await http.send(RxRequest(method: "POST", path: Self.redeemPath, body: body))
            } catch let error as RxError {
                guard case .validation = error else {
                    throw error
                }
                response = nil
            }
            if let response = response {
                let redeemed = try response.decode(RedeemedWire.self)
                if redeemed.conversationUid == conversationUid {
                    let token = redeemed.sessionToken
                    // The SDK opens a new session before this one ends, so it must be able to read
                    // when that is; and the session goes into a header.
                    guard jwtExpiresAt(token) != nil, !token.isEmpty, isVisibleASCII(token) else {
                        throw RxError.server(status: response.status)
                    }
                    return token
                }
            }
            log("chat_invite_refused", .warning, ["attempt": String(attempt)])
        }
        throw RxError.unauthorized(code: nil)
    }

    /// An invite from `provider`; its failure is `RxError.tokenProvider`, logged like a failure of
    /// the booking-token provider. The caller's own cancellation stays `CancellationError`.
    private func invite(
        _ conversationUid: String,
        provider: @Sendable (_ conversationUid: String) async throws -> String
    ) async throws -> String {
        do {
            return try await provider(conversationUid)
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            log("http_error", .warning, ["method": "POST", "status": "token_provider", "error": "tokenProvider"])
            throw RxError.tokenProvider(underlying: error)
        }
    }

    private func log(_ name: String, _ level: RxLogLevel, _ attributes: [String: String] = [:]) {
        logger?.log(RxLogEvent(name: name, level: level, attributes: attributes))
    }
}

/// Whether `text` has only visible ASCII characters (`!` to `~`): no space, no control character,
/// no line break, nothing outside ASCII.
private func isVisibleASCII(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
}

/// `body` as JSON with its keys sorted, so that the same body is always the same bytes: without
/// `.sortedKeys`, `JSONEncoder` writes an object's keys in either order from one encoding to the next.
private func jsonBody<Body: Encodable>(_ body: Body) throws -> RxRequestBody {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return RxRequestBody(data: try encoder.encode(body), contentType: "application/json")
}

/// A stream made on the first `next()`, so that its reading starts only then, as a cold stream's
/// does. The stream has one reader, as every `AsyncThrowingStream`: `AsyncThrowingStream(unfolding:)`
/// calls `next()` once at a time for it. The lock keeps the stream made once even if two readers
/// iterate it, which the public streams' docs rule out.
final class ChatFirstRead<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let make: @Sendable () -> AsyncThrowingStream<Element, Error>
    private var iterator: AsyncThrowingStream<Element, Error>.Iterator?

    init(_ make: @escaping @Sendable () -> AsyncThrowingStream<Element, Error>) {
        self.make = make
    }

    func next() async throws -> Element? {
        // The iterator is a reference to the stream's state: a copy reads the same stream.
        var reading = current()
        return try await reading.next()
    }

    /// The stream's iterator, made on the first call.
    private func current() -> AsyncThrowingStream<Element, Error>.Iterator {
        lock.lock()
        defer { lock.unlock() }
        if let existing = iterator {
            return existing
        }
        let made = make().makeAsyncIterator()
        iterator = made
        return made
    }
}
