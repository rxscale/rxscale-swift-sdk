import Foundation
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleQuestionnaire

/// `GET …/configurator`. Unknown fields are ignored.
struct ConfiguratorWire: Decodable {
    let slug: String
    let displayName: String
    let supportEmail: String?
    let continueURL: String?
    let paymentMode: String?
    let reviewFee: MoneyWire
    let questionnaire: StorefrontQuestionnaireWire
    let acknowledgments: [AcknowledgmentWire]
    let profileFields: [ProfileFieldWire]

    private enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case supportEmail = "support_email"
        case continueURL = "continue_url"
        case paymentMode = "payment_mode"
        case reviewFee = "review_fee"
        case questionnaire
        case acknowledgments
        case profileFields = "profile_fields"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        displayName = try container.decode(String.self, forKey: .displayName)
        supportEmail = try container.decodeIfPresent(String.self, forKey: .supportEmail)
        continueURL = try container.decodeIfPresent(String.self, forKey: .continueURL)
        paymentMode = try container.decodeIfPresent(String.self, forKey: .paymentMode)
        reviewFee = try container.decode(MoneyWire.self, forKey: .reviewFee)
        questionnaire = try container.decode(StorefrontQuestionnaireWire.self, forKey: .questionnaire)
        acknowledgments = try container.decodeIfPresent([AcknowledgmentWire].self, forKey: .acknowledgments) ?? []
        profileFields = try container.decodeIfPresent([ProfileFieldWire].self, forKey: .profileFields) ?? []
    }

    /// The configurator; `nil` when its questionnaire has no model to show.
    func model() -> StorefrontConfigurator? {
        guard case .object(let model)? = questionnaire.model else {
            return nil
        }
        var theme: [String: RxJSON]?
        if case .object(let values)? = questionnaire.theme {
            theme = values
        }
        return StorefrontConfigurator(
            slug: slug,
            displayName: displayName,
            supportEmail: supportEmail,
            continueURL: continueURL.flatMap { URL(string: $0) },
            isTestMode: paymentMode == "test",
            reviewFee: StorefrontMoney(amount: reviewFee.amount, currency: reviewFee.currency),
            questionnaire: StorefrontQuestionnaire(model: model, theme: theme),
            acknowledgments: acknowledgments.map { wire in
                StorefrontAcknowledgment(
                    key: wire.key,
                    isRequired: wire.isRequired,
                    textUid: wire.textUid,
                    version: wire.version,
                    body: wire.body
                )
            },
            profileFields: profileFields.map { wire in
                StorefrontProfileField(key: wire.key, name: wire.name, type: wire.type)
            }
        )
    }
}

struct MoneyWire: Decodable {
    let amount: Int
    let currency: String
}

struct StorefrontQuestionnaireWire: Decodable {
    let model: RxJSON?
    let theme: RxJSON?
}

struct AcknowledgmentWire: Decodable {
    let key: String
    let isRequired: Bool
    let textUid: String
    let version: Int
    let body: String

    private enum CodingKeys: String, CodingKey {
        case key = "acknowledgment_key"
        case isRequired = "is_required"
        case textUid = "acknowledgment_text_uid"
        case version
        case body
    }
}

struct ProfileFieldWire: Decodable {
    let key: String
    let name: String
    let type: String

    private enum CodingKeys: String, CodingKey {
        case key = "field_key"
        case name = "field_name"
        case type = "field_type"
    }
}

/// The answer of `POST …/verifications/confirm`.
struct ConfirmedWire: Decodable {
    let verificationToken: String?

    private enum CodingKeys: String, CodingKey {
        case verificationToken = "verification_token"
    }
}

/// The `201` of `POST …/requests`.
struct CreatedWire: Decodable {
    let checkoutURL: String?
    let trackingToken: String?

    private enum CodingKeys: String, CodingKey {
        case checkoutURL = "checkout_url"
        case trackingToken = "tracking_token"
    }
}

/// `GET …/requests/{tracking_token}`.
struct StatusWire: Decodable {
    let status: String
    let submittedAt: Int64
    let pharmacyEmail: String?
    let change: String?

    private enum CodingKeys: String, CodingKey {
        case status
        case submittedAt = "submitted_at"
        case pharmacyEmail = "destination_pharmacy_email"
        case change
    }

