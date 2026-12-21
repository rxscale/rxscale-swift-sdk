import Foundation

/// What a video call needs to start: the room, the patient's token for it, and the video server.
///
/// Its `description`, `debugDescription` and mirror leave out `roomName` and `token`: each of them
/// opens the consultation room on the video server, so printing or logging a payload must not log
/// the patient's access to the room.
public struct JoinPayload: Equatable, Hashable, Sendable {
    /// The video room.
    public var roomName: String

    /// The patient's token for the room; it expires at `expiresAt`.
    public var token: String

    /// When `token` expires.
    public var expiresAt: Date

    /// The video server, e.g. `https://meet.example.com`.
    public var serverURL: URL

    /// The room's title for the patient, or `nil` when it could not be loaded.
    public var displayTitle: String?

    public init(roomName: String, token: String, expiresAt: Date, serverURL: URL, displayTitle: String?) {
        self.roomName = roomName
        self.token = token
        self.expiresAt = expiresAt
        self.serverURL = serverURL
        self.displayTitle = displayTitle
    }
}

extension JoinPayload: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let title = displayTitle.map { String(reflecting: $0) } ?? "nil"
        return "JoinPayload(roomName: <redacted>, token: <redacted>, "
            + "expiresAt: \(expiresAt), serverURL: \(serverURL.absoluteString), displayTitle: \(title))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "roomName": "<redacted>",
                "token": "<redacted>",
                "expiresAt": expiresAt,
                "serverURL": serverURL,
                "displayTitle": displayTitle as Any,
            ],
            displayStyle: .struct
        )
    }
}

/// Completes a join token into a `JoinPayload`: finds the video server and the room's title.
///
/// The video server comes from `GET /v1/patient/sdk-config`, read again for every join, and must
/// be the host the token was issued for (its `sub` claim). When the two differ the configuration is
/// read once more; when they still differ the token's host is used and `video_host_mismatch` is
/// logged. When the configuration cannot be read, the token's host is used.
///
/// Each request for the configuration and for the title gives up after 5 s without an answer
/// (per attempt; a mismatch reads the configuration twice, and failures the HTTP stack retries are
/// retried). A timeout is not retried and gives the token's host or a `nil` title.
@_spi(RxScaleInternal)
public final class RxJoinPayloads: Sendable {
    static let configReads = 2

    /// The wait of each attempt of the two reads that a join can do without, in seconds.
    static let softReadTimeout: TimeInterval = 5

    private let http: RxHttpClient
    private let logger: RxLogger?

    public init(http: RxHttpClient, logger: RxLogger?) {
        self.http = http
        self.logger = logger
    }

    /// The payload for `token`, or `nil` when the token names no usable video host. Configuration
    /// and title failures never fail it; it throws only `CancellationError`, when the calling task
    /// is cancelled.
    public func resolve(roomName: String, token: String, expiresAt: Date) async throws -> JoinPayload? {
        guard let host = jwtVideoHost(token), let tokenServer = URL(string: "https://" + host) else {
            return nil
        }
        async let pendingTitle = self.displayTitle(roomName: roomName)
        let server = try await serverURL(tokenHost: host, tokenServer: tokenServer)
        let title = try await pendingTitle
        return JoinPayload(roomName: roomName, token: token, expiresAt: expiresAt, serverURL: server, displayTitle: title)
    }

    /// The configuration request; it needs no token.
    static func configRequest() -> RxRequest {
        RxRequest(method: "GET", path: "/v1/patient/sdk-config", timeout: softReadTimeout)
    }

    /// The title request of `roomName`, a path segment; it needs no token. The room is an argument,
    /// so an error names `{room}`, never the room.
    static func titleRequest(roomName: String) -> RxRequest {
        RxRequest(
            method: "GET",
            path: "/v1/patient/meeting-rooms/{room}/display-title",
            pathArguments: ["room": roomName],
            timeout: softReadTimeout
        )
    }

