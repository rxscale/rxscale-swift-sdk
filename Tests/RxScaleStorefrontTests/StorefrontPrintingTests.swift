import Foundation
import XCTest
import RxScaleQuestionnaire
@testable import RxScaleStorefront

/// The text forms of what the patient entered and of the credentials leave them out: `print`,
/// `debugPrint`, string interpolation and `dump` (through the mirror).
final class StorefrontPrintingTests: XCTestCase {
    private let secrets = [
        patientEmail, "pharmacy@example.org", "Example", "Patient", "street-placeholder", "city-placeholder", "00000",
        verificationToken0001, trackingToken0001, "payments.example.com", "height_cm", "Example Insurance",
        "Example Medicine", "One tablet", "about_you",
    ]

    private func texts<Value>(_ value: Value) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), "\(value)", dumped]
    }

    private func assertRedacted<Value>(_ value: Value, file: StaticString = #filePath, line: UInt = #line) {
        for text in texts(value) {
            for secret in secrets {
                XCTAssertFalse(text.contains(secret), "\"\(secret)\" in \(text)", file: file, line: line)
            }
            XCTAssertTrue(text.contains("<redacted>"), text, file: file, line: line)
        }
    }

    func testTheModelsPrintNothingThePatientEnteredAndNoCredential() {
        let address = StorefrontAddress(
            firstName: "Example",
            lastName: "Patient",
            street: "street-placeholder",
            houseNumber: "1",
            zipCode: "00000",
            city: "city-placeholder",
            country: "DE"
        )
        let line = StorefrontLine(
            medicationText: "Example Medicine A",
            quantity: 20,
            unit: "g",
            dosage: "One tablet in the morning",
            singleDose: "1 tablet",
            dailyDose: "1 tablet"
        )
        assertRedacted(address)
        assertRedacted(line)
        assertRedacted(StorefrontRequest(
            verificationToken: verificationToken0001,
            questionnaireAnswers: ["height_cm": .number(172)],
            pharmacyEmail: "pharmacy@example.org",
            deliveryAddress: address,
            lines: [line],
            profileFields: ["insurance_company": "Example Insurance"]
        ))
        assertRedacted(SubmittedRequest(checkoutURL: checkoutPage, trackingToken: trackingToken0001))
        assertRedacted(StorefrontDestination(pharmacyEmail: "pharmacy@example.org", canChange: true))
        assertRedacted(StorefrontRequestStatus(
            status: .signed,
            submittedAt: Date(timeIntervalSince1970: 0),
            destination: StorefrontDestination(pharmacyEmail: "pharmacy@example.org", canChange: true)
        ))
        assertRedacted(StorefrontQuestionnaire(model: questionnaireModel, theme: nil))
    }

    func testTheFlowsStatePrintsNothingThePatientEntered() {
        let address = AddressDraft(
            firstName: "Example",
            lastName: "Patient",
            street: "street-placeholder",
            houseNumber: "1",
            zipCode: "00000",
            city: "city-placeholder",
            country: "DE"
        )
        var state = StorefrontState()
        state.step = .review
        state.email = patientEmail
        state.verifiedEmail = patientEmail
        state.profile = ["insurance_company": "Example Insurance"]
        state.address = address
        state.pharmacyEmail = "pharmacy@example.org"
        for secret in secrets {
            XCTAssertFalse(String(describing: state).contains(secret), "\"\(secret)\" in \(state)")
        }
        XCTAssertFalse(String(describing: address).contains("Example"))
        // And through the mirror, which `dump` reads.
        assertRedacted(address)
        assertRedacted(state)
        assertRedacted(KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage))
    }
}
