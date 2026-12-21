import Foundation

/// One API request. `path` is relative to the environment's base URL, e.g. `/v1/patient/...`, and
/// is a template: a segment `{name}` is filled with `pathArguments[name]`, sent as one encoded path
/// segment, which must pass `isPathSegment`. Errors name the path as written here, with its
/// placeholders, so a value in the path (a uid, a room name) never reaches an error: pass every
/// value as an argument.
@_spi(RxScaleInternal)
public struct RxRequest: Sendable {
    public var method: String
    public let path: String

    /// The value of each placeholder of `path`, by name; exactly the placeholders, checked at init.
    public let pathArguments: [String: String]
    public var query: [String: String]
    public var headers: [String: String]
    public var body: RxRequestBody?
    public var auth: RxAuth

    /// How long each attempt may wait without data, in seconds (`URLRequest.timeoutInterval`);
    /// the session's timeout when `nil`. A timeout is `RxError.timeout` and is not retried. It is
    /// positive and finite: the initializer checks it, and it cannot change after that.
    public let timeout: TimeInterval?

    public init(
        method: String,
        path: String,
        pathArguments: [String: String] = [:],
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: RxRequestBody? = nil,
        auth: RxAuth = .none,
        timeout: TimeInterval? = nil
    ) {
        precondition(
            Set(pathArguments.keys) == pathPlaceholders(path),
            "RxRequest.pathArguments must name exactly the placeholders of \(path)"
        )
        let argumentProblem = pathArgumentProblem(pathArguments)
        precondition(argumentProblem == nil, argumentProblem ?? "")
        self.method = method
        self.path = path
        self.pathArguments = pathArguments
        self.query = query
        self.headers = headers
        self.body = body
        self.auth = auth
        precondition(timeout.map { $0 > 0 && $0.isFinite } ?? true, "RxRequest.timeout must be positive and finite")
        self.timeout = timeout
    }
}

/// The placeholder of a path segment such as `{uid}`: its name, or `nil` for a literal segment. A
/// name is an ASCII letter followed by ASCII letters, digits or `_`.
func pathPlaceholder(_ segment: Substring) -> String? {
    guard segment.count > 2, segment.hasPrefix("{"), segment.hasSuffix("}") else {
        return nil
    }
    let name = segment.dropFirst().dropLast()
    guard let first = name.unicodeScalars.first, isASCIILetter(first) else {
        return nil
    }
    let valid = name.unicodeScalars.allSatisfy { scalar in
        isASCIILetter(scalar) || (scalar.value >= 0x30 && scalar.value <= 0x39) || scalar == "_"
    }
    return valid ? String(name) : nil
}

/// Why `arguments` cannot fill a path template, or `nil`: a value that is not one path segment
/// (`isPathSegment`). The message names the placeholder, never the value: a value can be a
/// credential, such as a room name.
func pathArgumentProblem(_ arguments: [String: String]) -> String? {
    let names = arguments.filter { !isPathSegment($0.value) }.keys.sorted()
    guard !names.isEmpty else {
        return nil
    }
    return "RxRequest.pathArguments[\(names.joined(separator: ", "))] is not one path segment"
}

/// The names of the placeholders of a path template.
func pathPlaceholders(_ path: String) -> Set<String> {
    Set(path.split(separator: "/").compactMap(pathPlaceholder))
}

private func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
}

@_spi(RxScaleInternal)
public struct RxRequestBody: Sendable {
    public var data: Data
    public var contentType: String

    public init(data: Data, contentType: String) {
        self.data = data
        self.contentType = contentType
    }

    public static func json(_ text: String) -> RxRequestBody {
        RxRequestBody(data: Data(text.utf8), contentType: "application/json")
    }
}

/// A successful (`2xx`) response. Header names are lower case.
@_spi(RxScaleInternal)
public struct RxResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public func bodyText() -> String {
        String(decoding: body, as: UTF8.self)
    }

    /// The body decoded as JSON. Unknown fields are ignored. A body that does not have the shape of
    /// `type` is the server's failure: `RxError.server(status:)` with this response's status.
    public func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: body)
        } catch {
            throw RxError.server(status: status)
        }
    }
}

/// How a request authenticates.
@_spi(RxScaleInternal)
public enum RxAuth: Sendable {
    case none

    /// A token from `tokens` sent in `headerName`, prefixed with `scheme` and a space when set
    /// (`Authorization: Bearer <token>`).
    case token(headerName: String, scheme: String?, tokens: RxTokenCache)
}
