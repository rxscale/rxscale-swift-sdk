import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

/// Every anamnesis fixture runs, through the public `rx.questionnaires`.
final class AnamnesisFixturesTests: XCTestCase {
    func testEveryFixtureRuns() async throws {
        let fixtures = try loadAnamnesisFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.count, 19, "the anamnesis fixtures are present")
        XCTAssertEqual(Set(fixtures.map { $0.kind }), ["client"], "every fixture is a client fixture")
        for fixture in fixtures {
            await runAnamnesisFixture(fixture, file: #filePath, line: #line)
        }
    }

    /// The questionnaire routes are public: no fixture's request has a query or sends a credential,
    /// and each one checks that.
    func testNoRequestHasAQueryOrACredential() throws {
        for fixture in try loadAnamnesisFixtures() {
            let expected = fixture.value["expected"]?["requests"]?.arrayValue ?? []
            let routes = (fixture.value["routes"]?.objectKeys ?? []).union(expected.compactMap { $0["route"]?.stringValue })
            for route in routes {
                XCTAssertFalse(route.contains("?"), "\(fixture.name): a route is a path without a query: \(route)")
            }
            for request in expected {
                let route = request["route"]?.stringValue ?? ""
                XCTAssertNil(request["query"], "\(fixture.name): \(route) has no query")
                let headers = request["headers"]?.objectValue ?? [:]
                XCTAssertTrue(headers.keys.contains("Authorization"), "\(fixture.name): \(route) checks Authorization")
                XCTAssertEqual(headers["Authorization"], .null, "\(fixture.name): \(route) sends no credential")
                XCTAssertTrue(headers.keys.contains("Idempotency-Key"), "\(fixture.name): \(route) checks Idempotency-Key")
            }
        }
    }
}

final class QuestionnaireTests: XCTestCase {
    func testReadsTheModelThemeTypeIdentifierAndVersion() async throws {
        try await runAnamnesisFixtures("questionnaire", "questionnaire-unknown-fields-ignored")
    }

    func testTheVersionIsTextAlsoWhenTheServerSendsANumber() async throws {
        try await runAnamnesisFixtures("questionnaire-version-as-number")
    }

    func testAQuestionnaireWithoutThemeHasNone() async throws {
        try await runAnamnesisFixtures("questionnaire-without-theme")
    }

    func testAModelThatIsNotAnObjectIsAServerFailure() async throws {
        try await runAnamnesisFixtures("questionnaire-without-model")
    }

    func testAnUnknownQuestionnaireIsNotFound() async throws {
        try await runAnamnesisFixtures("questionnaire-not-found")
    }

    func testReadingIsRetriedAfterA502() async throws {
        try await runAnamnesisFixtures("questionnaire-retried-after-502")
    }

    func testAnIdThatCannotBeSentIsNotFoundWithoutARequest() async throws {
        try await runAnamnesisFixtures("questionnaire-id-not-a-path-segment")
    }

    /// A model holds the questionnaire's whole content, which has no place in a log: printing a
    /// questionnaire leaves out its model and its theme.
    func testPrintingAQuestionnaireLeavesOutItsModelAndTheme() {
        let model: [String: RxJSON] = ["title": .string("Example questionnaire")]
        let theme: [String: RxJSON] = ["themeName": .string("example-theme")]
        let questionnaire = Questionnaire(model: model, theme: theme, type: "anamnesis", identifier: "example", version: "3")
        let printed = "Questionnaire(model: <redacted>, theme: <redacted>, type: \"anamnesis\", identifier: \"example\", version: \"3\")"
        XCTAssertEqual(String(describing: questionnaire), printed)
        XCTAssertEqual(String(reflecting: questionnaire), printed)
        let withoutTheme = Questionnaire(model: model, theme: nil, type: "anamnesis", identifier: "example", version: "3")
        XCTAssertEqual(
            String(describing: withoutTheme),
            "Questionnaire(model: <redacted>, theme: nil, type: \"anamnesis\", identifier: \"example\", version: \"3\")"
        )
        var dumped = ""
        dump(questionnaire, to: &dumped)
        XCTAssertFalse(dumped.contains("Example questionnaire"), dumped)
        XCTAssertFalse(dumped.contains("example-theme"), dumped)
        XCTAssertTrue(dumped.contains("anamnesis"), dumped)
        XCTAssertEqual(
            questionnaire,
            Questionnaire(model: model, theme: theme, type: "anamnesis", identifier: "example", version: "3"),
            "still a value"
        )
    }
}

final class ProductsTests: XCTestCase {
    func testListsTheProductsByUidAndDisplayName() async throws {
        try await runAnamnesisFixtures("products", "products-none")
    }

    func testTheProductsOfAnUnknownQuestionnaireAreNotFound() async throws {
        try await runAnamnesisFixtures("products-not-found")
    }
}

final class SubmitTests: XCTestCase {
    func testSubmitReturnsTheAnamnesisUid() async throws {
        try await runAnamnesisFixtures("submit")
    }

