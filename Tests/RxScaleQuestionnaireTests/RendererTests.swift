import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

private func url(_ text: String) -> URL? {
    URL(string: text)
}

/// A fresh, empty folder in the test's temporary directory.
private func emptyFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rx-questionnaire-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// What the SDK serves on its scheme, and what the page may load and navigate to.
final class RendererTests: XCTestCase {
    /// The bundled copy of the page's file `name`, read independently of `RendererFiles`.
    private func bundledPageFile(_ name: String) throws -> Data {
        let file = try XCTUnwrap(
            questionnaireBundle.url(forResource: name, withExtension: nil, subdirectory: "renderer"),
            "the module's resources hold renderer/\(name)"
        )
        return try Data(contentsOf: file)
    }

    func testThePageLoadsFromTheSDKsOwnScheme() {
        XCTAssertEqual(Renderer.pageURL.absoluteString, "rxscale-sdk://questionnaire/renderer/renderer.html")
        XCTAssertEqual(Renderer.origin, PageOrigin(scheme: "rxscale-sdk", host: "questionnaire", port: 0))
        XCTAssertEqual(Renderer.bridgeName, "rxscaleBridge")
        XCTAssertEqual(Renderer.receiveScript, "window.rxscaleRenderer.receive(message)")
    }

    func testThePagesFilesAreServedFromTheModulesResources() throws {
        let files = RendererFiles.bundled(font: nil, imageOrigin: Renderer.productionImageOrigin)
        let types = [
            "renderer.html": "text/html; charset=utf-8",
            "renderer.js": "text/javascript; charset=utf-8",
            "renderer.css": "text/css; charset=utf-8",
        ]
        for (name, type) in types {
            let answer = files.answer(url: url("rxscale-sdk://questionnaire/renderer/\(name)"), method: "GET")
            XCTAssertEqual(answer.status, 200, name)
            XCTAssertEqual(answer.headers["Content-Type"], type, name)
            XCTAssertEqual(answer.headers["Cache-Control"], "no-store", name)
            XCTAssertEqual(answer.body, try bundledPageFile(name), name)
            XCTAssertFalse(answer.pageFileMissing, name)
        }
    }

    func testNothingElseOnTheSchemeIsServed() {
        let files = RendererFiles.bundled(font: nil, imageOrigin: Renderer.productionImageOrigin)
        let others = [
            "rxscale-sdk://questionnaire/renderer/THIRD_PARTY_NOTICES.txt",
            "rxscale-sdk://questionnaire/renderer/",
            "rxscale-sdk://questionnaire/renderer.html",
            "rxscale-sdk://questionnaire/renderer/renderer.html?v=1",
            "rxscale-sdk://questionnaire/renderer/../renderer/renderer.html",
            "rxscale-sdk://questionnaire/renderer/%72enderer.html",
            "rxscale-sdk://questionnaire/renderer/renderer.html/x",
            "rxscale-sdk://questionnaire/Package.swift",
            "rxscale-sdk://questionnaire/fonts/regular",
            "rxscale-sdk://example.com/renderer/renderer.html",
            "rxscale-sdk://questionnaire:8080/renderer/renderer.html",
            "rxscale-sdk://user@questionnaire/renderer/renderer.html",
            "https://questionnaire/renderer/renderer.html",
        ]
        for other in others {
            let answer = files.answer(url: url(other), method: "GET")
            XCTAssertEqual(answer.status, 404, other)
            XCTAssertEqual(answer.body, Data(), other)
            XCTAssertFalse(answer.pageFileMissing, other)
        }
        XCTAssertEqual(files.answer(url: nil, method: "GET").status, 404)
        XCTAssertEqual(files.answer(url: Renderer.pageURL, method: "POST").status, 404, "the page's files are read, never sent to")
        XCTAssertEqual(files.answer(url: Renderer.pageURL, method: nil).status, 200, "a request without a method is a GET")
    }

    func testAPageFileThatIsNotInTheAppIsReported() throws {
        let empty = try emptyFolder()
        for files in [RendererFiles(directory: empty, font: nil), RendererFiles(directory: nil, font: nil)] {
            for name in ["renderer.html", "renderer.js", "renderer.css"] {
                let answer = files.answer(url: url("rxscale-sdk://questionnaire/renderer/\(name)"), method: "GET")
                XCTAssertEqual(answer.status, 404, name)
                XCTAssertTrue(answer.pageFileMissing, "\(name) is the page's own file")
            }
            // Only the page's own files count: an image, a font or another path does not.
            for other in ["rxscale-sdk://questionnaire/renderer/logo.png", "rxscale-sdk://questionnaire/fonts/regular"] {
                XCTAssertFalse(files.answer(url: url(other), method: "GET").pageFileMissing, other)
            }
        }
    }

