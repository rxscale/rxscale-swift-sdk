import Foundation

/// The HTTP stack every SDK module shares: base URL, SDK headers, tokens, retries and error
/// mapping. Each call returns a `2xx` response or throws an `RxError`.
///
/// - Only idempotent requests are retried (GET, HEAD, PUT, DELETE, and POST with an
///   `Idempotency-Key` header): after an I/O failure, `502`, `503` or `504`, at most twice,
///   waiting 0.5 s and then 1 s. Timeouts and `429` are not retried.
/// - A `401` on a request with a token invalidates the token and retries once with a fresh one.
/// - A `404` on a request that carries the booking token does the same, once, without waiting,
///   including a POST that has no `Idempotency-Key`. The same request is sent again, so a key it
///   already carries is reused. A second `404` is the result. A `404` on any other request is not
///   retried.
/// - Redirects are not followed; a `3xx` is `RxError.server(status:)` with that status.
/// - A token provider that throws, or returns a token an HTTP header cannot carry, is
///   `RxError.tokenProvider(underlying:)`; the request is not sent with that token.
/// - Cancelling the calling task throws `CancellationError`.
@_spi(RxScaleInternal)
public final class RxHttpClient: @unchecked Sendable {
    static let maxRetries = 2
    static let firstBackoff: TimeInterval = 0.5
    private static let retryableStatuses: Set<Int> = [502, 503, 504]
    private static let idempotentMethods: Set<String> = ["GET", "HEAD", "PUT", "DELETE"]
    private static let bodyMethods: Set<String> = ["POST", "PUT", "PATCH"]

    let session: URLSession
    private let baseURL: URL
    private let redirects: RxRedirectBlocker
    private let clientInfo: RxClientInfo
    private let logger: RxLogger?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let userAgent: String
    private let sdkHeader: String
    private let requestTimeout: TimeInterval

