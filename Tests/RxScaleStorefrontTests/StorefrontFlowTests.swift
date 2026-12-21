import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
import RxScaleQuestionnaire
@testable import RxScaleStorefront

/// The storefront flow's state machine, without a view: which step shows, what is sent, what is
/// kept, which events come and how often, what VoiceOver hears. The calls are a fake storefront's;
/// the clock moves only when a test moves it.
@MainActor
final class StorefrontFlowTests: XCTestCase {
    func testTheFlowStartsWithTheEmailStepOnceTheStorefrontIsLoaded() async throws {
        let harness = try FlowHarness()
        let answer = Pending<StorefrontConfigurator>()
        harness.storefront.configurator.value = { try await answer.value() }
        let flow = await harness.flow(waitForStart: false)
        await eventually("the storefront is asked for") { harness.storefront.configuratorReads.value == 1 }
        XCTAssertEqual(flow.state.step, .loading)
        answer.complete(exampleConfigurator())
        await flow.settled()
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertEqual(flow.state.configurator?.displayName, "Example Shop")
        XCTAssertFalse(flow.back(), "back on the first step is the app's")
        XCTAssertEqual(harness.events, [])
    }

    func testAKeptTrackingTokenOpensItsRequestsStatusWithoutLoadingTheStorefront() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.status(.inReview))
        let flow = await harness.flow()
        await harness.settleReads()
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(flow.state.status?.status, .inReview)
        XCTAssertEqual(harness.storefront.statusReads.values, [trackingToken0001])
        XCTAssertEqual(harness.storefront.configuratorReads.value, 0, "the storefront is not loaded")
        XCTAssertEqual(harness.events, ["status inReview"])
    }

    func testAQuestionnaireWithFileQuestionsIsRefusedBeforeThePatientStarts() async throws {
        let harness = try FlowHarness()
        let withFiles: [String: RxJSON] = [
            "pages": .array([.object(["elements": .array([.object(["type": .string("signaturepad"), "name": .string("signature")])])])]),
        ]
        harness.storefront.configurator.value = { exampleConfigurator(model: withFiles) }
        let flow = await harness.flow()
        XCTAssertEqual(flow.state.step, .refused)
        XCTAssertEqual(harness.events, ["failed featureUnavailable(file_questions)"])
        flow.setEmail(patientEmail)
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(harness.storefront.codeRequests.values, [], "the patient cannot start")
    }

    func testAStorefrontThatCannotBeLoadedSaysWhyReportsItAndLoadsAgainOnTryAgain() async throws {
        let cases: [(RxError, StorefrontStep, LoadProblem?)] = [
            (.notFound, .unavailable, nil),
            (.featureUnavailable(feature: "storefront"), .unavailable, nil),
            (.server(status: 200), .unavailable, nil),
            (.network(underlying: URLError(.notConnectedToInternet)), .loadFailed, .offline),
            (.timeout, .loadFailed, .offline),
            (.server(status: 503), .loadFailed, .server),
            (.validation(fields: [:], messages: ["This storefront cannot take payments right now"]), .loadFailed, .cannotPay),
        ]
        for (error, step, problem) in cases {
            let harness = try FlowHarness()
            harness.storefront.configurator.value = { throw error }
            let flow = await harness.flow()
            XCTAssertEqual(flow.state.step, step, errorName(error))
            XCTAssertEqual(flow.state.loadProblem, problem, errorName(error))
            XCTAssertEqual(harness.events, ["failed " + errorName(error)], "reported once")
            if step == .loadFailed {
                harness.storefront.configurator.value = { exampleConfigurator() }
                flow.tryAgain()
                await flow.settled()
                XCTAssertEqual(flow.state.step, .email, "\(errorName(error)): try again loads the storefront")
            }
        }
    }

    func testNoStorefrontInTheConfigurationEndsTheFlowAtOnce() async throws {
        let harness = try FlowHarness()
        harness.storefront.keptFails.value = .featureUnavailable(feature: "storefront")
        let flow = await harness.flow()
        XCTAssertEqual(flow.state.step, .unavailable)
        XCTAssertEqual(harness.events, ["failed featureUnavailable(storefront)"])
    }

    func testAnAddressThatIsNoAddressIsNotSent() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        flow.setEmail("not-an-address")
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.problems, [emailField: .email])
        XCTAssertEqual(harness.storefront.codeRequests.values, [])
        flow.setEmail(patientEmail)
        XCTAssertEqual(flow.state.problems, [:], "typing clears the field's problem")
    }

    func testACodeIsSentToTheTrimmedAddressAndTheCodeStepFollows() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        flow.setEmail(" patient@example.com ")
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(harness.storefront.codeRequests.values, [patientEmail])
        XCTAssertEqual(flow.state.step, .code)
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertEqual(flow.state.email, " patient@example.com ", "the address stays")
    }

    func testACodeRequestThatFailsSaysWhyAndStaysOnTheEmailStep() async throws {
        let cases: [(RxError, FieldProblem?, StorefrontNotice?)] = [
            (.rateLimited(retryAfter: nil), nil, .rateLimited),
            (.network(underlying: URLError(.notConnectedToInternet)), nil, .offline),
            (.server(status: 502), nil, .server),
            (.validation(fields: [:], messages: ["That is not a valid email address."]), .email, nil),
        ]
        for (error, problem, notice) in cases {
            let harness = try FlowHarness()
            harness.storefront.requestCode.value = { _ in throw error }
            let flow = await harness.flow()
            await harness.atCode(flow)
            XCTAssertEqual(flow.state.step, .email, errorName(error))
            XCTAssertEqual(flow.state.notice, notice, errorName(error))
            XCTAssertEqual(flow.state.problems[emailField], problem, errorName(error))
            XCTAssertFalse(flow.state.busy, errorName(error))
        }
    }

    func testACodeThatIsNotSixDigitsIsNotSent() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atCode(flow)
        flow.setCode("12345")
        flow.confirmCode()
        await flow.settled()
        XCTAssertEqual(flow.state.problems, [codeField: .code])
        XCTAssertEqual(harness.storefront.confirmations.values, [])
    }

    func testTheConfirmedCodeOpensTheQuestionnaireAndIsReportedOnce() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        XCTAssertEqual(harness.storefront.confirmations.values, [[patientEmail, "042137"]])
        XCTAssertEqual(flow.state.step, .questionnaire)
        XCTAssertEqual(flow.state.verifiedEmail, patientEmail)
        XCTAssertEqual(harness.events, ["verified"])
    }

    func testARefusedCodeSaysSoAndANewCodeCanBeSent() async throws {
        let harness = try FlowHarness()
        harness.storefront.confirm.value = { _, _ in throw RxError.validation(fields: [:], messages: ["Invalid or expired code"]) }
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        XCTAssertEqual(flow.state.step, .code)
        XCTAssertEqual(flow.state.problems, [codeField: .codeRefused])
        flow.resendCode()
        await flow.settled()
        XCTAssertEqual(harness.storefront.codeRequests.values, [patientEmail, patientEmail])
        XCTAssertEqual(flow.state.notice, .codeSentAgain)
        XCTAssertEqual(flow.state.code, "")
        XCTAssertEqual(flow.state.problems, [:])
    }

    /// The code is sent as the patient typed it, without the white space around it: " 042137 "
    /// would pass the check and be refused by the API.
    func testTheCodeIsConfirmedWithoutTheSpacesAroundIt() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atCode(flow)
        flow.setCode(" 042137 ")
        flow.confirmCode()
        await flow.settled()
        XCTAssertEqual(harness.storefront.confirmations.values, [[patientEmail, "042137"]])
    }

    func testTheStepAfterTheQuestionnaireIsTheDetailsOrWithoutThemTheAddress() async throws {
        let harness = try FlowHarness()
        let withDetails = await harness.flow()
        await harness.atDetails(withDetails)
        XCTAssertEqual(withDetails.state.step, .details)

        let without = try FlowHarness()
        without.storefront.configurator.value = { exampleConfigurator(profileFields: []) }
        let flow = await without.flow()
        await without.atDetails(flow)
        XCTAssertEqual(flow.state.step, .address)
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .questionnaire, "back from the address without details is the questionnaire")
    }

    func testBackFromTheQuestionnaireKeepsTheConfirmationAndTheSameAddressGoesOnWithoutANewCode() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertEqual(flow.state.verifiedEmail, patientEmail, "the confirmation stays")
        XCTAssertTrue(flow.state.emailConfirmed, "the button reads Continue")
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .questionnaire)
        XCTAssertEqual(harness.storefront.codeRequests.values, [patientEmail], "no new code")
        XCTAssertEqual(harness.storefront.confirmations.count, 1)
        XCTAssertEqual(harness.events, ["verified"], "the address was confirmed once")
    }

    func testAnotherAddressOrAConfirmationAnHourOldAsksForANewCode() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        flow.back()
        flow.setEmail("other@example.com")
        XCTAssertFalse(flow.state.emailConfirmed, "another address reads Send code")
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .code)
        XCTAssertTrue(flow.back())
        flow.setEmail(patientEmail)
        // The confirmation lasts an hour from the code request it came from.
        harness.clock.advance(by: .seconds(59 * 60))
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .questionnaire, "59 minutes later the first address is still confirmed")
        flow.back()
        harness.clock.advance(by: .seconds(60))
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .code, "60 minutes later it asks for a new code")
        XCTAssertEqual(harness.storefront.codeRequests.values, [patientEmail, "other@example.com", patientEmail])
    }

    /// The API's hour starts while the code request is on its way: the mark comes before it, so the
    /// SDK's hour never ends after the API's.
    func testTheHourCountsFromBeforeTheCodeRequest() async throws {
        let harness = try FlowHarness()
        let clock = harness.clock
        // The request takes five minutes.
        harness.storefront.requestCode.value = { _ in clock.advance(by: .seconds(5 * 60)) }
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        flow.back()
        harness.clock.advance(by: .seconds(55 * 60))
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .code, "an hour after the request was sent, it asks for a new code")
    }

    func testOnTheEmailStepTheConfirmedAddressStaysConfirmedOnlyForItsHour() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        flow.back()
        await harness.advance(.seconds(59 * 60))
        XCTAssertEqual(flow.state.verifiedEmail, patientEmail, "59 minutes: still Continue")
        harness.clock.advance(by: .seconds(60))
        await eventually("the confirmation's hour is over") { flow.state.verifiedEmail == nil }
        XCTAssertFalse(flow.state.emailConfirmed, "the button no longer reads Continue")
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .code)
    }

    func testBackToTheQuestionnaireKeepsTheDetailsTheAddressAndTheTicks() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        for _ in 0..<3 {
            XCTAssertTrue(flow.back())
        }
        XCTAssertEqual(flow.state.step, .questionnaire)
        // The questionnaire starts over; its new answers replace the ones before.
        let answers: [String: RxJSON] = ["height_cm": .string("180")]
        flow.collectAnswers(answers)
        flow.questionnaireCompleted()
        XCTAssertEqual(flow.state.step, .details)
        XCTAssertEqual(flow.state.profile, ["insurance_company": " Example Insurance "])
        flow.continueDetails()
        XCTAssertEqual(flow.state.step, .address)
        XCTAssertEqual(flow.state.address.firstName, "Example")
        XCTAssertEqual(flow.state.pharmacyEmail, " pharmacy@example.org ")
        flow.continueAddress()
        XCTAssertEqual(flow.state.step, .review)
        XCTAssertEqual(flow.state.accepted, ["acknowledgment-text-0001"])
        flow.pay()
        await flow.settled()
        XCTAssertEqual(harness.storefront.submitted.values.map { $0.questionnaireAnswers }, [answers])
        XCTAssertEqual(harness.storefront.submitted.values.map { $0.verificationToken }, [verificationToken0001])
    }

    func testAnExpiredConfirmationIsConfirmedAgainAndTheReviewFollowsWithEverythingKept() async throws {
        let harness = try FlowHarness()
        let refusals = Shared(1)
        harness.storefront.submit.value = { _ in
            if refusals.value > 0 {
                refusals.value -= 1
                throw RxError.notFound
            }
            return SubmittedRequest(checkoutURL: checkoutPage, trackingToken: trackingToken0001)
        }
        let confirmations = harness.storefront.confirmations
        harness.storefront.confirm.value = { _, _ in "verification-token-000\(confirmations.count)" }
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        flow.pay()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertEqual(flow.state.notice, .confirmationExpired)
        XCTAssertEqual(flow.state.email, patientEmail)
        XCTAssertNil(flow.state.verifiedEmail)
        flow.sendCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .code, "the expired confirmation is not used again")
        flow.setCode("042137")
        flow.confirmCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .review)
        XCTAssertEqual(flow.state.accepted, ["acknowledgment-text-0001"])
        XCTAssertEqual(harness.events, ["verified", "verified"], "the new confirmation is reported")
        flow.pay()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .payment)
        let sent = harness.storefront.submitted.values
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.first?.verificationToken, "verification-token-0001")
        var again = sent[0]
        again.verificationToken = "verification-token-0002"
        XCTAssertEqual(sent.last, again, "the same request with the new confirmation")
    }

    func testAConfirmationAgainForThePharmacysAddressGoesToTheAddressStep() async throws {
        let harness = try FlowHarness()
        harness.storefront.submit.value = { _ in throw RxError.notFound }
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        flow.pay()
        await flow.settled()
        flow.setEmail("pharmacy@example.org")
        flow.sendCode()
        await flow.settled()
        flow.setCode("042137")
        flow.confirmCode()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .address)
        XCTAssertEqual(flow.state.problems, [pharmacyEmailField: .ownAddress])
    }

    /// A storefront unpublished, or a key rotated, while the patient is on the email or the code
    /// step: the flow ends as unavailable and says why, as a failed load does.
    func testAStorefrontThatIsGoneWhenTheCodeIsAskedForOrConfirmedEndsTheFlow() async throws {
        let asked = try FlowHarness()
        asked.storefront.requestCode.value = { _ in throw RxError.notFound }
        let first = await asked.flow()
        await asked.atCode(first)
        XCTAssertEqual(first.state.step, .unavailable)
        XCTAssertEqual(asked.events, ["failed notFound"])

        let resent = try FlowHarness()
        let second = await resent.flow()
        await resent.atCode(second)
        resent.storefront.requestCode.value = { _ in throw RxError.notFound }
        second.resendCode()
        await second.settled()
        XCTAssertEqual(second.state.step, .unavailable)
        XCTAssertEqual(resent.events, ["failed notFound"])

        let confirmed = try FlowHarness()
        confirmed.storefront.confirm.value = { _, _ in throw RxError.notFound }
        let third = await confirmed.flow()
        await confirmed.atQuestionnaire(third)
        XCTAssertEqual(third.state.step, .unavailable)
        XCTAssertEqual(confirmed.events, ["failed notFound"])
    }

    func testTheQuestionnairesCloseGoesBackLikeBack() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        flow.questionnaireClosed()
        XCTAssertEqual(flow.state.step, .email)
    }

    func testAQuestionnaireThatCannotBeShownEndsTheFlow() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atQuestionnaire(flow)
        harness.events = []
        flow.questionnaireFailed(.featureUnavailable(feature: "renderer"))
        XCTAssertEqual(flow.state.step, .unavailable)
        XCTAssertEqual(harness.events, ["failed featureUnavailable(renderer)"])
    }

    func testDetailsAreCheckedBeforeTheAddress() async throws {
        let harness = try FlowHarness()
        harness.storefront.configurator.value = { exampleConfigurator(profileFields: [dateOfBirthField, insuranceField]) }
        let flow = await harness.flow()
        await harness.atDetails(flow)
        flow.setProfile("date_of_birth", isoText(shifted(harness.today, years: -17)))
        flow.continueDetails()
        XCTAssertEqual(flow.state.step, .details)
        XCTAssertEqual(
            flow.state.problems,
            [profileFieldKey("date_of_birth"): .tooYoung, profileFieldKey("insurance_company"): .required]
        )
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .questionnaire, "back from the details is the questionnaire")
    }

    func testTheAddressIsCheckedAndThePatientsOwnMailboxIsNoPharmacy() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atAddress(flow)
        flow.setAddress(firstNameField, "J")
        flow.setPharmacyEmail("Patient+pharmacy@example.com")
        flow.continueAddress()
        XCTAssertEqual(flow.state.step, .address)
        XCTAssertEqual(flow.state.problems[firstNameField], .nameTooShort)
        XCTAssertEqual(flow.state.problems[pharmacyEmailField], .ownAddress)
        XCTAssertEqual(flow.state.problems[cityField], .required)
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .details)
    }

    func testARequiredTextMustBeConfirmedBeforeThePayment() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.pay()
        await flow.settled()
        XCTAssertEqual(flow.state.problems, [acknowledgmentKey("acknowledgment-text-0001"): .notConfirmed])
        XCTAssertEqual(harness.storefront.submitted.count, 0)
        XCTAssertTrue(flow.back())
        XCTAssertEqual(flow.state.step, .address)
    }

    func testPayingSubmitsExactlyWhatThePatientEnteredAndOpensThePaymentPage() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0002")
        flow.toggleAcknowledgment("acknowledgment-text-0002")
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        harness.events = []
        flow.pay()
        await flow.settled()
        XCTAssertEqual(
            harness.storefront.submitted.values,
            [
                StorefrontRequest(
                    verificationToken: verificationToken0001,
                    questionnaireAnswers: exampleAnswers,
                    pharmacyEmail: "pharmacy@example.org",
                    deliveryAddress: StorefrontAddress(
                        firstName: "Example",
                        lastName: "Patient",
                        street: "street-placeholder",
                        houseNumber: "1",
                        zipCode: "00000",
                        city: "city-placeholder",
                        country: "DE"
                    ),
                    lines: [],
                    acceptedTextUids: ["acknowledgment-text-0001"],
                    profileFields: ["insurance_company": "Example Insurance"]
                ),
            ]
        )
        XCTAssertEqual(flow.state.step, .payment)
        XCTAssertEqual(flow.paymentPage, checkoutPage, "the page shows")
        XCTAssertEqual(harness.events.first, "submitted")
        flow.paymentPageClosed()
        XCTAssertNil(flow.paymentPage, "the patient closed it")
        flow.openPaymentAgain()
        XCTAssertEqual(flow.paymentPage, checkoutPage)
        XCTAssertFalse(flow.back(), "back after paying is the app's")
    }

    func testASubmittedRequestDropsWhatThePatientEntered() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atPayment(flow)
        let state = flow.state
        XCTAssertEqual(state.step, .payment)
        XCTAssertEqual(state.email, "")
        XCTAssertNil(state.verifiedEmail)
        XCTAssertEqual(state.profile, [:])
        XCTAssertEqual(state.address, AddressDraft())
        XCTAssertEqual(state.pharmacyEmail, "")
    }

    func testACheckoutAddressThatIsNotHttpsIsNotOpened() async throws {
        let addresses = [
            "http://payments.example.com/checkout/0001",
            "javascript:alert(1)",
            "intent://payments#Intent;end",
            "https://",
            "file:///sdcard/x.html",
        ]
        for address in addresses {
            guard let page = URL(string: address) else {
                continue
            }
            let harness = try FlowHarness()
            harness.storefront.submit.value = { _ in SubmittedRequest(checkoutURL: page, trackingToken: trackingToken0001) }
            let flow = await harness.flow()
            await harness.atPayment(flow)
            XCTAssertEqual(flow.state.step, .payment, address)
            XCTAssertNil(flow.paymentPage, address)
            XCTAssertEqual(flow.state.notice, .paymentPageFailed, address)
            flow.openPaymentAgain()
            XCTAssertNil(flow.paymentPage, address)
            XCTAssertEqual(flow.state.step, .payment, address)
        }
    }

    func testAPlainHttpPageOpensOnlyOnTheTestAPIsOwnOrigin() async throws {
        let cases: [(String, String, Bool)] = [
            ("http://127.0.0.1:8787/s/storefront", "http://127.0.0.1:8787/s/storefront/pay/tracking-token-0001", true),
            ("http://127.0.0.1:8787/s/storefront", "http://127.0.0.1:9999/s/storefront/pay/tracking-token-0001", false),
            ("http://127.0.0.1:8787/s/storefront", "http://example.com/pay", false),
            ("https://api.rxscale.com", "http://api.rxscale.com/pay", false),
        ]
        for (api, address, opens) in cases {
            let page = URL(string: address)!
            let harness = try FlowHarness()
            harness.storefront.submit.value = { _ in SubmittedRequest(checkoutURL: page, trackingToken: trackingToken0001) }
            let flow = await harness.flow(apiBaseURL: api)
            await harness.atPayment(flow)
            XCTAssertEqual(flow.state.step, .payment, "\(api) \(address)")
            XCTAssertEqual(flow.paymentPage, opens ? page : nil, "\(api) \(address)")
        }
    }

    func testARefusedRequestGoesBackToWhereThePatientCanFixIt() async throws {
        let cases: [(RxError, StorefrontStep, StorefrontNotice?, [String: FieldProblem])] = [
            (.notFound, .email, .confirmationExpired, [:]),
            (.validation(fields: ["delivery_address.zip_code": ["Shorter than minimum length 1."]], messages: []), .address, nil, [zipCodeField: .notAccepted]),
            (.validation(fields: ["pharmacy_email": ["Pharmacy email address is not a valid address."]], messages: []), .address, nil, [pharmacyEmailField: .notAccepted]),
            (.validation(fields: ["profile_fields.insurance_company": ["Longer than maximum length 255."]], messages: []), .details, nil, [profileFieldKey("insurance_company"): .notAccepted]),
            (.validation(fields: ["profile_fields": ["Not a valid mapping type."]], messages: []), .details, .requestRefused, [:]),
            (.validation(fields: [:], messages: ["A prescription request can only be submitted from the age of 18."]), .review, .requestRefused, [:]),
            (.validation(fields: [:], messages: ["Request body too large"]), .review, .tooLarge, [:]),
            (.validation(fields: [:], messages: ["This storefront cannot take payments right now"]), .review, .cannotPay, [:]),
            (.rateLimited(retryAfter: nil), .review, .rateLimited, [:]),
            (.network(underlying: URLError(.notConnectedToInternet)), .review, .offline, [:]),
            (.server(status: 502), .review, .server, [:]),
        ]
        for (error, step, notice, problems) in cases {
            let harness = try FlowHarness()
            harness.storefront.submit.value = { _ in throw error }
            let flow = await harness.flow()
            await harness.atReview(flow)
            flow.toggleAcknowledgment("acknowledgment-text-0001")
            flow.pay()
            await flow.settled()
            XCTAssertEqual(flow.state.step, step, errorName(error))
            XCTAssertEqual(flow.state.notice, notice, errorName(error))
            XCTAssertEqual(flow.state.problems, problems, errorName(error))
            XCTAssertFalse(flow.state.busy, errorName(error))
            XCTAssertNil(flow.paymentPage, errorName(error))
        }
    }

    func testARequestRefusedForNoFieldLoadsTheStorefrontAgainForNewTexts() async throws {
        let harness = try FlowHarness()
        harness.storefront.submit.value = { _ in
            throw RxError.validation(fields: [:], messages: ["The following acknowledgments must be accepted: review_not_prescription"])
        }
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        flow.toggleAcknowledgment("acknowledgment-text-0002")
        let replaced = StorefrontAcknowledgment(
            key: "review_not_prescription",
            isRequired: true,
            textUid: "acknowledgment-text-0003",
            version: 4,
            body: "The new wording."
        )
        harness.storefront.configurator.value = { exampleConfigurator(acknowledgments: [replaced, optionalText]) }
        flow.pay()
        await flow.settled()
        XCTAssertEqual(harness.storefront.configuratorReads.value, 2)
        XCTAssertEqual(flow.state.configurator?.acknowledgments.first?.textUid, "acknowledgment-text-0003")
        XCTAssertEqual(flow.state.accepted, ["acknowledgment-text-0002"], "a confirmation of a replaced text is dropped")
        XCTAssertEqual(flow.state.step, .review)
    }

    func testASecondTapWhileTheRequestIsSentSendsNothingAndBackWaits() async throws {
        let harness = try FlowHarness()
        let answer = Pending<SubmittedRequest>()
        harness.storefront.submit.value = { _ in try await answer.value() }
        let flow = await harness.flow()
        await harness.atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        flow.pay()
        flow.pay()
        XCTAssertTrue(flow.state.busy)
        XCTAssertTrue(flow.holdsNavigation, "the app's back and a sheet's swipe-down wait")
        XCTAssertTrue(flow.back(), "back is held while the request is sent")
        XCTAssertEqual(flow.state.step, .review)
        await eventually("the request is on its way") { harness.storefront.submitted.count == 1 }
        await letOthersRun(seconds: 0.05)
        XCTAssertEqual(harness.storefront.submitted.count, 1, "one request")
        answer.complete(SubmittedRequest(checkoutURL: checkoutPage, trackingToken: trackingToken0001))
        await flow.settled()
        XCTAssertEqual(flow.state.step, .payment)
        XCTAssertFalse(flow.holdsNavigation)
    }

    /// Safari View Controller keeps the app in the foreground: the reads go on while the payment
    /// page shows, and once the payment arrived the page closes by itself.
    func testOnceThePaymentArrivedThePaymentPageClosesAndTheStatusShows() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingReview))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        XCTAssertEqual(flow.state.step, .payment)
        XCTAssertEqual(flow.paymentPage, checkoutPage)
        XCTAssertEqual(harness.storefront.statusReads.values, [trackingToken0001])
        await harness.advance(.seconds(4))
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(flow.state.status?.status, .awaitingReview)
        XCTAssertNil(flow.paymentPage, "the page closed")
        await eventually("the kept page is dropped") { harness.storefront.checkoutDrops.value == 1 }
        XCTAssertEqual(harness.events.filter { $0.hasPrefix("status") }, ["status awaitingPayment", "status awaitingReview"])
    }

    func testNothingIsReadInTheBackgroundAndTheReturnReadsAtOnce() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingReview))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        harness.foreground.set(false)
        await harness.settleReads()
        await harness.advance(.seconds(60))
        XCTAssertEqual(harness.storefront.statusReads.count, 1, "nothing is read in the background")
        harness.foreground.set(true)
        await eventually("the return reads at once") { flow.state.status?.status == .awaitingReview }
        XCTAssertEqual(flow.state.step, .status)
    }

    func testAStatusIsReportedOncePerState() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingPayment), .status(.awaitingPayment), .status(.signed))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        await harness.advance(.seconds(12))
        XCTAssertEqual(flow.state.status?.status, .signed)
        XCTAssertEqual(harness.events.filter { $0.hasPrefix("status") }, ["status awaitingPayment", "status signed"])
    }

    func testAFailedPaymentShowsItsStatus() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.paymentFailed))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(flow.state.status?.status, .paymentFailed)
        XCTAssertTrue(flow.state.canStartNewRequest)
    }

    func testAStateThisVersionDoesNotKnowKeepsTheFlowGoing() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.status(.unknown), .status(.signed))
        let flow = await harness.flow()
        await harness.settleReads()
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(flow.state.status?.status, .unknown)
        XCTAssertNil(flow.state.statusProblem)
        XCTAssertTrue(harness.events.allSatisfy { !$0.hasPrefix("failed") })
        await harness.advance(.seconds(60))
        XCTAssertEqual(flow.state.status?.status, .signed)
    }

    func testAFailedReadKeepsTheStatusShownAndSaysItIsNotCurrent() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.status(.inReview), .error(.network(underlying: URLError(.notConnectedToInternet))), .status(.inReview))
        let flow = await harness.flow()
        await harness.advance(.seconds(60))
        XCTAssertEqual(flow.state.status?.status, .inReview)
        XCTAssertEqual(flow.state.statusProblem, .stale)
        await harness.advance(.seconds(60))
        XCTAssertNil(flow.state.statusProblem)
    }

    func testAnUnknownTrackingTokenSaysTheRequestCannotBeShownAndANewRequestCanStart() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.error(.notFound))
        let flow = await harness.flow()
        await eventually("the reads end") { flow.state.statusProblem == .notFound }
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertTrue(flow.state.canStartNewRequest)
        flow.newRequest()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertEqual(harness.storefront.statusReads.count, 1)
    }

    func testAStatusThatCannotBeReadOffersToTryAgain() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.error(.server(status: 200)), .status(.signed))
        let flow = await harness.flow()
        await eventually("the reads end") { flow.state.statusProblem == .failed }
        XCTAssertFalse(flow.state.canStartNewRequest, "trying again, not a new request")
        flow.tryAgain()
        await eventually("the status is read again") { flow.state.status?.status == .signed }
        XCTAssertNil(flow.state.statusProblem)
    }

    func testANewRequestAfterAFinishedOneStartsFromAnEmptyForm() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.signed))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        flow.newRequest()
        await flow.settled()
        XCTAssertEqual(flow.state.step, .email)
        XCTAssertNil(flow.state.status)
        let reads = harness.storefront.statusReads.count
        harness.foreground.set(false)
        harness.foreground.set(true)
        harness.clock.advance(by: .seconds(600))
        await letOthersRun()
        XCTAssertEqual(harness.storefront.statusReads.count, reads, "the old request is not read any more")
    }

    /// The flow goes with its screen: its reads and calls are cancelled, because none of its tasks
    /// holds it.
    func testAFlowThatIsGoneStopsItsReads() async {
        let storefront = FakeStorefront()
        storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        let clock = ManualClock()
        var flow: StorefrontFlow? = StorefrontFlow(
            calls: storefront.calls(),
            foreground: StorefrontForeground(isForeground: true),
            clock: clock.clock,
            apiBaseURL: URL(string: "https://api.rxscale.com")!,
            announce: { _ in },
            screenChanged: { _ in }
        )
        flow?.appeared()
        await eventually("the status is read and the reads wait") { storefront.statusReads.count == 1 && clock.sleeping == 1 }
        weak var gone = flow
        flow = nil
        await eventually("the flow went") { gone == nil }
        await eventually("the reads' wait was cancelled") { clock.sleeping == 0 }
        clock.advance(by: .seconds(600))
        await letOthersRun()
        XCTAssertEqual(storefront.statusReads.count, 1)
    }

    /// Back on the payment step is the app's: the screen goes. The next screen, or the app after its
    /// process ended, finds the kept request with its page.
    func testLeavingThePaymentStepAndAFlowStartedAgainOfferThePaymentPageAgain() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atPayment(flow)
        flow.paymentPageClosed()
        XCTAssertFalse(flow.back(), "back on the payment step is the app's")
        let again = await harness.flow()
        await eventually("the kept request's status is read") { again.state.status != nil }
        XCTAssertEqual(again.state.step, .status)
        XCTAssertEqual(again.state.status?.status, .awaitingPayment)
        XCTAssertTrue(again.state.canPayAgain)
        XCTAssertNil(again.paymentPage)
        again.openPaymentAgain()
        XCTAssertEqual(again.paymentPage, checkoutPage)
        XCTAssertEqual(harness.storefront.checkoutDrops.value, 0)
    }

    func testAReadThatSaysAnythingButAwaitingPaymentDropsTheKeptPaymentPage() async throws {
        let onStatus = try FlowHarness()
        onStatus.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)
        onStatus.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingReview), .status(.inReview))
        let flow = await onStatus.flow()
        await onStatus.settleReads()
        XCTAssertTrue(flow.state.canPayAgain)
        await onStatus.advance(.seconds(4))
        XCTAssertEqual(flow.state.status?.status, .awaitingReview)
        XCTAssertFalse(flow.state.canPayAgain)
        await eventually("the kept page is dropped") { onStatus.storefront.kept.value == KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil) }
        flow.openPaymentAgain()
        XCTAssertNil(flow.paymentPage)
        await onStatus.advance(.seconds(15))
        XCTAssertEqual(onStatus.storefront.checkoutDrops.value, 1, "dropped once")

        // On the payment step.
        let onPayment = try FlowHarness()
        onPayment.storefront.answerStatuses(.status(.awaitingPayment), .status(.signed))
        let paying = await onPayment.flow()
        await onPayment.atPayment(paying)
        XCTAssertEqual(paying.state.step, .payment)
        XCTAssertEqual(onPayment.storefront.kept.value, KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage))
        await onPayment.advance(.seconds(4))
        XCTAssertEqual(paying.state.step, .status)
        await eventually("the kept page is dropped") { onPayment.storefront.kept.value == KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil) }

        // For a request the API no longer knows.
        let unknown = try FlowHarness()
        unknown.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)
        unknown.storefront.answerStatuses(.error(.notFound))
        let gone = await unknown.flow()
        await eventually("the reads end") { gone.state.statusProblem == .notFound }
        XCTAssertFalse(gone.state.canPayAgain)
        await eventually("the kept page is dropped") { unknown.storefront.kept.value == KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil) }
    }

    func testAKeptRequestWithoutItsPaymentPageOffersNone() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        let flow = await harness.flow()
        await harness.settleReads()
        XCTAssertEqual(flow.state.status?.status, .awaitingPayment)
        XCTAssertFalse(flow.state.canPayAgain)
        flow.openPaymentAgain()
        XCTAssertNil(flow.paymentPage)
    }

    func testARequestThatIsNotFinishedCannotBeReplacedByANewOne() async throws {
        for status in [StorefrontStatus.awaitingPayment, .awaitingReview, .inReview, .needsAttention, .unknown] {
            let harness = try FlowHarness()
            harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)
            harness.storefront.answerStatuses(.status(status))
            let flow = await harness.flow()
            await harness.settleReads()
            XCTAssertFalse(flow.state.canStartNewRequest, fixtureName(status))
            flow.newRequest()
            await flow.settled()
            XCTAssertEqual(flow.state.step, .status, fixtureName(status))
            XCTAssertEqual(flow.state.status?.status, status, fixtureName(status))
        }
        // A status that could not be read offers to try again, not a new request.
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)
        harness.storefront.answerStatuses(.error(.server(status: 200)))
        let failed = await harness.flow()
        await eventually("the reads end") { failed.state.statusProblem == .failed }
        failed.newRequest()
        await failed.settled()
        XCTAssertEqual(failed.state.step, .status)
        XCTAssertEqual(harness.storefront.configuratorReads.value, 0)
    }

    func testEventsWaitWhileAnotherScreenCoversTheFlowAndComeWhenItShowsAgain() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atCode(flow)
        harness.events = []
        flow.disappeared()
        flow.setCode("042137")
        flow.confirmCode()
        await flow.settled()
        XCTAssertEqual(harness.events, [], "nothing while covered")
        flow.appeared()
        XCTAssertEqual(harness.events, ["verified"], "once it shows again")
        flow.disappeared()
        flow.appeared()
        XCTAssertEqual(harness.events, ["verified"], "and only once")
    }

    func testEachNewStepTellsVoiceOverItsTitle() async throws {
        let harness = try FlowHarness()
        let flow = await harness.flow()
        await harness.atPayment(flow)
        XCTAssertEqual(
            harness.screens,
            [
                "Your email address",
                "Enter the code",
                "Questionnaire",
                "Your details",
                "Address and pharmacy",
                "Before you pay",
                "Complete the payment",
            ]
        )
        XCTAssertEqual(paneTitle(.loading), .loading)
        XCTAssertEqual(paneTitle(.loadFailed), .loadFailed)
        XCTAssertEqual(paneTitle(.unavailable), .unavailable)
        XCTAssertEqual(paneTitle(.refused), .unavailable)
        XCTAssertEqual(paneTitle(.status), .statusTitle)
    }

    /// VoiceOver hears a change of status, and a notice, once: when the text changes, not each time
    /// the state does, and not a status read again.
    func testAChangeOfStatusAndANoticeAreAnnouncedOnceWhenTheirTextChanges() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(
            .status(.awaitingPayment),
            .status(.awaitingPayment),
            .error(.network(underlying: URLError(.notConnectedToInternet))),
            .status(.awaitingReview)
        )
        let flow = await harness.flow()
        await harness.settleReads()
        await harness.advance(.seconds(4 + 4 + 4))
        XCTAssertEqual(flow.state.status?.status, .awaitingReview)
        XCTAssertEqual(
            harness.announcements,
            [
                "Checking your request…",
                "Waiting for your payment",
                "Waiting for your payment. The status could not be updated. It is checked again shortly.",
                "Your payment has arrived",
            ]
        )
        XCTAssertEqual(harness.screens, ["Your request"])

        let notices = try FlowHarness()
        notices.storefront.requestCode.value = { _ in throw RxError.rateLimited(retryAfter: nil) }
        let refused = await notices.flow()
        await notices.atCode(refused)
        await notices.atCode(refused)
        XCTAssertEqual(
            notices.announcements,
            [
                "Too many attempts. Wait a minute and try again.",
                "Too many attempts. Wait a minute and try again.",
            ],
            "each notice once; the second send cleared the first, so it is new again"
        )
    }

    /// While the payment page covers the flow, VoiceOver says nothing of the flow's over it: the
    /// patient may be typing card details. The read that finds the payment closes the page first,
    /// and then the new status is said.
    func testNothingIsAnnouncedOverThePaymentPage() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(
            .status(.awaitingPayment),
            .error(.network(underlying: URLError(.notConnectedToInternet))),
            .status(.awaitingReview)
        )
        let flow = await harness.flow()
        await harness.atPayment(flow)
        XCTAssertEqual(flow.paymentPage, checkoutPage)
        let before = harness.announcements
        let screens = harness.screens
        await harness.advance(.seconds(4))
        XCTAssertEqual(flow.state.statusProblem, .stale)
        XCTAssertEqual(harness.announcements, before, "the stale line is not said over the page")
        await harness.advance(.seconds(4))
        XCTAssertNil(flow.paymentPage, "the read that finds the payment closes the page")
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(harness.announcements, before + ["Your payment has arrived"])
        XCTAssertEqual(harness.screens, screens + ["Your request"])
    }

    /// SwiftUI takes the flow off the screen while its own payment page covers it (`onDisappear`).
    /// Once the page closes and the flow shows again, VoiceOver hears the step and the status that
    /// came meanwhile, once. This test checks what is posted; whether VoiceOver speaks it after the
    /// cover's dismissal shows only with VoiceOver running on a device.
    func testWhatChangedWhileThePaymentPageCoveredTheFlowIsAnnouncedWhenItShowsAgain() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingReview))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        XCTAssertEqual(flow.paymentPage, checkoutPage)
        let before = harness.announcements
        let screens = harness.screens

        // The cover takes the flow off the screen.
        flow.disappeared()
        await harness.advance(.seconds(4))
        XCTAssertNil(flow.paymentPage, "the read that finds the payment closes the page")
        XCTAssertEqual(flow.state.step, .status)
        XCTAssertEqual(harness.announcements, before, "nothing while the flow is off the screen")
        XCTAssertEqual(harness.screens, screens)

        flow.appeared()
        XCTAssertEqual(harness.screens, screens + ["Your request"])
        XCTAssertEqual(harness.announcements, before + ["Your payment has arrived"])

        flow.disappeared()
        flow.appeared()
        XCTAssertEqual(harness.screens, screens + ["Your request"], "once")
        XCTAssertEqual(harness.announcements, before + ["Your payment has arrived"], "once")
    }

    /// The page closed (Done) before anything changed: the flow shows again with nothing new to say.
    func testAPaymentPageClosedWithNothingNewSaysNothingWhenTheFlowShowsAgain() async throws {
        let harness = try FlowHarness()
        harness.storefront.answerStatuses(.status(.awaitingPayment))
        let flow = await harness.flow()
        await harness.atPayment(flow)
        let before = harness.announcements
        let screens = harness.screens

        flow.disappeared()
        flow.paymentPageClosed()
        flow.appeared()
        XCTAssertEqual(harness.announcements, before)
        XCTAssertEqual(harness.screens, screens)
    }

    /// While another screen of the app covers the flow, it says nothing either.
    func testNothingIsAnnouncedWhileAnotherScreenCoversTheFlow() async throws {
        let harness = try FlowHarness()
        harness.storefront.kept.value = KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil)
        harness.storefront.answerStatuses(.status(.awaitingPayment), .status(.awaitingReview))
        let flow = await harness.flow()
        await harness.settleReads()
        let before = harness.announcements
        flow.disappeared()
        await harness.advance(.seconds(4))
        XCTAssertEqual(flow.state.status?.status, .awaitingReview)
        XCTAssertEqual(harness.announcements, before, "nothing is said behind another screen")
        flow.appeared()
        XCTAssertEqual(harness.announcements, before, "nor later, out of its moment")
    }
}
