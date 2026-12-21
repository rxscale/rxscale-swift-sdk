import Foundation
import RxScaleQuestionnaire

/// What a storefront offers, as set up in the RxScale admin: everything the patient's request form
/// needs.
public struct StorefrontConfigurator: Equatable, Hashable, Sendable {
    /// The storefront's slug.
    public var slug: String

    /// The storefront's name, for the patient.
    public var displayName: String

    /// Where patients ask about their requests; `nil` without one.
    public var supportEmail: String?

    /// Where the storefront sends patients after paying; `nil` without one.
    public var continueURL: URL?

    /// Payments are test payments: no money is taken.
    public var isTestMode: Bool

    /// What the patient pays for the doctor's review.
    public var reviewFee: StorefrontMoney

    /// The questionnaire the patient answers.
    public var questionnaire: StorefrontQuestionnaire

    /// The texts the patient confirms before paying, in the order to show.
    public var acknowledgments: [StorefrontAcknowledgment]

    /// Further details the storefront asks for, in the order to show.
    public var profileFields: [StorefrontProfileField]

    public init(
        slug: String,
        displayName: String,
        supportEmail: String?,
        continueURL: URL?,
        isTestMode: Bool,
        reviewFee: StorefrontMoney,
        questionnaire: StorefrontQuestionnaire,
        acknowledgments: [StorefrontAcknowledgment],
        profileFields: [StorefrontProfileField]
    ) {
        self.slug = slug
        self.displayName = displayName
        self.supportEmail = supportEmail
        self.continueURL = continueURL
        self.isTestMode = isTestMode
        self.reviewFee = reviewFee
        self.questionnaire = questionnaire
        self.acknowledgments = acknowledgments
        self.profileFields = profileFields
    }
}

/// An amount of money: `amount` in the currency's minor unit (cents), `currency` its ISO 4217 code.
public struct StorefrontMoney: Equatable, Hashable, Sendable {
    public var amount: Int
    public var currency: String

    public init(amount: Int, currency: String) {
        self.amount = amount
        self.currency = currency
    }
}

/// The storefront's questionnaire: the SurveyJS `model` and `theme` (`nil` without one).
///
/// Its text forms leave out `model` and `theme`: a model holds the questionnaire's whole content,
/// which has no place in a log.
public struct StorefrontQuestionnaire: Equatable, Hashable, Sendable {
    public var model: [String: RxJSON]
    public var theme: [String: RxJSON]?

    public init(model: [String: RxJSON], theme: [String: RxJSON]?) {
        self.model = model
        self.theme = theme
    }
}

extension StorefrontQuestionnaire: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "StorefrontQuestionnaire(model: <redacted>, theme: \(theme == nil ? "nil" : "<redacted>"))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: ["model": redacted, "theme": theme == nil ? "nil" : redacted],
            displayStyle: .struct
        )
    }
}

/// A text the patient confirms before paying.
public struct StorefrontAcknowledgment: Equatable, Hashable, Sendable {
    /// What the text is about, as set in the RxScale admin.
    public var key: String

    /// The patient must confirm it before paying.
    public var isRequired: Bool

    /// The exact wording shown: send it in `StorefrontRequest.acceptedTextUids` when the patient
    /// confirmed it. A new wording gets a new uid.
    public var textUid: String

    /// The wording's version.
    public var version: Int

    /// The wording.
    public var body: String

    public init(key: String, isRequired: Bool, textUid: String, version: Int, body: String) {
        self.key = key
        self.isRequired = isRequired
        self.textUid = textUid
        self.version = version
        self.body = body
    }
}

/// A detail the storefront asks the patient for, sent in `StorefrontRequest.profileFields` under
/// `key`.
public struct StorefrontProfileField: Equatable, Hashable, Sendable {
    public var key: String

    /// The field's label, as set in the RxScale admin.
    public var name: String

