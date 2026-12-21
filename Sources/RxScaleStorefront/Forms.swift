import Foundation
import RxScaleQuestionnaire

/// What is wrong with what the patient entered in one field.
enum FieldProblem: Equatable, Hashable, Sendable {
    case required
    case email
    case code

    /// The API refused the code: wrong, expired, used, or void after too many wrong ones.
    case codeRefused
    case nameTooShort
    case country
    case date
    case tooYoung
    case ownAddress

    /// A required text the patient has not confirmed.
    case notConfirmed

    /// The API refused what the field holds.
    case notAccepted

    var text: StorefrontText {
        switch self {
        case .required:
            return .problemRequired
        case .email:
            return .problemEmail
        case .code:
            return .problemCode
        case .codeRefused:
            return .problemCodeRefused
        case .nameTooShort:
            return .problemNameTooShort
        case .country:
            return .problemCountry
        case .date:
            return .problemDate
        case .tooYoung:
            return .problemTooYoung
        case .ownAddress:
            return .problemOwnAddress
        case .notConfirmed:
            return .problemNotConfirmed
        case .notAccepted:
            return .problemNotAccepted
        }
    }
}

/// The fields of the delivery address, named as the API names them.
let firstNameField = "first_name"
let lastNameField = "last_name"
let streetField = "street"
let houseNumberField = "house_number"
let zipCodeField = "zip_code"
let cityField = "city"
let countryField = "country"

/// The delivery address as the patient types it. Its text forms leave out every part.
struct AddressDraft: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var firstName = ""
    var lastName = ""
    var street = ""
    var houseNumber = ""
    var zipCode = ""
    var city = ""
    var country = "DE"

    /// The fields in the order the screen shows them.
    static let fields = [firstNameField, lastNameField, streetField, houseNumberField, zipCodeField, cityField, countryField]

    subscript(field: String) -> String {
        get {
            switch field {
            case firstNameField:
                return firstName
            case lastNameField:
                return lastName
            case streetField:
                return street
            case houseNumberField:
                return houseNumber
            case zipCodeField:
                return zipCode
            case cityField:
                return city
            case countryField:
                return country
            default:
                return ""
            }
        }
        set {
            switch field {
            case firstNameField:
                firstName = newValue
            case lastNameField:
                lastName = newValue
            case streetField:
                street = newValue
            case houseNumberField:
                houseNumber = newValue
            case zipCodeField:
                zipCode = newValue
            case cityField:
                city = newValue
            case countryField:
                country = newValue
            default:
                break
            }
        }
    }

    /// The address to send: every part trimmed, the country in capitals.
    func address() -> StorefrontAddress {
        StorefrontAddress(
            firstName: trimmed(firstName),
            lastName: trimmed(lastName),
            street: trimmed(street),
            houseNumber: trimmed(houseNumber),
            zipCode: trimmed(zipCode),
            city: trimmed(city),
            country: trimmed(country).uppercased()
        )
    }

    var description: String {
        "AddressDraft(\(redacted))"
    }

    var debugDescription: String {
        description
    }

    var customMirror: Mirror {
        Mirror(self, children: ["address": redacted], displayStyle: .struct)
    }
}

/// `text` without the white space and line breaks around it.
func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}

private let questionTypesWithFiles: Set<String> = ["file", "signaturepad"]

/// Whether the questionnaire `model` has a file or a signature question anywhere: in a page, a
/// panel, a dynamic panel's template or a matrix column, as `type` or `cellType` in any case. The
/// storefront takes no file answers, so such a questionnaire cannot be answered.
func asksForFiles(_ model: RxJSON) -> Bool {
    switch model {
    case .object(let values):
        for key in ["type", "cellType"] {
            if case .string(let type)? = values[key], questionTypesWithFiles.contains(type.lowercased()) {
                return true
            }
        }
        return values.values.contains { asksForFiles($0) }
    case .array(let values):
        return values.contains { asksForFiles($0) }
    case .null, .bool, .number, .string:
        return false
    }
}

/// An email address the patient typed: something before an `@`, and a dot after it.
func emailProblem(_ value: String) -> FieldProblem? {
    let address = trimmed(value)
    if address.isEmpty {
        return .required
    }
    return matches(address, emailPattern) ? nil : .email
}

private let emailPattern = try! NSRegularExpression(pattern: "^\\S+@\\S+\\.\\S+$")

private func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
    pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
}

/// The code from the email: exactly six ASCII digits, the white space around them not counted.
func codeProblem(_ value: String) -> FieldProblem? {
    let code = trimmed(value)
    let digits = code.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
    return code.unicodeScalars.count == 6 && digits ? nil : .code
}