    func testFileAndSignatureAnswersGoAsTopLevelDataURLs() async throws {
        try await runAnamnesisFixtures("submit-file-and-signature-as-data-urls")
    }

    func testA400IsValidationWithoutTheServersMessages() async throws {
        try await runAnamnesisFixtures("submit-invalid", "submit-invalid-field-map")
    }

    func testA413IsValidationWithTheServersFixedMessage() async throws {
        try await runAnamnesisFixtures("submit-too-large")
    }

    func testA502IsAServerFailureAndIsNotRepeated() async throws {
        try await runAnamnesisFixtures("submit-validator-unavailable")
    }

    func testAnUnknownOrArchivedQuestionnaireIsNotFound() async throws {
        try await runAnamnesisFixtures("submit-not-found")
    }

    func testA201WithoutTheUidIsAServerFailure() async throws {
        try await runAnamnesisFixtures("submit-without-uid")
    }
}

/// Answers larger than the SDK sends are not sent: the submit fails as the API's `413` would,
/// without a request. The API takes 32 MiB of request, headers included, and may refuse a request
/// just under that without its JSON answer, so the SDK stops 64 KiB short of it. The limit counts
/// the UTF-8 bytes of the body sent, not its characters.
final class SubmitSizeTests: XCTestCase {
    /// The SDK's limit, written out: the API's 32 MiB less 64 KiB for the request's headers.
    private let limit = 32 * 1024 * 1024 - 64 * 1024

    /// `{"data":{"file":""}}`, the body without the file's text.
    private let envelope = 20

    /// The answers `{"file": "<n × text>"}`: the body `{"data":{"file":"…"}}` has `envelope` plus
    /// n times the text's UTF-8 bytes.
    private func answers(_ text: String, times: Int) -> [String: RxJSON] {
        ["file": .string(String(repeating: text, count: times))]
    }

    /// Submits `answers` to a server that accepts them; the result, and how many requests it got.
    private func submit(_ answers: [String: RxJSON]) async -> (Result<String, Error>, Int) {
        let server = QuestionnaireServer(routes: [submissionsRoute: [.json("{\"uid\":\"anamnesis-0001\"}", status: 201)]])
        server.start()
        defer { server.stop() }
        let client = stubbedRxScale().questionnaires
        let result: Result<String, Error>
        do {
            result = .success(try await client.submit(questionnaireId: "questionnaire-0001", data: answers))
        } catch {
            result = .failure(error)
        }
        return (result, server.count(submissionsRoute))
    }

    private func assertRefusedWithoutARequest(
        _ result: Result<String, Error>,
        _ requests: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .failure(let error) = result, case let .validation(fields, messages)? = error as? RxError else {
            XCTFail("expected validation, got \(result)", file: file, line: line)
            return
        }
        XCTAssertEqual(fields, [:], file: file, line: line)
        XCTAssertEqual(messages, ["Request body too large"], file: file, line: line)
        XCTAssertTrue(isAnswersTooLarge(error as? RxError), file: file, line: line)
        XCTAssertEqual(requests, 0, "nothing was sent", file: file, line: line)
    }

    func testTheLimitIsTheServers32MiBLess64KiBForTheHeaders() {
        XCTAssertEqual(limit, 33_488_896)
        XCTAssertEqual(maxSubmissionBytes, limit)
    }

    func testTheBodyIsTheAnswersUnderDataWithoutSpaces() throws {
        // The size tests count on this body: no whitespace, the answers exactly as given.
        let body = submissionBody(["file": .string("")])
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "{\"data\":{\"file\":\"\"}}")
        XCTAssertEqual(body.count, envelope)
    }

    func testAnswersAtTheLimitAreSent() async {
        let (result, requests) = await submit(answers("a", times: limit - envelope))
        XCTAssertEqual(try? result.get(), "anamnesis-0001")
        XCTAssertEqual(requests, 1)
    }

    func testAnswersOverTheLimitAreNotSentAndFailAsTheServersRefusal() async {
        let (result, requests) = await submit(answers("a", times: limit - envelope + 1))
        assertRefusedWithoutARequest(result, requests)
    }

    func testABodyOfTheServersWhole32MiBIsNotSent() async {
        // Its headers would take the request over what the API takes.
        let (result, requests) = await submit(answers("a", times: 32 * 1024 * 1024 - envelope))
        assertRefusedWithoutARequest(result, requests)
    }

    func testTheLimitCountsBytesNotCharactersOrUTF16Units() async {
        // "ä" is one character, one UTF-16 unit and two UTF-8 bytes: these answers are under the
        // limit in characters and in UTF-16 units, and over it in bytes.
        let times = (limit - envelope) / 2 + 1
        let text = String(repeating: "ä", count: times)
        XCTAssertLessThan(envelope + text.count, limit, "under the limit in characters")
        XCTAssertLessThan(envelope + text.utf16.count, limit, "under the limit in UTF-16 units")
        let (result, requests) = await submit(["file": .string(text)])
        assertRefusedWithoutARequest(result, requests)
    }

    func testMultibyteAnswersAtTheLimitInBytesAreSent() async {
        let times = (limit - envelope) / 2
        XCTAssertEqual(envelope + 2 * times, limit, "exactly the limit in bytes")
        let (result, requests) = await submit(answers("ä", times: times))
        XCTAssertEqual(try? result.get(), "anamnesis-0001")
        XCTAssertEqual(requests, 1)
    }

    func testOnlyTheServersOwnTooLargeAnswerIsTooLarge() {
        XCTAssertTrue(isAnswersTooLarge(.validation(fields: [:], messages: ["Request body too large"])))
        XCTAssertFalse(isAnswersTooLarge(.validation(fields: [:], messages: [])))
        XCTAssertFalse(isAnswersTooLarge(.validation(fields: [:], messages: ["Request body too large", "height_cm is invalid"])))
        XCTAssertFalse(isAnswersTooLarge(.validation(fields: ["data": ["Request body too large"]], messages: [])))
        XCTAssertFalse(isAnswersTooLarge(.server(status: 413)))
        XCTAssertFalse(isAnswersTooLarge(nil))
    }
}

