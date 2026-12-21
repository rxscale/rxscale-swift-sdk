import Foundation
import XCTest
import RxScaleQuestionnaire
@testable import RxScaleStorefront

private func model(_ json: String) throws -> RxJSON {
    try JSONDecoder().decode(RxJSON.self, from: Data(json.utf8))
}

final class FileQuestionsTests: XCTestCase {
    func testAQuestionnaireWithoutFileOrSignatureQuestionsCanBeAnswered() throws {
        let plain = try model("""
        {"pages":[{"name":"p1","elements":[
          {"type":"text","name":"height_cm"},
          {"type":"radiogroup","name":"kind","choices":[{"value":"file","text":"A file"},"signaturepad"]},
          {"type":"html","name":"note","html":"<p>type: file</p>"}
        ]}]}
        """)
        XCTAssertFalse(asksForFiles(plain))
    }

    func testAFileOrSignatureQuestionAnywhereIsFound() throws {
        let models = [
            #"{"pages":[{"elements":[{"type":"file","name":"photo"}]}]}"#,
            #"{"pages":[{"elements":[{"type":"signaturepad","name":"signature"}]}]}"#,
            #"{"pages":[{"elements":[{"type":"panel","name":"p","elements":[{"type":"File","name":"photo"}]}]}]}"#,
            #"{"pages":[{"elements":[{"type":"paneldynamic","name":"d","templateElements":[{"type":"signaturepad","name":"s"}]}]}]}"#,
            #"{"pages":[{"elements":[{"type":"matrixdynamic","name":"m","columns":[{"name":"c","cellType":"file"}]}]}]}"#,
            #"{"elements":[{"type":"file","name":"photo"}]}"#,
        ]
        for json in models {
            XCTAssertTrue(asksForFiles(try model(json)), json)
        }
    }
}

final class StorefrontFormsTests: XCTestCase {
    private let today = StorefrontDay(year: 2027, month: 1, day: 15)!

    func testAnEmailAddressNeedsSomethingAroundAnAtAndADot() {
        XCTAssertEqual(emailProblem("  "), .required)
        for bad in ["patient", "patient@example", "@example.com", "the patient@example.com", "patient@", "patient.example.com"] {
            XCTAssertEqual(emailProblem(bad), .email, bad)
        }
        for good in ["patient@example.com", " patient@example.com ", "patient+shop@mail.example.org"] {
            XCTAssertNil(emailProblem(good), good)
        }
    }

    func testACodeIsExactlySixDigits() {
        for bad in ["", "12345", "1234567", "12 3456", "abcdef", "１２３４５６", "١٢٣٤٥٦"] {
            XCTAssertEqual(codeProblem(bad), .code, bad)
        }
        XCTAssertNil(codeProblem("042137"))
        XCTAssertNil(codeProblem(" 042137 "), "spaces around it are not counted")
    }

    func testADateIsReadInIsoOrGermanFormAndSentInIso() {
        let day = shifted(today, years: -30, days: -100)
        XCTAssertEqual(isoDate(isoText(day)), isoText(day))
        XCTAssertEqual(isoDate(germanText(day)), isoText(day))
        XCTAssertEqual(isoDate("\(day.day).\(day.month).\(day.year)"), isoText(day), "day and month without their zero")
        XCTAssertEqual(isoDate(" " + germanText(day) + " "), isoText(day))
        let leapYear = leapYearBefore(today)
        XCTAssertEqual(isoDate("29.02.\(leapYear)"), "\(leapYear)-02-29", "a leap day")
        let notLeap = (today.year / 100) * 100 - 100
        XCTAssertNotEqual(notLeap % 400, 0, "a century that is no leap year")
        let bad: [String] = [
            "\(day.year)-02-30",
            "30.02.\(day.year)",
            "29.02.\(leapYear + 1)",
            "29.02.\(notLeap)",
            "\(day.day)/\(day.month)/\(day.year)",
            "\(day.year)",
            "\(day.day).\(day.month).\(day.year % 100)",
            "tomorrow",
            "\(day.year)-\(day.month % 9 + 1)-" + String(format: "%02d", day.day),
            "\(day.year)-13-01",
        ]
        for text in bad {
            XCTAssertNil(isoDate(text), text)
        }
    }

    func testADetailIsSentTrimmedAndADateOfBirthInIso() {
        let born = shifted(today, years: -18)
        XCTAssertEqual(profileValue(dateOfBirthField, " " + germanText(born) + " "), isoText(born))
        XCTAssertEqual(profileValue(dateOfBirthField, isoText(born)), isoText(born))
        XCTAssertEqual(profileValue(insuranceField, " Example Insurance "), "Example Insurance")
        let slashes = "\(born.day)/\(born.month)/\(born.year)"
        XCTAssertEqual(profileValue(dateOfBirthField, " " + slashes + " "), slashes, "a date only the server can judge is sent as typed")
    }