    /// The wait before a retry: `Task.sleep`. Tests pass another one.
    static let backoffSleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    init(
        baseURL: URL,
        configuration: URLSessionConfiguration,
        sdkVersion: String,
        clientInfo: RxClientInfo,
        logger: RxLogger?,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RxHttpClient.backoffSleep
    ) {
        let redirects = RxRedirectBlocker()
        self.baseURL = baseURL
        self.redirects = redirects
        self.session = URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
        self.clientInfo = clientInfo
        self.logger = logger
        self.sleep = sleep
        self.userAgent = RxScaleCore.userAgent(sdkVersion: sdkVersion, info: clientInfo)
        self.sdkHeader = RxScaleCore.sdkHeader(sdkVersion: sdkVersion)
        self.requestTimeout = configuration.timeoutIntervalForRequest
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Ephemeral (nothing is cached or stored on disk), no cookies, 30 s without data is a timeout.
    static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// The wait before retry number `retry` (1-based): 0.5 s, then 1 s.
    static func backoff(retry: Int) -> TimeInterval {
        firstBackoff * pow(2, Double(retry - 1))
    }

    static func isIdempotent(method: String, headers: [String: String]) -> Bool {
        if idempotentMethods.contains(method) {
            return true
        }
        guard method == "POST" else {
            return false
        }
        return headers.contains { name, value in
            name.caseInsensitiveCompare("Idempotency-Key") == .orderedSame
                && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func send(_ request: RxRequest) async throws -> RxResponse {
        let method = request.method.uppercased()
        let idempotent = Self.isIdempotent(method: method, headers: request.headers)
        var tokenHeader: (name: String, scheme: String?)?
        var tokens: RxTokenCache?
        if case let .token(headerName, scheme, cache) = request.auth {
            tokenHeader = (headerName, scheme)
            tokens = cache
        }
        var retries = 0
        var refreshedToken = false
        while true {
            try Task.checkCancellation()
            var token: String?
            if let tokens = tokens {
                token = try await self.token(from: tokens, method: method)
            }
            let urlRequest = build(request, method: method, tokenHeader: tokenHeader, token: token)
            switch await perform(urlRequest) {
            case .failure(let error):
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if (error as? URLError)?.code == .timedOut {
                    emit("http_error", .warning, method: method, status: "timeout", error: "timeout")
                    throw RxError.timeout
                }
                if idempotent && retries < Self.maxRetries {
                    retries += 1
                    emit("http_retry", .info, method: method, status: "io_error", attempt: retries)
                    try await self.sleep(Self.backoff(retry: retries))
                    continue
                }
                emit("http_error", .warning, method: method, status: "io_error", error: "network")
                // The path template only: a value in the path (a uid, a room name) or in the query
                // string stays out of the error.
                throw RxError.network(underlying: networkFailure(error, method: method, request: request))
            case .response(let data, let response):
                let status = response.statusCode
                if (200...299).contains(status) {
                    return RxResponse(status: status, headers: lowercasedHeaders(response), body: data)
                }
                let rejectedBookingToken = status == 404 && tokenHeader?.name == RxScale.bookingTokenHeader
                if (status == 401 || rejectedBookingToken), let tokens = tokens, let token = token, !refreshedToken {
                    refreshedToken = true
                    await tokens.invalidate(token)
                    emit("http_retry", .info, method: method, status: String(status), attempt: 1)
                    continue
                }
                if Self.retryableStatuses.contains(status) && idempotent && retries < Self.maxRetries {
                    retries += 1
                    emit("http_retry", .info, method: method, status: String(status), attempt: retries)
                    try await self.sleep(Self.backoff(retry: retries))
                    continue
                }
                let error = mapHttpError(
                    status: status,
                    retryAfterHeader: response.value(forHTTPHeaderField: "Retry-After"),
                    body: data
                )
                emit("http_error", .warning, method: method, status: String(status), error: error.caseName)
                throw error
            }
        }
    }

    /// The current token of `tokens`. A failure of the provider is `RxError.tokenProvider`, also a
    /// `CancellationError` while the calling task is not cancelled (the provider gave up by
    /// itself), and is logged as `http_error` like every other failed request. A token an HTTP
    /// header cannot carry is dropped from the cache and refused without its text. The caller's
    /// own cancellation is neither: it throws `CancellationError` and logs nothing.
    private func token(from tokens: RxTokenCache, method: String) async throws -> String {
        let token: String
        do {
            token = try await tokens.token()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw tokenProviderFailure(error, method: method)
        }
        guard isHeaderValue(token) else {
            await tokens.invalidate(token)
            throw tokenProviderFailure(UnusableTokenError(), method: method)
        }
        return token
    }

    /// The provider's failure as `RxError.tokenProvider`, logged without its text: the provider's
    /// error is the app's own.
    private func tokenProviderFailure(_ error: Error, method: String) -> RxError {
        emit("http_error", .warning, method: method, status: "token_provider", error: "tokenProvider")
        return RxError.tokenProvider(underlying: error)
    }

    /// `error` as the `underlying` of `RxError.network`: a `URLError` with the same code whose failing
    /// URL is the request's path template on the base URL, without the values of the path and
    /// without the query, and the method and the template for `RxError`'s description. Nothing else
    /// of the platform's error is kept: its details can hold the full URL.
    func networkFailure(_ error: Error, method: String, request: RxRequest) -> URLError {
        var userInfo: [String: Any] = [RxError.failedRequestKey: "\(method) \(request.path)"]
        if var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
            components.percentEncodedPath = Self.encodedPath(base: components.percentEncodedPath, request: request, filled: false)
            components.percentEncodedQuery = nil
            components.fragment = nil
            components.user = nil
            components.password = nil
            if let template = components.url {
                userInfo[NSURLErrorFailingURLErrorKey] = template
                userInfo[NSURLErrorFailingURLStringErrorKey] = template.absoluteString
            }
        }
        return URLError((error as? URLError)?.code ?? .unknown, userInfo: userInfo)
    }

    /// The percent-encoded path of `request` after the base URL's path `base`. Each `{name}` segment
    /// is `pathArguments[name]` as one encoded segment when `filled`, and the encoded placeholder
    /// otherwise; every other segment is encoded as it is.
    static func encodedPath(base: String, request: RxRequest, filled: Bool) -> String {
        var basePath = base
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        var path = Substring(request.path)
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map { segment -> String in
            if filled, let name = pathPlaceholder(segment), let value = request.pathArguments[name] {
                return pathSegmentEncoded(value)
            }
            return pathSegmentEncoded(String(segment))
        }
        return basePath + "/" + segments.joined(separator: "/")
    }

    private enum Attempt {
        case response(Data, HTTPURLResponse)
        case failure(Error)
    }

    private func perform(_ request: URLRequest) async -> Attempt {
        do {
            let (data, response) = try await session.data(for: request, delegate: redirects)
            guard let http = response as? HTTPURLResponse else {
                return .failure(URLError(.badServerResponse))
            }
            return .response(data, http)
        } catch {
            return .failure(error)
        }
    }

    /// A new `URLRequest` for every attempt, with the body as `Data`, so a retry sends it again.
    func build(
        _ request: RxRequest,
        method: String,
        tokenHeader: (name: String, scheme: String?)?,
        token: String?
    ) -> URLRequest {
        var urlRequest = URLRequest(
            url: url(for: request),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: request.timeout ?? requestTimeout
        )
        urlRequest.httpMethod = method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if let body = request.body {
            urlRequest.httpBody = body.data
            urlRequest.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        } else if Self.bodyMethods.contains(method) {
            urlRequest.httpBody = Data()
        }
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue(headerSafe(clientInfo.languageTag), forHTTPHeaderField: "Accept-Language")
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.setValue(sdkHeader, forHTTPHeaderField: "X-RxScale-SDK")
        if let tokenHeader = tokenHeader, let token = token {
            let value = tokenHeader.scheme.map { "\($0) \(token)" } ?? token
            urlRequest.setValue(value, forHTTPHeaderField: tokenHeader.name)
        }
        return urlRequest
    }

    private func url(for request: RxRequest) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            preconditionFailure("the environment's base URL is not a valid URL")
        }
        components.percentEncodedPath = Self.encodedPath(base: components.percentEncodedPath, request: request, filled: true)
        if !request.query.isEmpty {
            components.percentEncodedQueryItems = request.query.keys.sorted().map { name in
                URLQueryItem(name: queryEncoded(name), value: queryEncoded(request.query[name] ?? ""))
            }
        }
        guard let url = components.url else {
            preconditionFailure("the request path does not form a valid URL")
        }
        return url
    }

