import Foundation
import XCTest

struct Fixture: Decodable {
    let scenario: String
    let kind: String
    let request: FixtureRequest?
    let calls: Int?
    let tokens: [FixtureToken]?
    let responses: [FixtureResponse]
    let expected: FixtureExpected

    var method: String { request?.method ?? "GET" }
    var headers: [String: String] { request?.headers ?? [:] }
    var callCount: Int { calls ?? 1 }
}

struct FixtureRequest: Decodable {
    let method: String?
    let headers: [String: String]?
}

struct FixtureToken: Decodable {
    let expiresIn: Int64?
}

struct FixtureResponse: Decodable {
    let status: Int?
    let headers: [String: String]?
    let json: JSONValue?
    let text: String?
    let transport: String?
}

struct FixtureExpected: Decodable {
    let requests: Int
    let backoff: [Double]?
    let providerCalls: Int?
    let sentTokens: [Int]?
    let result: JSONValue
}

enum FixtureError: Error, CustomStringConvertible {
    case missingDirectory(String)
    case unknownKeys(String, Set<String>)

    var description: String {
        switch self {
        case .missingDirectory(let area):
            return "no conformance fixtures for \(area) in the test resources"
        case .unknownKeys(let file, let keys):
            return "\(file): unknown keys \(keys.sorted())"
        }
    }
}

private let topLevelKeys: Set<String> = ["scenario", "kind", "request", "calls", "tokens", "responses", "expected"]
private let requestKeys: Set<String> = ["method", "headers"]
private let tokenKeys: Set<String> = ["expiresIn"]
private let responseKeys: Set<String> = ["status", "headers", "json", "text", "transport"]
private let expectedKeys: Set<String> = ["requests", "backoff", "providerCalls", "sentTokens", "result"]

/// Every fixture of `area`, read from the copy in the test resources, sorted by file name.
/// Unknown keys fail the load, so a typo in a fixture cannot silently drop an expectation.
func loadFixtures(_ area: String) throws -> [(name: String, fixture: Fixture)] {
    let root = Bundle.module.url(forResource: "conformance", withExtension: nil)
        ?? Bundle.module.resourceURL?.appendingPathComponent("conformance")
    guard let directory = root?.appendingPathComponent(area),
          FileManager.default.fileExists(atPath: directory.path)
    else {
        throw FixtureError.missingDirectory(area)
    }
    let files = try FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { file -> (name: String, fixture: Fixture) in
        let data = try Data(contentsOf: file)
        let name = file.deletingPathExtension().lastPathComponent
        try checkKeys(name, try JSONDecoder().decode(JSONValue.self, from: data))
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        return (name: name, fixture: fixture)
    }
}

private func checkKeys(_ name: String, _ raw: JSONValue) throws {
    func check(_ value: JSONValue?, _ allowed: Set<String>) throws {
        guard let value = value else {
            return
        }
        let unknown = value.objectKeys.subtracting(allowed)
        if !unknown.isEmpty {
            throw FixtureError.unknownKeys(name, unknown)
        }
    }
    try check(raw, topLevelKeys)
    try check(raw["request"], requestKeys)
    try check(raw["expected"], expectedKeys)
    if case .array(let tokens)? = raw["tokens"] {
        for token in tokens {
            try check(token, tokenKeys)
        }
    }
    if case .array(let responses)? = raw["responses"] {
        for response in responses {
            try check(response, responseKeys)
        }
    }
}