    func testADateOfBirthMustBeReadableAndEighteenYearsBack() {
        let eighteen = shifted(today, years: -18)
        XCTAssertEqual(profileProblem(dateOfBirthField, " ", today: today), .required)
        XCTAssertEqual(profileProblem(dateOfBirthField, "\(eighteen.day)/\(eighteen.month)/\(eighteen.year)", today: today), .date)
        XCTAssertEqual(profileProblem(dateOfBirthField, isoText(shifted(today, days: 1)), today: today), .date, "tomorrow")
        XCTAssertEqual(profileProblem(dateOfBirthField, isoText(shifted(eighteen, days: 1)), today: today), .tooYoung, "one day short of 18")
        XCTAssertNil(profileProblem(dateOfBirthField, isoText(eighteen), today: today), "18 today")
        XCTAssertNil(profileProblem(dateOfBirthField, germanText(eighteen), today: today))
    }

    func testOtherDetailsMustNotBeBlank() {
        XCTAssertEqual(profileProblem(insuranceField, "", today: today), .required)
        XCTAssertNil(profileProblem(insuranceField, "Example Insurance", today: today))
        let unknown = StorefrontProfileField(key: "favourite_colour", name: "Favourite colour", type: "colour")
        XCTAssertNil(profileProblem(unknown, "blue", today: today), "a type this SDK does not know is text")
    }

    func testTheAddressNeedsTwoCharactersOfEachNameEveryPartAndATwoLetterCountry() {
        let good = AddressDraft(firstName: "Example", lastName: "Patient", street: "street-placeholder", houseNumber: "1", zipCode: "00000", city: "city-placeholder", country: "de")
        XCTAssertEqual(addressProblems(good), [:])
        let bad = AddressDraft(firstName: " J ", lastName: "", street: "  ", houseNumber: "", zipCode: "", city: "", country: "DEU")
        XCTAssertEqual(
            addressProblems(bad),
            [
                firstNameField: .nameTooShort,
                lastNameField: .required,
                streetField: .required,
                houseNumberField: .required,
                zipCodeField: .required,
                cityField: .required,
                countryField: .country,
            ]
        )
        var digits = good
        digits.country = "D1"
        XCTAssertEqual(addressProblems(digits)[countryField], .country)
        XCTAssertEqual(
            AddressDraft(firstName: " Example ", lastName: "Patient ", street: " street-placeholder", houseNumber: "1", zipCode: "00000", city: "city-placeholder ", country: " de").address(),
            StorefrontAddress(firstName: "Example", lastName: "Patient", street: "street-placeholder", houseNumber: "1", zipCode: "00000", city: "city-placeholder", country: "DE"),
            "sent trimmed, the country in capitals"
        )
        XCTAssertEqual(AddressDraft().country, "DE", "the country starts as DE")
    }

    func testANameIsCountedInUnicodeScalarsAsTheServerCountsThem() {
        let good = AddressDraft(firstName: "Example", lastName: "Patient", street: "street-placeholder", houseNumber: "1", zipCode: "00000", city: "city-placeholder", country: "DE")
        var astral = good
        astral.firstName = "\u{1D538}"
        XCTAssertEqual(addressProblems(astral)[firstNameField], .nameTooShort, "one scalar outside the Basic Multilingual Plane")
        var combined = good
        combined.lastName = "e\u{301}"
        XCTAssertNil(addressProblems(combined)[lastNameField], "one character on screen, two scalars")
        astral.firstName = "\u{1D538}\u{1D539}"
        XCTAssertNil(addressProblems(astral)[firstNameField])
    }

    func testThePharmacyAddressMustBeAnAddressAndNotThePatientsOwnMailbox() {
        XCTAssertEqual(pharmacyEmailProblem("", patientEmail: patientEmail), .required)
        XCTAssertEqual(pharmacyEmailProblem("pharmacy", patientEmail: patientEmail), .email)
        for own in [patientEmail, " Patient@Example.com ", "patient+pharmacy@example.com"] {
            XCTAssertEqual(pharmacyEmailProblem(own, patientEmail: patientEmail), .ownAddress, own)
        }
        XCTAssertNil(pharmacyEmailProblem("patient1@example.com", patientEmail: patientEmail), "a look-alike is another mailbox")
        XCTAssertNil(pharmacyEmailProblem("pharmacy@example.org", patientEmail: patientEmail))
    }
}