    func testTheAppsFontsAreServedAndNothingElseUnderFonts() throws {
        let folder = try emptyFolder()
        let regular = folder.appendingPathComponent("Example-Regular.ttf")
        let medium = folder.appendingPathComponent("Example-Medium.otf")
        let family = folder.appendingPathComponent("Example-Bold.xml")
        try Data("regular font bytes".utf8).write(to: regular)
        try Data("medium font bytes".utf8).write(to: medium)
        try Data("<font-family/>".utf8).write(to: family)
        let fonts = ["Example-Regular": regular, "Example-Medium": medium, "Example-Bold": family]
        let files = RendererFiles(
            directory: nil,
            font: RxFont(regular: "Example-Regular", medium: "Example-Medium", bold: "Example-Bold"),
            fontFile: { fonts[$0] }
        )

        let served = files.answer(url: url("rxscale-sdk://questionnaire/fonts/regular"), method: "GET")
        XCTAssertEqual(served.status, 200)
        XCTAssertEqual(served.headers["Content-Type"], "font/ttf")
        XCTAssertEqual(served.headers["Access-Control-Allow-Origin"], "*")
        XCTAssertEqual(served.body, Data("regular font bytes".utf8))

        let otf = files.answer(url: url("rxscale-sdk://questionnaire/fonts/medium"), method: "GET")
        XCTAssertEqual(otf.status, 200)
        XCTAssertEqual(otf.headers["Content-Type"], "font/otf")

        XCTAssertEqual(files.answer(url: url("rxscale-sdk://questionnaire/fonts/bold"), method: "GET").status, 404, "not a font file")
        for other in ["fonts/italic", "fonts/", "fonts/regular/x", "fonts/Example-Regular", "fonts/regular.ttf"] {
            XCTAssertEqual(files.answer(url: url("rxscale-sdk://questionnaire/\(other)"), method: "GET").status, 404, other)
        }
    }

    func testFontTypesFollowTheFileName() {
        XCTAssertEqual(fontMimeType(URL(fileURLWithPath: "/fonts/Example.ttf")), "font/ttf")
        XCTAssertEqual(fontMimeType(URL(fileURLWithPath: "/fonts/Example.OTF")), "font/otf")
        XCTAssertEqual(fontMimeType(URL(fileURLWithPath: "/fonts/Example.ttc")), "font/collection")
        XCTAssertNil(fontMimeType(URL(fileURLWithPath: "/fonts/Example.xml")))
        XCTAssertNil(fontMimeType(URL(fileURLWithPath: "/fonts/Example")))
    }

    func testAFontNameThatNoInstalledFontHasHasNoFile() {
        // Core Text answers an unknown name with another font: that one's file is not served.
        XCTAssertNil(fontFileURL(postScriptName: "Example-NoSuchFont-Regular"))
    }

    func testOnlyTheFirstLoadOfThePageIsAllowed() {
        XCTAssertTrue(allowsNavigation(to: Renderer.pageURL, isMainFrame: true, initialLoadPending: true))
        XCTAssertFalse(allowsNavigation(to: Renderer.pageURL, isMainFrame: true, initialLoadPending: false), "no reload")
        XCTAssertFalse(allowsNavigation(to: Renderer.pageURL, isMainFrame: false, initialLoadPending: true), "no frame")
        for other in [
            "https://api.rxscale.com/v4/anamnesis/questionnaires/questionnaire-0001",
            "https://example.com/",
            "rxscale-sdk://questionnaire/renderer/renderer.js",
            "rxscale-sdk://questionnaire/renderer/renderer.html#top",
            "about:blank",
            "data:text/html,Example",
            "tel:example",
            "mailto:jane.doe@example.com",
        ] {
            XCTAssertFalse(allowsNavigation(to: url(other), isMainFrame: true, initialLoadPending: true), other)
        }
        XCTAssertFalse(allowsNavigation(to: nil, isMainFrame: true, initialLoadPending: true))
    }

    func testTheRequestRulesBlockEverythingButThePageImagesAndData() throws {
        for (origin, filter) in [
            ("https://api.rxscale.com", "^https://api\\.rxscale\\.com/"),
            ("https://api-dev.example.com", "^https://api-dev\\.example\\.com/"),
            ("http://localhost:5000", "^http://localhost:5000/"),
        ] {
            let rules = try XCTUnwrap(JSONValue(data: Data(Renderer.requestRules(imageOrigin: origin).utf8))?.arrayValue, "the rules are a JSON array")
            let pairs = rules.map { rule in
                (rule["trigger"]?["url-filter"]?.stringValue ?? "", rule["action"]?["type"]?.stringValue ?? "")
            }
            XCTAssertEqual(pairs.map { $0.0 }, [".*", "^rxscale-sdk://questionnaire/", filter, "^data:"], origin)
            XCTAssertEqual(pairs.map { $0.1 }, ["block", "ignore-previous-rules", "ignore-previous-rules", "ignore-previous-rules"], origin)
            for rule in rules {
                XCTAssertEqual(rule.objectKeys, ["trigger", "action"])
                XCTAssertEqual(rule["trigger"]?.objectKeys, ["url-filter"])
            }
        }
        XCTAssertEqual(Renderer.productionImageOrigin, "https://api.rxscale.com")
    }

