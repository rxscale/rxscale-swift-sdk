#if os(iOS)
import SwiftUI
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleUI

/// The logo's height in the header; its width follows the image.
private let logoHeight: CGFloat = 32

/// The native chrome around the questionnaire page, in the app's theme: a header with the logo,
/// the page's progress and "Close", and over `page` the loading, sending, sent and failure states.
///
/// As on the SDK's other screens, the content is a container that carries the state's identifier,
/// inside a scroll view: an identifier the app sets on `RxQuestionnaireView` names the scroll view,
/// so it cannot replace this one. The scroll view does not scroll; the page scrolls itself.
struct QuestionnaireScreen<Page: View>: View {
    let state: QuestionnaireState
    let onClose: () -> Void
    let onRetry: () -> Void
    @ViewBuilder let page: () -> Page

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleLogo) private var logo
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    ZStack {
                        page()
                        if let overlay = questionnaireOverlay(state) {
                            overlayView(overlay)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(QuestionnaireIdentifier.state(state.phase))
            }
            .scrollDisabled(true)
        }
        // The page's web view moves its own content above the keyboard.
        .ignoresSafeArea(.keyboard)
        .background {
            colors.background.ignoresSafeArea()
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let logo = logo {
                    logo.image
                        .resizable()
                        .scaledToFit()
                        .frame(height: logoHeight)
                        .accessibilityLabel(Text(logo.accessibilityLabel))
                        .accessibilityIdentifier(QuestionnaireIdentifier.logo)
                }
                Spacer(minLength: 16)
                if state.canClose {
                    Button(action: onClose) {
                        Text(questionnaireText(.close))
                            .font(questionnaireFont(font, style: .body, weight: .medium))
                            .foregroundStyle(colors.primary)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier(QuestionnaireIdentifier.close)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .frame(minHeight: 56)
            if let progress = questionnaireProgress(state) {
                Text(questionnaireProgressText(page: progress.page, count: progress.count))
                    .font(questionnaireFont(font, style: .subheadline, weight: .medium))
                    .foregroundStyle(colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier(QuestionnaireIdentifier.progress)
                Spacer()
                    .frame(height: 8)
                ProgressView(value: Double(progress.page), total: Double(progress.count))
                    .tint(colors.primary)
                    // The text above says the same.
                    .accessibilityHidden(true)
            } else {
                Rectangle()
                    .fill(colors.border)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
        }
        .background(colors.surface)
    }

    @ViewBuilder
    private func overlayView(_ overlay: QuestionnaireOverlay) -> some View {
        ZStack {
            colors.background
            VStack(spacing: 16) {
                switch overlay {
                case .working(let text):
                    ProgressView()
                        .controlSize(.large)
                        .tint(colors.primary)
                    Text(questionnaireText(text))
                        .font(questionnaireFont(font, style: .headline, weight: .medium))
                        .foregroundStyle(colors.text)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier(QuestionnaireIdentifier.status)
                case let .status(title, message, offersRetry):
                    Text(questionnaireText(title))
                        .font(questionnaireFont(font, style: .title2, weight: .bold))
                        .foregroundStyle(colors.text)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(QuestionnaireIdentifier.status)
                    Text(questionnaireText(message))
                        .font(questionnaireFont(font, style: .body, weight: .regular))
                        .foregroundStyle(colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier(QuestionnaireIdentifier.message)
                    if offersRetry {
                        Button(action: onRetry) {
                            Text(questionnaireText(.tryAgain))
                                .font(questionnaireFont(font, style: .body, weight: .medium))
                                .frame(minHeight: 48)
                                .padding(.horizontal, 24)
                        }
                        .buttonStyle(QuestionnaireButtonStyle(fill: colors.primary, foreground: colors.onPrimary))
                        .accessibilityIdentifier(QuestionnaireIdentifier.retry)
                    }
                case .blank:
                    EmptyView()
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
    }
}

/// The screen's filled button.
private struct QuestionnaireButtonStyle: ButtonStyle {
    let fill: Color
    let foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground)
            .background {
                RoundedRectangle(cornerRadius: 12).fill(fill)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

enum QuestionnaireTextWeight {
    case regular
    case medium
    case bold
}

/// The app's `RxFont` in `weight`, scaled with Dynamic Type like `style`; the system font without one.
func questionnaireFont(_ font: RxFont?, style: Font.TextStyle, weight: QuestionnaireTextWeight) -> Font {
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
    return Font.custom(name, size: defaultSize(of: style), relativeTo: style)
}

/// The size of `style` at the default Dynamic Type setting.
private func defaultSize(of style: Font.TextStyle) -> CGFloat {
    switch style {
    case .title2:
        return 22
    case .headline, .body:
        return 17
    case .subheadline:
        return 15
    default:
        return 17
    }
}
#endif
