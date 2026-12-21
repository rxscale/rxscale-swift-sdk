#if os(iOS)
import SwiftUI
import UIKit
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleUI

/// The logo's height in the storefront's header; its width follows the image.
private let logoHeight: CGFloat = 28

/// The header's height, with the back button and the logo.
private let headerHeight: CGFloat = 56

/// The widest the steps' content gets.
private let contentWidth: CGFloat = 560

/// The storefront flow's screen for `flow`, in the app's theme. `questionnaire` shows the
/// questionnaire step, which brings its own header.
///
/// As on the SDK's other screens, the content is a container that carries the step's identifier,
/// inside a scroll view: an identifier the app sets on `RxStorefrontView` names the scroll view, so
/// it cannot replace this one. On the questionnaire step the scroll view does not scroll; the page
/// scrolls itself.
struct StorefrontScreen<Questionnaire: View>: View {
    @ObservedObject var flow: StorefrontFlow
    let questionnaire: (StorefrontQuestionnaire, Locale) -> Questionnaire

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleLogo) private var logo
    @Environment(\.rxScaleFont) private var font
    @Environment(\.locale) private var locale

    var body: some View {
        let state = flow.state
        let onQuestionnaire = state.step == .questionnaire
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    if onQuestionnaire {
                        if let content = state.configurator?.questionnaire {
                            questionnaire(content, locale)
                        }
                    } else {
                        header(state)
                        Rectangle()
                            .fill(colors.border)
                            .frame(height: 1)
                            .accessibilityHidden(true)
                        // The states without a form sit in the middle of what is left below the header.
                        stepContent(state, height: max(geometry.size.height - headerHeight - 1, 0))
                    }
                }
                .frame(width: geometry.size.width)
                .frame(minHeight: geometry.size.height, maxHeight: onQuestionnaire ? geometry.size.height : .infinity, alignment: .top)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(StorefrontIdentifier.state(state.step))
            }
            .scrollDisabled(onQuestionnaire)
            .scrollDismissesKeyboard(.interactively)
        }
        // The questionnaire's page moves its own content above the keyboard.
        .ignoresSafeArea(onQuestionnaire ? .keyboard : [])
        .background {
            colors.background.ignoresSafeArea()
        }
    }

    private func header(_ state: StorefrontState) -> some View {
        HStack(spacing: 4) {
            if flow.canGoBack {
                Button {
                    flow.back()
                } label: {
                    Text(storefrontText(.back))
                        .font(storefrontFont(font, style: .body, weight: .medium))
                        .foregroundStyle(colors.text)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                }
                .disabled(state.busy)
                .accessibilityIdentifier(StorefrontIdentifier.back)
            }
            if let logo = logo {
                logo.image
                    .resizable()
                    .scaledToFit()
                    .frame(height: logoHeight)
                    .accessibilityLabel(Text(logo.accessibilityLabel))
                    .accessibilityIdentifier(StorefrontIdentifier.logo)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: headerHeight)
    }

    @ViewBuilder
    private func stepContent(_ state: StorefrontState, height: CGFloat) -> some View {
        switch state.step {
        case .loading:
            centered(height: height) {
                ProgressView()
                    .tint(colors.primary)
                    .accessibilityIdentifier(StorefrontIdentifier.progress)
                Text(storefrontText(.loading))
                    .font(storefrontFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .accessibilityIdentifier(StorefrontIdentifier.status)
            }
        case .loadFailed:
            centered(height: height) {
                outcome(.loadFailed, loadFailedMessage(state.loadProblem))
                PrimaryButton(title: storefrontText(.tryAgain), identifier: StorefrontIdentifier.tryAgain, enabled: !state.busy) {
                    flow.tryAgain()
                }
                .padding(.top, 20)
            }
        case .unavailable:
            centered(height: height) {
                outcome(.unavailable, .unavailableMessage)
            }
        case .refused:
            centered(height: height) {
                outcome(.unavailable, .refusedMessage)
            }
        case .questionnaire:
            EmptyView()
        case .email, .code, .details, .address, .review, .payment, .status:
            VStack(alignment: .leading, spacing: 0) {
                form(state)
            }
            .frame(maxWidth: contentWidth, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func form(_ state: StorefrontState) -> some View {
        switch state.step {
        case .email:
            emailStep(state)
        case .code:
            codeStep(state)
        case .details:
            detailsStep(state)
        case .address:
            addressStep(state)
        case .review:
            reviewStep(state)
        case .payment:
            paymentStep(state)
        case .status:
            statusStep(state)
        case .loading, .loadFailed, .unavailable, .refused, .questionnaire:
            EmptyView()
        }
    }

    private func centered<Content: View>(height: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 16) {
            content()
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: height)
    }

    /// A state without a form: what happened, and what it means.
    private func outcome(_ headline: StorefrontText, _ message: StorefrontText) -> some View {
        VStack(spacing: 4) {
            Text(storefrontText(headline))
                .font(storefrontFont(font, style: .headline, weight: .medium))
                .foregroundStyle(colors.text)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(StorefrontIdentifier.status)
            Text(storefrontText(message))
                .font(storefrontFont(font, style: .subheadline, weight: .regular))
                .foregroundStyle(colors.textSecondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier(StorefrontIdentifier.statusDetail)
        }
    }

    private func title(_ title: StorefrontText, text: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(storefrontText(title))
                .font(storefrontFont(font, style: .title2, weight: .bold))
                .foregroundStyle(colors.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(StorefrontIdentifier.title)
            if let text = text {
                Text(text)
                    .font(storefrontFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(StorefrontIdentifier.text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private func emailStep(_ state: StorefrontState) -> some View {
        title(.emailTitle, text: storefrontText(.emailText))
        StorefrontField(
            label: storefrontText(.emailLabel),
            text: Binding(get: { flow.state.email }, set: { flow.setEmail($0) }),
            identifier: StorefrontIdentifier.email,
            problem: state.problems[emailField],
            keyboard: .emailAddress,
            contentType: .emailAddress,
            capitalization: .never
        )
        notice(state.notice)
        // Back on this step with the address confirmed already: it goes on without a new code.
        PrimaryButton(
            title: storefrontText(state.emailConfirmed ? .continueButton : .sendCode),
            identifier: StorefrontIdentifier.sendCode,
            enabled: !state.busy
        ) {
            flow.sendCode()
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func codeStep(_ state: StorefrontState) -> some View {
        title(.codeTitle, text: storefrontText(.codeText, trimmed(state.email)))
        StorefrontField(
            label: storefrontText(.codeLabel),
            text: Binding(get: { flow.state.code }, set: { flow.setCode($0) }),
            identifier: StorefrontIdentifier.code,
            problem: state.problems[codeField],
            keyboard: .numberPad,
            contentType: .oneTimeCode,
            capitalization: .never
        )
        notice(state.notice)
        PrimaryButton(title: storefrontText(.confirm), identifier: StorefrontIdentifier.confirm, enabled: !state.busy) {
            flow.confirmCode()
        }
        .padding(.top, 16)
        SecondaryButton(title: storefrontText(.resend), identifier: StorefrontIdentifier.resend, enabled: !state.busy) {
            flow.resendCode()
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func detailsStep(_ state: StorefrontState) -> some View {
        title(.detailsTitle, text: storefrontText(.detailsText))
        ForEach(state.configurator?.profileFields ?? [], id: \.key) { field in
            StorefrontField(
                label: field.name,
                text: Binding(get: { flow.state.profile[field.key] ?? "" }, set: { flow.setProfile(field.key, $0) }),
                identifier: StorefrontIdentifier.profile(field.key),
                problem: state.problems[profileFieldKey(field.key)],
                hint: field.type == dateOfBirthType ? storefrontText(.dateHint) : nil,
                keyboard: field.type == phoneNumberType ? .phonePad : .default,
                contentType: field.type == phoneNumberType ? .telephoneNumber : nil,
                capitalization: field.type == dateOfBirthType ? .never : .sentences
            )
            .padding(.bottom, 8)
        }
        notice(state.notice)
        PrimaryButton(title: storefrontText(.continueButton), identifier: StorefrontIdentifier.continueButton, enabled: !state.busy) {
            flow.continueDetails()
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func addressStep(_ state: StorefrontState) -> some View {
        title(.addressTitle, text: storefrontText(.addressText))
        ForEach(AddressDraft.fields, id: \.self) { field in
            StorefrontField(
                label: storefrontText(addressLabel(field)),
                text: Binding(get: { flow.state.address[field] }, set: { flow.setAddress(field, $0) }),
                identifier: StorefrontIdentifier.address(field),
                problem: state.problems[field],
                keyboard: addressKeyboard(field),
                contentType: addressContentType(field),
                capitalization: field == countryField || field == zipCodeField ? .characters : .words
            )
            .padding(.bottom, 8)
        }
        Text(storefrontText(.pharmacyText))
            .font(storefrontFont(font, style: .subheadline, weight: .regular))
            .foregroundStyle(colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 8)
        StorefrontField(
            label: storefrontText(.pharmacyEmail),
            text: Binding(get: { flow.state.pharmacyEmail }, set: { flow.setPharmacyEmail($0) }),
            identifier: StorefrontIdentifier.pharmacyEmail,
            problem: state.problems[pharmacyEmailField],
            keyboard: .emailAddress,
            contentType: nil,
            capitalization: .never
        )
        notice(state.notice)
        PrimaryButton(title: storefrontText(.continueButton), identifier: StorefrontIdentifier.continueButton, enabled: !state.busy) {
            flow.continueAddress()
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func reviewStep(_ state: StorefrontState) -> some View {
        if let configurator = state.configurator {
            let fee = formatMoney(configurator.reviewFee, locale: locale)
            title(.reviewTitle, text: storefrontText(.reviewText))
            Text(storefrontText(.fee, fee))
                .font(storefrontFont(font, style: .headline, weight: .medium))
                .foregroundStyle(colors.text)
                .accessibilityIdentifier(StorefrontIdentifier.fee)
            if configurator.isTestMode {
                testMode
                    .padding(.top, 4)
            }
            ForEach(Array(configurator.acknowledgments.enumerated()), id: \.element.textUid) { index, acknowledgment in
                StorefrontAcknowledgmentRow(
                    acknowledgment: acknowledgment,
                    checked: state.accepted.contains(acknowledgment.textUid),
                    problem: state.problems[acknowledgmentKey(acknowledgment.textUid)],
                    enabled: !state.busy,
                    identifier: StorefrontIdentifier.acknowledgment(index)
                ) {
                    flow.toggleAcknowledgment(acknowledgment.textUid)
                }
                .padding(.top, index == 0 ? 16 : 8)
            }
            notice(state.notice)
            PrimaryButton(title: storefrontText(.pay, fee), identifier: StorefrontIdentifier.pay, enabled: !state.busy) {
                flow.pay()
            }
            .padding(.top, 16)
        }
    }

    @ViewBuilder
    private func paymentStep(_ state: StorefrontState) -> some View {
        title(.paymentTitle, text: storefrontText(.paymentText))
        statusText(state)
        if state.configurator?.isTestMode == true {
            testMode
                .padding(.top, 8)
        }
        notice(state.notice)
        PrimaryButton(title: storefrontText(.openPayment), identifier: StorefrontIdentifier.openPayment, enabled: true) {
            flow.openPaymentAgain()
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private func statusStep(_ state: StorefrontState) -> some View {
        title(.statusTitle)
        statusText(state)
        if state.statusProblem == .failed {
            PrimaryButton(title: storefrontText(.tryAgain), identifier: StorefrontIdentifier.tryAgain, enabled: !state.busy) {
                flow.tryAgain()
            }
            .padding(.top, 16)
        } else if state.canPayAgain {
            PrimaryButton(title: storefrontText(.openPayment), identifier: StorefrontIdentifier.openPayment, enabled: !state.busy) {
                flow.openPaymentAgain()
            }
            .padding(.top, 16)
        } else if state.canStartNewRequest {
            SecondaryButton(title: storefrontText(.newRequest), identifier: StorefrontIdentifier.newRequest, enabled: !state.busy) {
                flow.newRequest()
            }
            .padding(.top, 16)
        }
    }

    /// The status as the patient reads it: a headline, what it means, and where the prescription
    /// goes.
    @ViewBuilder
    private func statusText(_ state: StorefrontState) -> some View {
        let texts = statusTexts(state)
        Text(storefrontText(texts.headline))
            .font(storefrontFont(font, style: .headline, weight: .medium))
            .foregroundStyle(colors.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(StorefrontIdentifier.status)
        if let detail = texts.detail {
            Text(storefrontText(detail))
                .font(storefrontFont(font, style: .subheadline, weight: .regular))
                .foregroundStyle(colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .accessibilityIdentifier(StorefrontIdentifier.statusDetail)
        }
        if let status = state.status, let pharmacy = status.destination.pharmacyEmail,
           let destination = destinationText(status.status),
           state.statusProblem != .notFound, state.statusProblem != .failed {
            Text(storefrontText(destination, pharmacy))
                .font(storefrontFont(font, style: .subheadline, weight: .regular))
                .foregroundStyle(colors.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .accessibilityIdentifier(StorefrontIdentifier.destination)
        }
        if state.statusProblem == .stale {
            Text(storefrontText(.statusStale))
                .font(storefrontFont(font, style: .footnote, weight: .regular))
                .foregroundStyle(colors.error)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .accessibilityIdentifier(StorefrontIdentifier.statusStale)
        }
    }

    private var testMode: some View {
        Text(storefrontText(.testMode))
            .font(storefrontFont(font, style: .subheadline, weight: .regular))
            .foregroundStyle(colors.textSecondary)
            .accessibilityIdentifier(StorefrontIdentifier.testMode)
    }

    /// What the step says about a failed call; nothing without one. VoiceOver hears it through an
    /// announcement.
    @ViewBuilder
    private func notice(_ notice: StorefrontNotice?) -> some View {
        if let notice = notice {
            Text(storefrontText(notice.text))
                .font(storefrontFont(font, style: .subheadline, weight: .regular))
                .foregroundStyle(notice == .codeSentAgain ? colors.text : colors.error)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
                .accessibilityIdentifier(StorefrontIdentifier.notice)
        }
    }

    private func loadFailedMessage(_ problem: LoadProblem?) -> StorefrontText {
        switch problem {
        case .offline?:
            return .loadFailedOffline
        case .cannotPay?:
            return .loadFailedCannotPay
        case .server?, nil:
            return .loadFailedServer
        }
    }
}

/// The label of an address field, by the API's name.
private func addressLabel(_ field: String) -> StorefrontText {
    switch field {
    case firstNameField:
        return .firstName
    case lastNameField:
        return .lastName
    case streetField:
        return .street
    case houseNumberField:
        return .houseNumber
    case zipCodeField:
        return .zipCode
    case cityField:
        return .city
    default:
        return .country
    }
}

private func addressContentType(_ field: String) -> UITextContentType? {
    switch field {
    case firstNameField:
        return .givenName
    case lastNameField:
        return .familyName
    case zipCodeField:
        return .postalCode
    case cityField:
        return .addressCity
    default:
        return nil
    }
}

/// The keyboard of an address field. The postcode's has letters too, because the country is not
/// always Germany (a Dutch or a British postcode has letters).
func addressKeyboard(_ field: String) -> UIKeyboardType {
    field == zipCodeField ? .asciiCapable : .default
}

/// One form field, one element for VoiceOver: its label, its value and, when the patient's entry
/// has one, its problem, which the field also shows below it.
private struct StorefrontField: View {
    let label: String
    let text: Binding<String>
    let identifier: String
    let problem: FieldProblem?
    var hint: String?
    let keyboard: UIKeyboardType
    let contentType: UITextContentType?
    let capitalization: TextInputAutocapitalization

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        let problemText = problem.map { storefrontText($0.text) }
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(storefrontFont(font, style: .footnote, weight: .medium))
                .foregroundStyle(problemText == nil ? colors.textSecondary : colors.error)
                .accessibilityHidden(true)
            TextField("", text: text)
                .font(storefrontFont(font, style: .body, weight: .regular))
                .foregroundStyle(colors.text)
                .keyboardType(keyboard)
                .textContentType(contentType)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(problemText == nil ? colors.border : colors.error, lineWidth: 1)
                }
                .accessibilityLabel(Text(problemText.map { label + ", " + $0 } ?? label))
                .accessibilityHint(Text(hint ?? ""))
                .accessibilityIdentifier(identifier)
            if let problemText = problemText {
                Text(problemText)
                    .font(storefrontFont(font, style: .footnote, weight: .regular))
                    .foregroundStyle(colors.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            } else if let hint = hint {
                Text(hint)
                    .font(storefrontFont(font, style: .footnote, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text to confirm: one element for VoiceOver, a checkbox with the text, "(required)" and its
/// problem. It is a `Toggle`, so VoiceOver says what it is and whether it is ticked as for any
/// switch, on every iOS version.
private struct StorefrontAcknowledgmentRow: View {
    let acknowledgment: StorefrontAcknowledgment
    let checked: Bool
    let problem: FieldProblem?
    let enabled: Bool
    let identifier: String
    let onToggle: () -> Void

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        let problemText = problem.map { storefrontText($0.text) }
        let required = storefrontText(.requiredMark)
        var spoken = acknowledgment.body
        if acknowledgment.isRequired {
            spoken += " " + required
        }
        if let problemText = problemText {
            spoken += ", " + problemText
        }
        let isOn = Binding(get: { checked }, set: { _ in onToggle() })
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(acknowledgment.body)
                    .font(storefrontFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.text)
                    .fixedSize(horizontal: false, vertical: true)
                if acknowledgment.isRequired {
                    Text(required)
                        .font(storefrontFont(font, style: .footnote, weight: .regular))
                        .foregroundStyle(colors.textSecondary)
                }
            }
        }
        .toggleStyle(StorefrontCheckboxStyle(problem: problemText))
        .disabled(!enabled)
        .accessibilityLabel(Text(spoken))
        .accessibilityIdentifier(identifier)
    }
}

/// A toggle drawn as a checkbox before its label, with the problem below.
private struct StorefrontCheckboxStyle: ToggleStyle {
    let problem: String?

    func makeBody(configuration: Configuration) -> some View {
        StorefrontCheckbox(configuration: configuration, problem: problem)
    }
}

/// The checkbox's look, where the theme's environment is read.
private struct StorefrontCheckbox: View {
    let configuration: ToggleStyleConfiguration
    let problem: String?

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(configuration.isOn ? colors.primary : (problem == nil ? colors.border : colors.error))
                configuration.label
                Spacer(minLength: 0)
            }
            if let problem = problem {
                Text(problem)
                    .font(storefrontFont(font, style: .footnote, weight: .regular))
                    .foregroundStyle(colors.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isEnabled {
                configuration.isOn.toggle()
            }
        }
    }
}

/// The screen's filled button.
private struct PrimaryButton: View {
    let title: String
    let identifier: String
    let enabled: Bool
    let action: () -> Void

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(storefrontFont(font, style: .body, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(StorefrontButtonStyle(fill: colors.primary, foreground: colors.onPrimary))
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }
}

/// The screen's text button, in the text colour: readable on the background in light and dark.
private struct SecondaryButton: View {
    let title: String
    let identifier: String
    let enabled: Bool
    let action: () -> Void

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(storefrontFont(font, style: .body, weight: .medium))
                .foregroundStyle(colors.text)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityIdentifier(identifier)
    }
}

private struct StorefrontButtonStyle: ButtonStyle {
    let fill: Color
    let foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        StorefrontButtonBody(configuration: configuration, fill: fill, foreground: foreground)
    }
}

private struct StorefrontButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let fill: Color
    let foreground: Color

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        configuration.label
            .foregroundStyle(foreground)
            .background {
                shape.fill(fill)
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}

enum StorefrontTextWeight {
    case regular
    case medium
    case bold
}

/// The app's `RxFont` in `weight`, scaled with Dynamic Type like `style`; the system font without
/// one.
func storefrontFont(_ font: RxFont?, style: Font.TextStyle, weight: StorefrontTextWeight) -> Font {
    guard let font = font else {
        switch weight {
        case .regular:
            return Font.system(style)
        case .medium:
            return Font.system(style).weight(.medium)
        case .bold:
            return Font.system(style).weight(.bold)
        }
    }
    let name: String
    switch weight {
    case .regular:
        name = font.regular
    case .medium:
        name = font.medium
    case .bold:
        name = font.bold
    }
    return Font.custom(name, size: defaultStorefrontSize(of: style), relativeTo: style)
}

/// The size of `style` at the default Dynamic Type setting.
private func defaultStorefrontSize(of style: Font.TextStyle) -> CGFloat {
    switch style {
    case .title2:
        return 22
    case .title3:
        return 20
    case .headline, .body:
        return 17
    case .subheadline:
        return 15
    case .footnote:
        return 13
    default:
        return 17
    }
}
#endif