    private func lowercasedHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            let key = (name.base as? String) ?? String(describing: name)
            headers[key.lowercased()] = (value as? String) ?? String(describing: value)
        }
        return headers
    }

    private func emit(
        _ name: String,
        _ level: RxLogLevel,
        method: String,
        status: String,
        error: String? = nil,
        attempt: Int? = nil
    ) {
        guard let logger = logger else {
            return
        }
        var attributes = ["method": method, "status": status]
        if let error = error {
            attributes["error"] = error
        }
        if let attempt = attempt {
            attributes["attempt"] = String(attempt)
        }
        logger.log(RxLogEvent(name: name, level: level, attributes: attributes))
    }
}

/// Whether an HTTP header can carry `text` as it is: tab and printable ASCII only, as the header
/// rules of the platforms' HTTP stacks allow.
func isHeaderValue(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy { scalar in
        scalar.value == 0x09 || (0x20...0x7E).contains(scalar.value)
    }
}

/// The token provider returned a token that an HTTP header cannot carry. It holds no part of the
/// token.
struct UnusableTokenError: Error, LocalizedError {
    var errorDescription: String? {
        "The token contains a character that an HTTP header cannot carry"
    }
}

/// What a path segment carries as it is: the characters of a URL path, except `/`. Everything else
/// is percent-encoded, so one argument stays one segment.
private let pathSegmentAllowed: CharacterSet = {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/")
    return allowed
}()

private func pathSegmentEncoded(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? ""
}

/// RFC 3986 unreserved characters, ASCII only; everything else is percent-encoded.
private let queryAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

private func queryEncoded(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? ""
}

/// Refuses every redirect. The API never redirects; following one would send the token headers
/// to the target, possibly another host or plain http. The `3xx` response becomes the result.
final class RxRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