/// Every text an error offers: its description, its debug description, its localized description,
/// its user info, what `dump` prints, and the same for the error it wraps.
private func texts(of error: Error) -> [String] {
    var dumped = ""
    dump(error, to: &dumped)
    var all = [
        String(describing: error),
        String(reflecting: error),
        error.localizedDescription,
        String(describing: (error as NSError).userInfo),
        dumped,
    ]
    if case .network(let underlying)? = error as? RxError {
        all += texts(of: underlying)
    }
    return all
}

private struct UnexpectedSuccess: Error {}

/// Questionnaire answers are health data: no error the client throws may contain them.
final class SubmitPrivacyTests: XCTestCase {
    private let answers: [String: RxJSON] = [
        "current_medication": .string("Example Medicine 20 mg"),
        "symptoms": .string("Persistent example symptom"),
    ]

    private func secrets(in error: Error) -> [String] {
        let all = texts(of: error)
        return ["Example Medicine", "Persistent example symptom"].filter { secret in all.contains { $0.contains(secret) } }
    }

    private func submit(against answer: StubAnswer) async throws -> Error {
        let server = QuestionnaireServer(routes: [submissionsRoute: [answer]])
        server.start()
        defer { server.stop() }
        do {
            _ = try await stubbedRxScale().questionnaires.submit(questionnaireId: "questionnaire-0001", data: answers)
        } catch {
            return error
        }
        XCTFail("the submit was expected to fail")
        throw UnexpectedSuccess()
    }

    func testAValidationErrorQuotingTheAnswersCarriesNoneOfThem() async throws {
        // A validator message can repeat what the patient wrote.
        let error = try await submit(against: .json("{\"error\": [\"current_medication 'Example Medicine 20 mg' is not allowed\"]}", status: 400))
        guard case let .validation(fields, messages)? = error as? RxError else {
            return XCTFail("a 400 is validation: \(error)")
        }
        XCTAssertEqual(fields, [:])
        XCTAssertEqual(messages, [])
        XCTAssertEqual(secrets(in: error), [])
    }

    func testAFieldErrorNamingAnAnswerCarriesNoneOfIt() async throws {
        let error = try await submit(against: .json("{\"error\": {\"data\": {\"symptoms\": [\"Persistent example symptom is too long\"]}}}", status: 400))
        guard case let .validation(fields, _)? = error as? RxError else {
            return XCTFail("a 400 is validation: \(error)")
        }
        XCTAssertEqual(fields, [:])
        XCTAssertEqual(secrets(in: error), [])
    }

    func testABrokenConnectionNamesTheRouteButNoAnswer() async throws {
        let error = try await submit(against: .failure(URLError(.networkConnectionLost)))
        guard case .network? = error as? RxError else {
            return XCTFail("a broken connection is network: \(error)")
        }
        XCTAssertEqual(
            error.localizedDescription,
            "The network request failed: POST /v4/anamnesis/questionnaires/{questionnaire_id}/submissions"
        )
        XCTAssertEqual(secrets(in: error), [])
    }

    func testTheOtherFailuresCarryNoAnswerEither() async throws {
        // Every body names the answers, in every field a mapped error could take text from.
        let body = "{\"error\": \"Example Medicine 20 mg\", \"code\": \"Persistent example symptom\", \"description\": \"Example Medicine 20 mg\"}"
        for status in [401, 403, 404, 409, 413, 422, 429, 500, 502] {
            let error = try await submit(against: .json(body, status: status))
            XCTAssertTrue(error is RxError, "\(status) is an RxError: \(error)")
            XCTAssertEqual(secrets(in: error), [], "\(status)")
        }
    }
}

final class QuestionnairesPropertyTests: XCTestCase {
    func testAnRxScaleHasOneQuestionnaireClient() {
        let rx = stubbedRxScale()
        XCTAssertTrue(rx.questionnaires === rx.questionnaires)
    }
}