/// A day of the Gregorian calendar, as a date of birth is typed: no time, no time zone.
struct StorefrontDay: Comparable, Equatable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    /// The day, when it is one: a month from 1 to 12 and a day of that month.
    init?(year: Int, month: Int, day: Int) {
        guard (0...9999).contains(year), (1...12).contains(month), day >= 1, day <= daysIn(month: month, year: year) else {
            return nil
        }
        self.year = year
        self.month = month
        self.day = day
    }

    /// `YYYY-MM-DD`.
    var iso: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Today on the device, in its time zone.
    static func today() -> StorefrontDay {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return StorefrontDay(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1)
            ?? StorefrontDay(year: 2000, month: 1, day: 1)!
    }

    static func < (lhs: StorefrontDay, rhs: StorefrontDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// Whole years from `self` to `later`.
    func years(until later: StorefrontDay) -> Int {
        let birthdayPassed = (later.month, later.day) >= (month, day)
        return later.year - year - (birthdayPassed ? 0 : 1)
    }
}

private func daysIn(month: Int, year: Int) -> Int {
    switch month {
    case 2:
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return leap ? 29 : 28
    case 4, 6, 9, 11:
        return 30
    default:
        return 31
    }
}

private let isoDatePattern = try! NSRegularExpression(pattern: "^([0-9]{4})-([0-9]{2})-([0-9]{2})$")
private let germanDatePattern = try! NSRegularExpression(pattern: "^([0-9]{1,2})\\.([0-9]{1,2})\\.([0-9]{4})$")

/// The numbers of the groups of `pattern` in `text`, when it matches.
private func numbers(_ text: String, _ pattern: NSRegularExpression) -> [Int]? {
    guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
        return nil
    }
    var values: [Int] = []
    for index in 1..<match.numberOfRanges {
        guard let range = Range(match.range(at: index), in: text), let value = Int(text[range]) else {
            return nil
        }
        values.append(value)
    }
    return values
}

/// A date typed as `YYYY-MM-DD` or `D.M.YYYY`, when it is a day of the calendar.
func typedDay(_ value: String) -> StorefrontDay? {
    let text = trimmed(value)
    if let parts = numbers(text, isoDatePattern), parts.count == 3 {
        return StorefrontDay(year: parts[0], month: parts[1], day: parts[2])
    }
    if let parts = numbers(text, germanDatePattern), parts.count == 3 {
        return StorefrontDay(year: parts[2], month: parts[1], day: parts[0])
    }
    return nil
}

/// A date typed as `YYYY-MM-DD` or `D.M.YYYY`, as `YYYY-MM-DD`; `nil` when it is no date.
func isoDate(_ value: String) -> String? {
    typedDay(value)?.iso
}

/// The age from which the API takes a request with a date of birth.
private let minimumAgeYears = 18

/// The type of a profile field that holds a date of birth.
let dateOfBirthType = "date_of_birth"

/// The type of a profile field that holds a phone number.
let phoneNumberType = "phone_number"

/// A detail the storefront asks for: never blank; a date of birth a readable date, not in the
/// future, of a patient who is 18 on `today`.
func profileProblem(_ field: StorefrontProfileField, _ value: String, today: StorefrontDay) -> FieldProblem? {
    if trimmed(value).isEmpty {
        return .required
    }
    guard field.type == dateOfBirthType else {
        return nil
    }
    guard let born = typedDay(value), born <= today else {
        return .date
    }
    return born.years(until: today) < minimumAgeYears ? .tooYoung : nil
}

/// The value of a profile field as it is sent: trimmed, a date of birth as `YYYY-MM-DD`.
func profileValue(_ field: StorefrontProfileField, _ value: String) -> String {
    if field.type == dateOfBirthType, let iso = isoDate(value) {
        return iso
    }
    return trimmed(value)
}

/// The API takes names of at least this many characters (Unicode scalars), white space around them
/// not counted.
private let minimumNameLength = 2

/// The address's problems by field: names of at least 2 characters, every part, a two-letter
/// country.
func addressProblems(_ address: AddressDraft) -> [String: FieldProblem] {
    var problems: [String: FieldProblem] = [:]
    for field in [firstNameField, lastNameField] {
        let name = trimmed(address[field])
        if name.isEmpty {
            problems[field] = .required
        } else if name.unicodeScalars.count < minimumNameLength {
            problems[field] = .nameTooShort
        }
    }
    for field in [streetField, houseNumberField, zipCodeField, cityField] where trimmed(address[field]).isEmpty {
        problems[field] = .required
    }
    let country = trimmed(address.country)
    if country.isEmpty {
        problems[countryField] = .required
    } else if country.unicodeScalars.count != 2 || !country.unicodeScalars.allSatisfy(isASCIILetter) {
        problems[countryField] = .country
    }
    return problems
}

private func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
    (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
}

/// The pharmacy's email address: an address, and not the patient's own mailbox, which is the same
/// address in any case and with or without a `+tag`.
func pharmacyEmailProblem(_ value: String, patientEmail: String) -> FieldProblem? {
    if let problem = emailProblem(value) {
        return problem
    }
    return mailbox(value) == mailbox(patientEmail) ? .ownAddress : nil
}

private func mailbox(_ email: String) -> String {
    let address = trimmed(email).lowercased()
    guard let at = address.firstIndex(of: "@") else {
        return address
    }
    let local = address[..<at]
    let user = local.firstIndex(of: "+").map { local[..<$0] } ?? local
    return String(user) + String(address[at...])
}