    /// What the field holds, as the API names it: `date_of_birth` (a date as `YYYY-MM-DD`),
    /// `phone_number`, `name`, `last_name`, `gender` or `string`. Other values may come in later
    /// versions of the API; ask for them as text.
    public var type: String

    public init(key: String, name: String, type: String) {
        self.key = key
        self.name = name
        self.type = type
    }
}

/// One request for a doctor's review, paid for at `SubmittedRequest.checkoutURL`.
///
/// Its text forms leave out everything the patient entered.
public struct StorefrontRequest: Equatable, Hashable, Sendable {
    /// What `StorefrontClient.confirm(email:code:)` returned for the patient's email address. The
    /// request is filed under that address.
    public var verificationToken: String

    /// The answers to the configurator's questionnaire, as SurveyJS gives them. They must not
    /// contain files: the storefront takes no file answers.
    public var questionnaireAnswers: [String: RxJSON]

    /// Where the signed prescription is sent. It must not be the patient's own email address.
    public var pharmacyEmail: String

    /// The patient's home address.
    public var deliveryAddress: StorefrontAddress

    /// The medicines the patient asks for, in order; none leaves the whole prescription to the
    /// doctor.
    public var lines: [StorefrontLine]

    /// `StorefrontAcknowledgment.textUid` of every text the patient confirmed.
    public var acceptedTextUids: [String]

    /// The patient's answer to each `StorefrontProfileField`, by its key.
    public var profileFields: [String: String]

    public init(
        verificationToken: String,
        questionnaireAnswers: [String: RxJSON],
        pharmacyEmail: String,
        deliveryAddress: StorefrontAddress,
        lines: [StorefrontLine] = [],
        acceptedTextUids: [String] = [],
        profileFields: [String: String] = [:]
    ) {
        self.verificationToken = verificationToken
        self.questionnaireAnswers = questionnaireAnswers
        self.pharmacyEmail = pharmacyEmail
        self.deliveryAddress = deliveryAddress
        self.lines = lines
        self.acceptedTextUids = acceptedTextUids
        self.profileFields = profileFields
    }
}

extension StorefrontRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let fields = [
            "verificationToken: \(redacted)",
            "questionnaireAnswers: \(redacted)",
            "pharmacyEmail: \(redacted)",
            "deliveryAddress: \(redacted)",
            "lines: \(lines.count)",
            "acceptedTextUids: \(acceptedTextUids)",
            "profileFields: \(redacted)",
        ]
        return "StorefrontRequest(" + fields.joined(separator: ", ") + ")"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "verificationToken": redacted,
                "questionnaireAnswers": redacted,
                "pharmacyEmail": redacted,
                "deliveryAddress": redacted,
                "lines": lines.count,
                "acceptedTextUids": acceptedTextUids,
                "profileFields": redacted,
            ],
            displayStyle: .struct
        )
    }
}

/// The patient's home address. `country` is a two-letter code such as `DE`. Its text forms leave
/// out every part.
public struct StorefrontAddress: Equatable, Hashable, Sendable {
    public var firstName: String
    public var lastName: String
    public var street: String
    public var houseNumber: String
    public var zipCode: String
    public var city: String
    public var country: String

    public init(
        firstName: String,
        lastName: String,
        street: String,
        houseNumber: String,
        zipCode: String,
        city: String,
        country: String
    ) {
        self.firstName = firstName
        self.lastName = lastName
        self.street = street
        self.houseNumber = houseNumber
        self.zipCode = zipCode
        self.city = city
        self.country = country
    }
}

extension StorefrontAddress: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "StorefrontAddress(\(redacted))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["address": redacted], displayStyle: .struct)
    }
}

/// A medicine the patient asks the doctor to consider: `medicationText` in their own words, a
/// `quantity` from 1 to 999 in `unit` (such as `Stück`, `Packung`, `g` or `ml`), and optionally a
/// `dosage`, the `singleDose` and the `dailyDose` in their own words. Its text forms leave out the
/// patient's words.
public struct StorefrontLine: Equatable, Hashable, Sendable {
    public var medicationText: String
    public var quantity: Int
    public var unit: String
    public var dosage: String?
    public var singleDose: String?
    public var dailyDose: String?

