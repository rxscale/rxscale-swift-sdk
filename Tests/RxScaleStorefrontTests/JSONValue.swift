import Foundation

/// Any JSON value as the tests read it with `JSONSerialization`, independently of the SDK's own
/// `RxJSON`, compared structurally (object key order does not matter; numbers compare as `Double`,
/// so `172` and `172.0` are equal).
enum JSONValue: Equatable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// A value as `JSONSerialization` returns it.
    init(foundation value: Any) {
        if value is NSNull {
            self = .null
        } else if let text = value as? String {
            self = .string(text)
        } else if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        } else if let list = value as? [Any] {
            self = .array(list.map { JSONValue(foundation: $0) })
        } else if let object = value as? [String: Any] {
            self = .object(object.mapValues { JSONValue(foundation: $0) })
        } else {
            self = .string("<not JSON: \(type(of: value))>")
        }
    }

    /// The JSON value of `data`, or `nil` when it is not JSON.
    init?(data: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        self.init(foundation: value)
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self {
            return object[key]
        }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    var numberValue: Double? {
        if case .number(let value) = self {
            return value
        }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self {
            return value
        }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self {
            return value
        }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self {
            return value
        }
        return nil
    }

    var isNull: Bool {
        if case .null = self {
            return true
        }
        return false
    }

    var objectKeys: Set<String> {
        guard let object = objectValue else {
            return []
        }
        return Set(object.keys)
    }

    /// Every string in the value, keys left out.
    var strings: [String] {
        switch self {
        case .string(let value):
            return [value]
        case .array(let values):
            return values.flatMap { $0.strings }
        case .object(let values):
            return values.values.flatMap { $0.strings }
        case .null, .bool, .number:
            return []
        }
    }

    var description: String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .number(let value):
            if value == value.rounded(), abs(value) < 1e15 {
                return String(Int64(value))
            }
            return String(value)
        case .string(let value):
            return String(reflecting: value)
        case .array(let values):
            return "[" + values.map { $0.description }.joined(separator: ", ") + "]"
        case .object(let values):
            let fields = values.keys.sorted().map { key -> String in
                let value = values[key] ?? .null
                return String(reflecting: key) + ": " + value.description
            }
            return "{" + fields.joined(separator: ", ") + "}"
        }
    }
}