    func testTheImageOriginIsTheEnvironmentsOrigin() throws {
        for (baseURL, origin) in [
            ("https://api.rxscale.com", "https://api.rxscale.com"),
            ("https://api-dev.example.com/", "https://api-dev.example.com"),
            ("HTTPS://API.Example.COM:443/v1", "https://api.example.com"),
            ("https://api.example.com:8443", "https://api.example.com:8443"),
            ("http://localhost:5000/base/", "http://localhost:5000"),
        ] {
            XCTAssertEqual(Renderer.imageOrigin(of: try XCTUnwrap(URL(string: baseURL))), origin, baseURL)
        }
        XCTAssertEqual(Renderer.imageOrigin(of: RxEnvironment.production.baseURL), Renderer.productionImageOrigin)
    }

    /// The page is served with the configured environment's origin as its only image source, and
    /// still allows no connection.
    func testThePageIsServedWithTheEnvironmentsImageOrigin() throws {
        let directory = try XCTUnwrap(questionnaireBundle.url(forResource: "renderer", withExtension: nil))
        let production = RendererFiles(directory: directory, font: nil).answer(url: Renderer.pageURL, method: "GET")
        let dev = RendererFiles(directory: directory, font: nil, imageOrigin: "https://api-dev.example.com").answer(url: Renderer.pageURL, method: "GET")
        let productionPage = String(decoding: production.body, as: UTF8.self)
        let devPage = String(decoding: dev.body, as: UTF8.self)
        XCTAssertTrue(productionPage.contains("img-src https://api.rxscale.com data:;"))
        XCTAssertTrue(devPage.contains("img-src https://api-dev.example.com data:;"))
        XCTAssertFalse(devPage.contains("api.rxscale.com"), "production is not allowed on another environment")
        XCTAssertTrue(devPage.contains("connect-src 'none'"))
        XCTAssertEqual(devPage, productionPage.replacingOccurrences(of: "https://api.rxscale.com", with: "https://api-dev.example.com"), "only the image source changes")
        XCTAssertEqual(dev.headers["Content-Length"], String(dev.body.count))
    }

    /// The page's own CSP is the first wall; the native side serves and allows the same.
    func testTheBundledPageAllowsWhatTheNativeSideServes() throws {
        let page = String(decoding: try bundledPageFile("renderer.html"), as: UTF8.self)
        for directive in [
            "default-src 'none'",
            "script-src 'self'",
            "img-src https://api.rxscale.com data:",
            "font-src 'self' rxscale-sdk:",
            "connect-src 'none'",
            "frame-src 'none'",
            "form-action 'none'",
        ] {
            XCTAssertTrue(page.contains(directive), directive)
        }
        XCTAssertTrue(page.contains("<script src=\"renderer.js\""))
        XCTAssertTrue(page.contains("<link rel=\"stylesheet\" href=\"renderer.css\">"))
    }

    func testLoadingReadsTheQuestionnaireAndItsProducts() async throws {
        let products = "[{\"uid\":\"product-0001\",\"display_name\":\"Example Product One\"}]"
        let server = QuestionnaireServer(routes: [
            questionnaireRoute: [.json(#"{"model":{"title":"Example questionnaire"},"theme":null,"type":"DIRECT_TO_CART","identifier":"example","version":"3"}"#)],
            productsRoute: [.json(products)],
        ])
        server.start()
        defer { server.stop() }
        let content = try await loadContent(stubbedRxScale().questionnaires, "questionnaire-0001")
        XCTAssertEqual(content.model, ["title": .string("Example questionnaire")])
        XCTAssertNil(content.theme)
        XCTAssertEqual(content.products, [QuestionnaireProduct(uid: "product-0001", displayName: "Example Product One")])
        XCTAssertEqual(server.count(questionnaireRoute), 1)
        XCTAssertEqual(server.count(productsRoute), 1)
    }

    func testAQuestionnaireThatCannotBeLoadedIsItsError() async {
        let server = QuestionnaireServer(routes: [
            questionnaireRoute: [.json(#"{"error":"Resource not found"}"#, status: 404)],
            productsRoute: [.json("[]")],
        ])
        server.start()
        defer { server.stop() }
        do {
            _ = try await loadContent(stubbedRxScale().questionnaires, "questionnaire-0001")
            XCTFail("the load was expected to fail")
        } catch {
            guard case .notFound? = error as? RxError else {
                return XCTFail("expected notFound, got \(error)")
            }
        }
    }

    func testPrintingTheContentLeavesOutTheModelAndTheTheme() {
        let printed = String(describing: testContent)
        XCTAssertEqual(printed, "QuestionnaireContent(model: <redacted>, theme: <redacted>, products: 2)")
    }
}