    public init(
        medicationText: String,
        quantity: Int,
        unit: String,
        dosage: String? = nil,
        singleDose: String? = nil,
        dailyDose: String? = nil
    ) {
        self.medicationText = medicationText
        self.quantity = quantity
        self.unit = unit
        self.dosage = dosage
        self.singleDose = singleDose
        self.dailyDose = dailyDose
    }
}

extension StorefrontLine: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "StorefrontLine(medicationText: \(redacted), quantity: \(quantity), unit: \(unit), …)"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: ["medicationText": redacted, "quantity": quantity, "unit": unit],
            displayStyle: .struct
        )
    }
}

/// A request that was submitted: the patient pays at `checkoutURL`, and `trackingToken` reads its
/// `StorefrontClient.status(trackingToken:)`. Both are credentials: keep them out of logs. Its text
/// forms leave them out.
public struct SubmittedRequest: Equatable, Hashable, Sendable {
    public var checkoutURL: URL
    public var trackingToken: String

    public init(checkoutURL: URL, trackingToken: String) {
        self.checkoutURL = checkoutURL
        self.trackingToken = trackingToken
    }
}

extension SubmittedRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "SubmittedRequest(checkoutURL: \(redacted), trackingToken: \(redacted))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["checkoutURL": redacted, "trackingToken": redacted], displayStyle: .struct)
    }
}

/// How far a request has come, when it was submitted, and where its prescription goes.
public struct StorefrontRequestStatus: Equatable, Hashable, Sendable {
    public var status: StorefrontStatus
    public var submittedAt: Date
    public var destination: StorefrontDestination

    public init(status: StorefrontStatus, submittedAt: Date, destination: StorefrontDestination) {
        self.status = status
        self.submittedAt = submittedAt
        self.destination = destination
    }
}

extension StorefrontRequestStatus: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "StorefrontRequestStatus(status: \(status), submittedAt: \(submittedAt), destination: \(destination))"
    }

    public var debugDescription: String {
        description
    }
}

/// How far a request has come.
public enum StorefrontStatus: Equatable, Hashable, Sendable, CaseIterable {
    /// The payment has not arrived yet.
    case awaitingPayment

    /// The payment did not go through, expired or was cancelled: no money was taken.
    case paymentFailed

    /// The fee is paid; the request is on its way to a doctor.
    case awaitingReview

    /// A doctor has the request.
    case inReview

    /// A prescription was issued and sent to the pharmacy.
    case signed

    /// The doctor decided not to prescribe.
    case declined

    /// The fee was refunded.
    case refunded

    /// The payment arrived but the request did not reach a doctor: the patient should contact the
    /// storefront.
    case needsAttention

    /// A state this SDK version does not know yet. The request goes on; show it as being processed.
    case unknown
}

/// The pharmacy address a request's prescription is sent to: `pharmacyEmail` (`nil` while none is
/// set), and whether the patient `canChange` it with
/// `StorefrontClient.setDestinationPharmacyEmail(trackingToken:email:)`. Its text forms leave out
/// the address.
public struct StorefrontDestination: Equatable, Hashable, Sendable {
    public var pharmacyEmail: String?
    public var canChange: Bool

    public init(pharmacyEmail: String?, canChange: Bool) {
        self.pharmacyEmail = pharmacyEmail
        self.canChange = canChange
    }
}

extension StorefrontDestination: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "StorefrontDestination(pharmacyEmail: \(pharmacyEmail == nil ? "nil" : redacted), canChange: \(canChange))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: ["pharmacyEmail": pharmacyEmail == nil ? "nil" : redacted, "canChange": canChange],
            displayStyle: .struct
        )
    }
}

/// What the text forms show in place of what the patient entered and of a credential.
let redacted = "<redacted>"
