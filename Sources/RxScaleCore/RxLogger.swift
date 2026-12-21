import Foundation

/// Receives the SDK's events, for example to forward them to your logging.
///
/// ```swift
/// let logger = RxLogger { event in print(event.name, event.attributes) }
/// ```
public struct RxLogger: Sendable {
    private let handler: @Sendable (RxLogEvent) -> Void

    public init(_ handler: @escaping @Sendable (RxLogEvent) -> Void) {
        self.handler = handler
    }

    public func log(_ event: RxLogEvent) {
        handler(event)
    }
}

/// One SDK event: a `name` such as `http_retry`, and `attributes` such as the HTTP method and
/// status. Events never carry request or response bodies, tokens, names or answers.
public struct RxLogEvent: Equatable, Sendable {
    public var name: String
    public var level: RxLogLevel
    public var attributes: [String: String]

    public init(name: String, level: RxLogLevel, attributes: [String: String] = [:]) {
        self.name = name
        self.level = level
        self.attributes = attributes
    }
}

public enum RxLogLevel: String, Sendable {
    case debug
    case info
    case warning
    case error
}