    /// The status; `nil` for a submission time no calendar can hold, which the SDK cannot read.
    func model() -> StorefrontRequestStatus? {
        // `Date` holds any number of seconds without failing; the other platform's clock stops at
        // this many seconds either way, so both refuse the same answers.
        guard (-latestReadableSecond...latestReadableSecond).contains(submittedAt) else {
            return nil
        }
        return StorefrontRequestStatus(
            status: storefrontStatus(of: status),
            submittedAt: Date(timeIntervalSince1970: TimeInterval(submittedAt)),
            destination: DestinationWire(pharmacyEmail: pharmacyEmail, change: change).model()
        )
    }
}

/// The most seconds from 1970 a submission time can be, before or after.
let latestReadableSecond: Int64 = 31_556_889_864_403_199

/// The answer of `PATCH …/destination-pharmacy-email`, and the same fields of a status.
struct DestinationWire: Decodable {
    let pharmacyEmail: String?
    let change: String?

    init(pharmacyEmail: String?, change: String?) {
        self.pharmacyEmail = pharmacyEmail
        self.change = change
    }

    private enum CodingKeys: String, CodingKey {
        case pharmacyEmail = "destination_pharmacy_email"
        case change
    }

    func model() -> StorefrontDestination {
        StorefrontDestination(pharmacyEmail: pharmacyEmail, canChange: change == "allowed")
    }
}

/// The API's name of a state; one this SDK version does not know is `.unknown`.
func storefrontStatus(of value: String) -> StorefrontStatus {
    switch value {
    case "awaiting_payment":
        return .awaitingPayment
    case "payment_failed":
        return .paymentFailed
    case "awaiting_review":
        return .awaitingReview
    case "in_review":
        return .inReview
    case "signed":
        return .signed
    case "declined":
        return .declined
    case "refunded":
        return .refunded
    case "needs_attention":
        return .needsAttention
    default:
        return .unknown
    }
}

extension StorefrontRequest {
    /// The body of a request, with exactly the keys the API accepts: it refuses any other. Optional
    /// fields of a medicine are left out when unset. The keys are sorted, so the same request always
    /// gives the same bytes.
    func body() -> Data {
        let address: [String: RxJSON] = [
            "first_name": .string(deliveryAddress.firstName),
            "last_name": .string(deliveryAddress.lastName),
            "street": .string(deliveryAddress.street),
            "house_number": .string(deliveryAddress.houseNumber),
            "zip_code": .string(deliveryAddress.zipCode),
            "city": .string(deliveryAddress.city),
            "country": .string(deliveryAddress.country),
        ]
        let medicines: [RxJSON] = lines.map { line in
            var fields: [String: RxJSON] = [
                "medication_text": .string(line.medicationText),
                "quantity": .number(Double(line.quantity)),
                "unit": .string(line.unit),
            ]
            if let dosage = line.dosage {
                fields["dosage"] = .string(dosage)
            }
            if let singleDose = line.singleDose {
                fields["single_dose"] = .string(singleDose)
            }
            if let dailyDose = line.dailyDose {
                fields["daily_dose"] = .string(dailyDose)
            }
            return .object(fields)
        }
        let body: [String: RxJSON] = [
            "verification_token": .string(verificationToken),
            "questionnaire_answers": .object(questionnaireAnswers),
            "pharmacy_email": .string(pharmacyEmail),
            "delivery_address": .object(address),
            "lines": .array(medicines),
            "accepted_text_uids": .array(acceptedTextUids.map { RxJSON.string($0) }),
            "profile_fields": .object(profileFields.mapValues { RxJSON.string($0) }),
        ]
        return RxJSON.object(body).encodedData
    }
}

/// A JSON object of texts as a request body, its keys sorted.
func jsonBody(_ fields: [String: String]) -> Data {
    RxJSON.object(fields.mapValues { RxJSON.string($0) }).encodedData
}

/// `value`, unless it is missing or empty: then the answer with `status` cannot be used.
func requiredValue(_ value: String?, status: Int) throws -> String {
    guard let value = value, !value.isEmpty else {
        throw RxError.server(status: status)
    }
    return value
}