    private func serverURL(tokenHost: String, tokenServer: URL) async throws -> URL {
        var mismatched = false
        for _ in 0..<Self.configReads {
            guard let configured = try await configuredAuthority() else {
                return fallback(tokenServer, mismatched: mismatched)
            }
            if configured.lowercased() == tokenHost.lowercased(), let url = URL(string: "https://" + configured) {
                return url
            }
            mismatched = true
        }
        return fallback(tokenServer, mismatched: mismatched)
    }

    /// The token's host; logged when the configuration named another one and none that matched.
    private func fallback(_ tokenServer: URL, mismatched: Bool) -> URL {
        if mismatched {
            // Neither host goes into the event: they would tell which deployment the patient uses.
            logger?.log(RxLogEvent(name: "video_host_mismatch", level: .warning))
        }
        return tokenServer
    }

    private func configuredAuthority() async throws -> String? {
        let config: SdkConfig
        do {
            config = try await http.send(Self.configRequest()).decode(SdkConfig.self)
        } catch is RxError {
            return nil
        }
        guard let video = config.video, video.provider == "jitsi", let url = video.serverURL else {
            return nil
        }
        return serverURLAuthority(url)
    }

    private func displayTitle(roomName: String) async throws -> String? {
        guard isPathSegment(roomName) else {
            return nil
        }
        do {
            return try await http.send(Self.titleRequest(roomName: roomName)).decode(DisplayTitle.self).displayTitle
        } catch is RxError {
            return nil
        }
    }
}

private struct SdkConfig: Decodable {
    struct Video: Decodable {
        let provider: String?
        let serverURL: String?

        enum CodingKeys: String, CodingKey {
            case provider
            case serverURL = "server_url"
        }
    }

    let video: Video?
}

private struct DisplayTitle: Decodable {
    let displayTitle: String?

    enum CodingKeys: String, CodingKey {
        case displayTitle = "display_title"
    }
}

/// The video host of a join token: its `sub` claim, a host with an optional port; `nil` otherwise.
func jwtVideoHost(_ token: String) -> String? {
    guard let sub = jwtClaims(token)?["sub"] as? String, isAuthority(sub) else {
        return nil
    }
    return sub
}

/// The host and port of an `https` server URL without a path (`https://<host>[:<port>][/]`, the
/// scheme in any case); `nil` for any other URL.
func serverURLAuthority(_ url: String) -> String? {
    let scheme = "https://"
    guard url.utf8.count > scheme.utf8.count, String(url.prefix(scheme.count)).lowercased() == scheme else {
        return nil
    }
    var authority = String(url.dropFirst(scheme.count))
    if authority.hasSuffix("/") {
        authority.removeLast()
    }
    return isAuthority(authority) ? authority : nil
}

/// `<host>` or `<host>:<port>`: the host one or more of `A-Z a-z 0-9 . -`, the port 1 to 5 digits.
func isAuthority(_ text: String) -> Bool {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2 else {
        return false
    }
    let host = parts[0].unicodeScalars
    guard !host.isEmpty, host.allSatisfy(isHostScalar) else {
        return false
    }
    if parts.count == 2 {
        let port = parts[1].unicodeScalars
        guard port.count >= 1, port.count <= 5, port.allSatisfy(isDigitScalar) else {
            return false
        }
    }
    return true
}

private func isDigitScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value >= 0x30 && scalar.value <= 0x39
}

private func isHostScalar(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    return isDigitScalar(scalar)
        || (value >= 0x41 && value <= 0x5A)
        || (value >= 0x61 && value <= 0x7A)
        || value == 0x2E
        || value == 0x2D
}

/// Whether `value` can be sent as one path segment: not empty and not `.` or `..`, which an HTTP
/// stack or a server can drop or resolve against the segment before it, and no `/` or `\`, which the
/// SDK encodes but a server can decode into a separator before it routes.
@_spi(RxScaleInternal)
public func isPathSegment(_ value: String) -> Bool {
    !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\")
}
