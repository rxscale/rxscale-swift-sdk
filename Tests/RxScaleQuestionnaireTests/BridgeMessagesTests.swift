import Foundation
import XCTest
@testable import RxScaleQuestionnaire

/// The bridge protocol's messages, as the Android `BridgeMessagesTest` pins them.
final class BridgeMessagesTests: XCTestCase {
    func testReadsEveryMessageOfThePage() {
        XCTAssertEqual(parsePageMessage(#"{"type":"ready"}"#), .ready)
        XCTAssertEqual(parsePageMessage(#"{"type":"pageChanged","index":1,"count":3}"#), .pageChanged(index: 1, count: 3))
        XCTAssertEqual(parsePageMessage(#"{"type":"pageChanged","index":0,"count":0}"#), .pageChanged(index: 0, count: 0))
        XCTAssertEqual(parsePageMessage(#"{"type":"submit","data":{"height_cm":172}}"#), .submit(data: ["height_cm": .number(172)]))
        XCTAssertEqual(parsePageMessage(#"{"type":"closeRequested"}"#), .closeRequested)
        XCTAssertEqual(parsePageMessage(#"{"type":"error","code":"render_failed"}"#), .error(code: "render_failed"))
    }

    /// The page writes its answers with `JSON.stringify`, and the Android SDK sends that text as it
    /// is: the body the iOS SDK sends has the same number texts (its keys are sorted).
    func testThePagesNumbersReachTheSubmitBodyAsThePageWroteThem() {
        let page = #"{"type":"submit","data":{"whole":1234567890123456,"limit":9007199254740992,"below":-9007199254740992,"large":100000000000000000000,"exponent":1e+21,"half":0.5,"small":1e-7}}"#
        guard case .submit(let data)? = parsePageMessage(page) else {
            return XCTFail("the page's submit is read")
        }
        XCTAssertEqual(
            String(decoding: submissionBody(data), as: UTF8.self),
            #"{"data":{"below":-9007199254740992,"exponent":1e+21,"half":0.5,"large":100000000000000000000,"limit":9007199254740992,"small":1e-7,"whole":1234567890123456}}"#
        )
    }

    func testAnswersKeepTheirJSONTypes() {
        let message = parsePageMessage(
            #"{"type":"submit","data":{"consent":true,"height_cm":172.5,"photo":[{"name":"photo.png","content":"data:image/png;base64,iVBORw0KGgo="}],"notes":null}}"#
        )
        XCTAssertEqual(
            message,
            .submit(data: [
                "consent": .bool(true),
                "height_cm": .number(172.5),
                "photo": .array([.object(["name": .string("photo.png"), "content": .string("data:image/png;base64,iVBORw0KGgo=")])]),
                "notes": .null,
            ])
        )
    }

    func testNoMessageCompletesTheQuestionnaire() {
        // The page has no completed message; a forged one, or a native message sent back, is none of the page's.
        for forged in [
            #"{"type":"completed","anamnesis_uid":"anamnesis-9999"}"#,
            #"{"type":"completed","anamnesisUid":"anamnesis-9999"}"#,
            #"{"type":"submitResult","ok":true}"#,
            #"{"type":"init","model":{}}"#,
        ] {
            XCTAssertNil(parsePageMessage(forged), forged)
        }
    }

    func testRefusesAnythingThatIsNotAPageMessageWithValidFields() {
        let invalid: [String?] = [
            nil,
            "",
            "ready",
            "[]",
            "null",
            #""ready""#,
            #"{"type":"unknown"}"#,
            #"{"type":1}"#,
            #"{"type":true}"#,
            #"{"kind":"ready"}"#,
            #"{"type":"pageChanged","index":-1,"count":3}"#,
            #"{"type":"pageChanged","index":0,"count":-1}"#,
            #"{"type":"pageChanged","index":"1","count":3}"#,
            #"{"type":"pageChanged","index":1.5,"count":3}"#,
            #"{"type":"pageChanged","index":1.0,"count":3}"#,
            #"{"type":"pageChanged","index":true,"count":3}"#,
            #"{"type":"pageChanged","count":3}"#,
            #"{"type":"submit"}"#,
            #"{"type":"submit","data":[1]}"#,
            #"{"type":"submit","data":"answers"}"#,
            #"{"type":"error"}"#,
            #"{"type":"error","code":7}"#,
        ]
        for text in invalid {
            XCTAssertNil(parsePageMessage(text), text ?? "nil")
        }
    }

    /// A submit whose answers nest `depth` objects (one value at the bottom), so the message nests `depth + 1`.
    private func submitNested(_ depth: Int) -> String {
        #"{"type":"submit","data":"# + String(repeating: #"{"a":"#, count: depth) + "1" + String(repeating: "}", count: depth) + "}"
    }

    func testAMessageNestedDeeperThanTheLimitIsRefusedWithoutBeingParsed() {
        // 20,000 levels, a message of 40 to 120 KB, would recurse that deep in a parser on the main thread.
        for deep in [
            submitNested(20_000),
            #"{"type":"submit","data":{"a":"# + String(repeating: "[", count: 20_000) + "1" + String(repeating: "]", count: 20_000) + "}}",
            String(repeating: "[", count: 20_000),
            submitNested(maxMessageDepth),
        ] {
            XCTAssertNil(parsePageMessage(deep), String(deep.prefix(40)))
        }
    }

    func testTheDepthLimitIs128() {
        XCTAssertEqual(maxMessageDepth, 128)
        XCTAssertTrue(nestsDeeperThan(String(repeating: "[", count: 129), 128))
        XCTAssertFalse(nestsDeeperThan(String(repeating: "[", count: 128), 128))
    }

    func testAnswersNestedAsDeepAsTheServerTakesAreRead() {
        // The API accepts answers nested at most 100 levels deep; the envelope adds one level.
        XCTAssertNotNil(submitData(parsePageMessage(submitNested(100))))
        XCTAssertNotNil(submitData(parsePageMessage(submitNested(maxMessageDepth - 1))))
    }

    func testBracketsInsideAnswersDoNotCountAsNesting() throws {
        let text = String(repeating: "[", count: 500) + "\\\" {" + String(repeating: "{", count: 500)
        let message: [String: Any] = ["type": "submit", "data": ["notes": text]]
        let encoded = try JSONSerialization.data(withJSONObject: message, options: [])
        let data = submitData(parsePageMessage(String(decoding: encoded, as: UTF8.self)))
        XCTAssertEqual(data?["notes"], .string(text))
    }

    func testAMessageLongerThanAnySubmitTheSDKSendsIsNotParsed() {
        XCTAssertEqual(maxMessageLength, 32 * 1024 * 1024 - 64 * 1024 + 1024)
        let answers = String(repeating: "a", count: maxMessageLength)
        XCTAssertEqual(parsePageMessage(#"{"type":"submit","data":{"file":""# + answers + #""}}"#), .oversized)
        XCTAssertEqual(parsePageMessage(String(repeating: "[", count: maxMessageLength + 1)), .oversized)
        let envelope = #"{"type":"submit","data":{"file":""}}"#
        let longest = #"{"type":"submit","data":{"file":""# + String(repeating: "a", count: maxMessageLength - envelope.utf16.count) + #""}}"#
        XCTAssertEqual(longest.utf16.count, maxMessageLength)
        XCTAssertNotNil(submitData(parsePageMessage(longest)), "exactly the limit is still read")
    }

    func testTheMessageLengthCountsUTF16UnitsAsThePageDoes() {
        // "😀" is one character, two UTF-16 units (JavaScript's length) and four UTF-8 bytes. A
        // message of the limit in UTF-16 units is read, one unit more is not, whatever its bytes.
        let envelope = #"{"type":"submit","data":{"file":""}}"#
        let room = maxMessageLength - envelope.utf16.count
        let atTheLimit = #"{"type":"submit","data":{"file":""# + String(repeating: "😀", count: room / 2) + String(repeating: "a", count: room % 2) + #""}}"#
        XCTAssertEqual(atTheLimit.utf16.count, maxMessageLength)
        XCTAssertLessThan(atTheLimit.count, maxMessageLength / 2 + 64, "far fewer characters than units")
        XCTAssertNotNil(submitData(parsePageMessage(atTheLimit)))
        XCTAssertEqual(parsePageMessage(atTheLimit.replacingOccurrences(of: #""}}"#, with: #"a"}}"#)), .oversized)
    }

    func testPrintingASubmitLeavesOutTheAnswers() throws {
        let submit = try XCTUnwrap(parsePageMessage(#"{"type":"submit","data":{"symptoms":"Persistent example symptom"}}"#))
        XCTAssertEqual(String(describing: submit), "submit(data: <redacted>)")
        XCTAssertEqual(String(reflecting: submit), "submit(data: <redacted>)")
        var dumped = ""
        dump(submit, to: &dumped)
        XCTAssertFalse(dumped.contains("Persistent example symptom"), dumped)
        XCTAssertEqual(String(describing: PageMessage.pageChanged(index: 1, count: 2)), "pageChanged(index: 1, count: 2)")
    }

    func testInitCarriesTheContentTheTokensTheLocaleAndTheProducts() {
        let settings = PageSettings(colors: testColors, hasAppFont: false, locale: "de-DE")
        let expected = JSONValue(data: Data(#"""
            {
              "type": "init",
              "model": {"title": "Example questionnaire"},
              "theme": {"themeName": "default"},
              "tokens": {
                "colors": {
                  "primary": "#0B5FFF",
                  "onPrimary": "#FFFFFF",
                  "background": "#FAFAFA",
                  "surface": "#FFFFFF",
                  "text": "#1B1B1F",
                  "textSecondary": "#45464F",
                  "border": "#75777F80",
                  "error": "#BA1A1A",
                  "success": "#2E7D32"
                }
              },
              "locale": "de-DE",
              "products": [
                {"uid": "product-0001", "display_name": "Example Product One"},
                {"uid": "product-0002", "display_name": "Example Product Two"}
              ]
            }
            """#.utf8))
        XCTAssertNotNil(expected)
        XCTAssertEqual(JSONValue(data: Data(initMessage(testContent, settings).utf8)), expected)
    }

    func testTheAppsFontGoesAsAFamilyNameAndItsURLsOnThePagesOwnScheme() throws {
        let settings = PageSettings(colors: testColors, hasAppFont: true, locale: "en")
        let sent = try XCTUnwrap(JSONValue(data: Data(initMessage(testContent, settings).utf8)))
        XCTAssertEqual(sent["tokens"]?["fontFamily"], .string("RxScaleAppFont"))
        XCTAssertEqual(
            sent["fontUrls"],
            .object([
                "regular": .string("rxscale-sdk://questionnaire/fonts/regular"),
                "medium": .string("rxscale-sdk://questionnaire/fonts/medium"),
                "bold": .string("rxscale-sdk://questionnaire/fonts/bold"),
            ])
        )
        XCTAssertEqual(sent["locale"], .string("en"))
    }

    func testAQuestionnaireWithoutThemeSendsNull() throws {
        let content = QuestionnaireContent(model: testModel, theme: nil, products: [])
        let sent = try XCTUnwrap(JSONValue(data: Data(initMessage(content, testSettings).utf8)))
        XCTAssertEqual(sent["theme"], .null)
        XCTAssertEqual(sent["products"], .array([]))
        XCTAssertNil(sent["fontUrls"], "no font without an app font")
        XCTAssertNil(sent["tokens"]?["fontFamily"])
    }

    func testATokenTheAppsColoursCannotGiveIsLeftOut() throws {
        let settings = PageSettings(colors: ["primary": "#0B5FFF"], hasAppFont: false, locale: "en")
        let sent = try XCTUnwrap(JSONValue(data: Data(initMessage(testContent, settings).utf8)))
        XCTAssertEqual(sent["tokens"]?["colors"], .object(["primary": .string("#0B5FFF")]))
    }

    func testSubmitResultsAreThePagesTwoAnswers() {
        XCTAssertEqual(
            JSONValue(data: Data(submitResultMessage(nil).utf8)),
            .object(["type": .string("submitResult"), "ok": .bool(true)])
        )
        XCTAssertEqual(
            JSONValue(data: Data(submitResultMessage("Try again <b>later</b>.").utf8)),
            .object(["type": .string("submitResult"), "ok": .bool(false), "message": .string("Try again <b>later</b>.")])
        )
    }

    /// A BCP 47 tag, as the Android SDK sends `Locale.toLanguageTag()`: `de-DE`, never `de_DE`.
    func testTheLanguageGoesAsABCP47Tag() {
        XCTAssertEqual(languageTag(Locale(identifier: "de_DE")), "de-DE")
        XCTAssertEqual(languageTag(Locale(identifier: "en")), "en")
        XCTAssertEqual(languageTag(Locale(identifier: "cs_CZ")), "cs-CZ")
        // Apple's tag leaves out the script that is the default in Taiwan (Hant), which Android's
        // keeps: two valid tags of one locale, and the page reads only "zh".
        XCTAssertEqual(languageTag(Locale(identifier: "zh_Hant_TW")), "zh-TW")
    }

    /// A locale with a keyword, such as a calendar, still names its language first: the page reads
    /// the language before the first `-`. As a locale identifier (`de@calendar=gregorian`) it would
    /// show the questionnaire in its default language.
    func testALocalesKeywordsGoAsTagExtensionsAfterTheLanguage() {
        for (identifier, language, region) in [
            ("de@calendar=gregorian", "de", nil),
            ("de_DE@calendar=gregorian", "de", "DE"),
            ("cs_CZ@currency=EUR", "cs", "CZ"),
        ] as [(String, String, String?)] {
            let tag = languageTag(Locale(identifier: identifier))
            let subtags = tag.split(separator: "-").map(String.init)
            XCTAssertEqual(subtags.first, language, tag)
            if let region = region {
                XCTAssertEqual(subtags.dropFirst().first, region, tag)
            }
            XCTAssertFalse(tag.contains("@") || tag.contains("_") || tag.contains("="), tag)
        }
    }

    private func submitData(_ message: PageMessage?) -> [String: RxJSON]? {
        guard case .submit(let data)? = message else {
            return nil
        }
        return data
    }
}

/// The SDK's own JSON text: what the page and the server read.
final class RxJSONTests: XCTestCase {
    private func text(_ value: RxJSON) -> String {
        String(decoding: value.encodedBytes(), as: UTF8.self)
    }

    func testTextIsEscapedAsJSONRequires() throws {
        let tricky = "quote \" backslash \\ newline \n tab \t return \r nul \u{0} unit \u{1F} line \u{2028} ä 😀 </script>"
        let encoded = text(.object(["notes": .string(tricky)]))
        XCTAssertFalse(encoded.contains("\n"), "no raw line break")
        XCTAssertFalse(encoded.unicodeScalars.contains { $0.value < 0x20 }, "no raw control character")
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: String])
        XCTAssertEqual(read["notes"], tricky)
    }

    func testNumbersAreWrittenAsJSONNumbers() {
        XCTAssertEqual(text(.array([.number(172), .number(-3), .number(0.5), .number(-0.0)])), "[172,-3,0.5,0]")
        XCTAssertEqual(JSONValue(data: Data(text(.number(1e20)).utf8)), .number(1e20))
        XCTAssertEqual(JSONValue(data: Data(text(.number(0.1)).utf8)), .number(0.1))
    }

    /// The page's `JSON.stringify` writes a whole number below 10^21 in full, and the Android SDK
    /// sends the page's text as it is. Each expected text is what `JSON.stringify` gives for the
    /// number (Node 26).
    func testWholeNumbersBelow1e21AreWrittenInFullAsJavaScriptWritesThem() {
        let cases: [(Double, String)] = [
            (1e15, "1000000000000000"),
            (1_234_567_890_123_456, "1234567890123456"),
            (9_007_199_254_740_992, "9007199254740992"),
            (-9_007_199_254_740_992, "-9007199254740992"),
            (9_007_199_254_740_994, "9007199254740994"),
            (1e16, "10000000000000000"),
            // Above 2^53 the shortest digits that read back as the number, padded with zeros, not the
            // number's exact value (1234567890123456768, 9223372036854775808).
            (Double("1234567890123456789")!, "1234567890123456800"),
            (9_223_372_036_854_775_808, "9223372036854776000"),
            (1e20, "100000000000000000000"),
            (-1e20, "-100000000000000000000"),
            (Double("123456789012345680000")!, "123456789012345680000"),
            (Double("999999999999999900000")!, "999999999999999900000"),
        ]
        for (number, expected) in cases {
            XCTAssertEqual(text(.number(number)), expected, "\(number)")
        }
    }

    func testFractionsAndTheExponentFormAreWrittenAsJavaScriptWritesThem() {
        let cases: [(Double, String)] = [
            (172.5, "172.5"),
            (-0.25, "-0.25"),
            (0.1, "0.1"),
            (0.000001, "0.000001"),
            (0.000001234, "0.000001234"),
            (1e-7, "1e-7"),
            (1.5e-7, "1.5e-7"),
            (1.23e-18, "1.23e-18"),
            (5e-324, "5e-324"),
            (1e21, "1e+21"),
            (-1e21, "-1e+21"),
            (1.5e300, "1.5e+300"),
            (1.7976931348623157e308, "1.7976931348623157e+308"),
        ]
        for (number, expected) in cases {
            XCTAssertEqual(text(.number(number)), expected, "\(number)")
            if number.isNormal {
                XCTAssertEqual(JSONValue(data: Data(text(.number(number)).utf8)), .number(number), "\(number) reads back")
            }
        }
    }

    func testObjectsHaveTheirKeysSortedAndNoSpaces() {
        XCTAssertEqual(
            text(.object(["b": .bool(false), "a": .null, "c": .array([.string("x"), .object([:])])])),
            #"{"a":null,"b":false,"c":["x",{}]}"#
        )
    }

    func testTheTextReadsBackAsTheSameValue() throws {
        let value: RxJSON = .object([
            "height_cm": .number(172),
            "consent": .bool(true),
            "photo": .array([.object(["name": .string("photo.png"), "content": .string("data:image/png;base64,iVBORw0KGgo=")])]),
            "nothing": .null,
        ])
        let read = try XCTUnwrap(JSONValue(data: Data(text(value).utf8)))
        XCTAssertEqual(read, fixtureJSON(value))
    }

    func testDecodingKeepsBooleansNumbersAndNull() throws {
        let data = Data(#"{"flag":true,"zero":0,"one":1,"half":0.5,"none":null,"list":[false,"1"]}"#.utf8)
        let value = try JSONDecoder().decode(RxJSON.self, from: data)
        XCTAssertEqual(
            value,
            .object([
                "flag": .bool(true),
                "zero": .number(0),
                "one": .number(1),
                "half": .number(0.5),
                "none": .null,
                "list": .array([.bool(false), .string("1")]),
            ])
        )
    }

    func testEncodingWithJSONEncoderGivesTheSameValue() throws {
        let value: RxJSON = .object(["flag": .bool(true), "one": .number(1), "list": .array([.null, .string("a")])])
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(JSONValue(data: data), fixtureJSON(value))
    }
}
