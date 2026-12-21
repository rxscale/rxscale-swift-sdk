import Foundation

/// Maps a response that is not `2xx` to its `RxError` case. A body that is not a JSON object
/// falls back to the case of the status alone.
func mapHttpError(status: Int, retryAfterHeader: String?, body: Data) -> RxError {
    let json = parseObject(body)
    let error = json?["error"]
    switch status {
    case 401, 403:
        if status == 403, let feature = json?["feature"] as? String {
            return .featureUnavailable(feature: feature)
        }
        return .unauthorized(code: json?["code"] as? String)
    case 402:
        return .paymentRequired
    case 404:
        return .notFound
    case 409:
        return .conflict(message: firstMessage(error) ?? "")
    case 429:
        return .rateLimited(retryAfter: retryAfterSeconds(retryAfterHeader))
    case 400...499:
        return validation(error)
    default:
        return .server(status: status)
    }
}

private func parseObject(_ body: Data) -> [String: Any]? {
    guard !body.isEmpty else {
        return nil
    }
    return (try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])) as? [String: Any]
}

/// `Retry-After` in whole, non-negative seconds; an HTTP date is not read.
private func retryAfterSeconds(_ header: String?) -> TimeInterval? {
    guard let header = header, let seconds = Int64(header.trimmingCharacters(in: .whitespaces)), seconds >= 0 else {
        return nil
    }
    return TimeInterval(seconds)
}

private func isBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
}

/// The text of a JSON string, number or boolean; `nil` for null, arrays and objects.
private func messageText(_ value: Any) -> String? {
    if let text = value as? String {
        return text
    }
    if let number = value as? NSNumber {
        if isBoolean(number) {
            return number.boolValue ? "true" : "false"
        }
        return number.stringValue
    }
    return nil
}

private func firstMessage(_ error: Any?) -> String? {
    guard let error = error else {
        return nil
    }
    if let list = error as? [Any] {
        return list.lazy.compactMap(messageText).first
    }
    return messageText(error)
}

private func validation(_ error: Any?) -> RxError {
    guard let error = error else {
        return .validation(fields: [:], messages: [])
    }
    if let map = error as? [String: Any] {
        var fields: [String: [String]] = [:]
        flattenFields(prefix: "", errors: map, into: &fields)
        return .validation(fields: fields, messages: [])
    }
    if let list = error as? [Any] {
        return .validation(fields: [:], messages: list.compactMap(messageText))
    }
    if let text = messageText(error) {
        return .validation(fields: [:], messages: [text])
    }
    return .validation(fields: [:], messages: [])
}

/// `{"address": {"postal_code": ["…"]}}` becomes `address.postal_code`; a single string becomes a list.
private func flattenFields(prefix: String, errors: [String: Any], into fields: inout [String: [String]]) {
    for (key, value) in errors {
        let field = prefix + key
        if let nested = value as? [String: Any] {
            flattenFields(prefix: field + ".", errors: nested, into: &fields)
        } else if let list = value as? [Any] {
            let messages = list.compactMap(messageText)
            if !messages.isEmpty {
                fields[field] = messages
            }
        } else if let text = messageText(value) {
            fields[field] = [text]
        }
    }
}
