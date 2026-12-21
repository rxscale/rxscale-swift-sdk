#if os(iOS)
import SafariServices
import SwiftUI
import UIKit
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleQuestionnaire
@_spi(RxScaleInternal) import RxScaleUI

/// The whole request flow of your storefront (`RxScaleConfiguration.storefront`), in your `RxTheme`
/// colours, with your logo, step by step:
///
/// 1. the patient's email address, to which the storefront sends a 6-digit code;
/// 2. the code, valid for 15 minutes, with "Send a new code";
/// 3. the storefront's questionnaire, on the questionnaire screen of `RxScaleQuestionnaire`;
/// 4. the further details the storefront asks for, if any (a date of birth makes sure the patient
///    is 18);
/// 5. the home address and the pharmacy's email address, to which the signed prescription goes;
/// 6. the review fee and the texts to confirm;
/// 7. the payment, on the payment provider's page in Safari View Controller;
/// 8. the request's status.
///
/// Back goes to the previous step and keeps what the patient entered. A confirmed address stays
/// confirmed for an hour from the code request, so back on the email step the same address goes on
/// without a new code. Going back to the questionnaire starts it over; its new answers replace the
/// ones before. While a call is under way on the code, questionnaire, details, address and review
/// steps, the screen hides the navigation bar's back button and turns off the swipe-down of a
/// sheet, so that the call's answer is not lost; everything else is your navigation's. Leaving the
/// screen drops what the patient entered and cancels a call under way. If the confirmation is no
/// longer usable when the patient pays, the patient confirms the address again and comes back to
/// the review.
///
/// The request asks the doctor to review the questionnaire's answers; it names no medicines. To
/// name them, build the request yourself with `StorefrontClient.submitRequest(_:)`.
///
/// **Payment.** The payment page opens in Safari View Controller, and only an `https` page. While
/// it shows, the app stays in the foreground and the screen reads the request's status every 4
/// seconds; once the payment arrived, the page closes by itself and the screen shows the status.
/// The patient can also close the page with "Done". Once it is paid the status is read every 15
/// seconds, and while a doctor has it every minute; a finished request (paid and signed or
/// declined, refunded, or a payment that did not go through) is read again only when the app
/// returns to the foreground. Nothing is read while the app is in the background. A state this SDK
/// version does not know shows that the request is being processed.
///
/// **Coming back.** The tracking token of the submitted request, and its payment page while the
/// request may await payment, are kept in the Keychain of this device
/// (`StorefrontClient.savedTrackingToken()`). When the screen opens and a request is kept, it shows
/// that request's status: with "Open the payment page again" while it awaits payment, and with
/// "Start a new request" once nothing more happens to it. Everything else the patient entered lives
/// only in memory while the view keeps its identity, never on disk. Call
/// `StorefrontClient.forgetTrackingToken()` when the patient signs out.
///
/// **Questionnaires with files.** The storefront takes no file answers, so a questionnaire with a
/// file or signature question is refused before the patient starts: the screen says the storefront
/// is not available here and reports `.failed` with `RxError.featureUnavailable(feature:)`
/// (`file_questions`).
///
/// Events reach `onEvent` on the main thread while the screen is shown; those that come while
/// another screen of your app covers it arrive when it shows again. None carries anything the
/// patient entered, or a token.
///
/// For UI automation, the screen has stable accessibility identifiers: `rx_storefront_state_<step>`
/// on its content and `rx_storefront_<element>` on its elements (see the README).
public struct RxStorefrontView: View {
    private let rx: RxScale
    private let onEvent: (RxStorefrontEvent) -> Void

    /// - Parameters:
    ///   - rx: your `RxScale`; its theme styles the screen, and its storefront is the one asked.
    ///   - onEvent: what happened, on the main thread; no event carries anything the patient
    ///     entered, or a token.
    public init(rx: RxScale, onEvent: @escaping (RxStorefrontEvent) -> Void) {
        self.rx = rx
        self.onEvent = onEvent
    }

    public var body: some View {
        StorefrontContainer(rx: rx, onEvent: onEvent)
            // A container, so an identifier the app sets on this view names one element (the
            // screen's scroll view) instead of each element inside. The step's identifier sits on
            // the content inside the scroll view and stays in place.
            .accessibilityElement(children: .contain)
    }
}

/// `RxStorefrontView`'s flow: it lives as long as the view keeps its identity.
@MainActor
struct StorefrontContainer: View {
    private let rx: RxScale
    private let onEvent: (RxStorefrontEvent) -> Void
    @StateObject private var flow: StorefrontFlow

    init(rx: RxScale, onEvent: @escaping (RxStorefrontEvent) -> Void) {
        self.rx = rx
        self.onEvent = onEvent
        _flow = StateObject(wrappedValue: StorefrontFlow(
            calls: rx.storefront.calls,
            foreground: .shared,
            clock: .continuous,
            apiBaseURL: rx.configuration.environment.baseURL,
            onEvent: onEvent
        ))
    }

    var body: some View {
        let flow = self.flow
        let rx = self.rx
        // The app's latest closure receives the next events.
        let _ = flow.setEventHandler(onEvent)
        StorefrontScreen(flow: flow) { content, locale in
            RxQuestionnaireModelView(
                rx: rx,
                model: content.model,
                theme: content.theme,
                products: [],
                locale: locale,
                submit: { answers in
                    await flow.collectAnswers(answers)
                    // The storefront sends the answers with the request; the page needs no uid.
                    return ""
                },
                onResult: { result in
                    switch result {
                    case .completed:
                        flow.questionnaireCompleted()
                    case .cancelled:
                        flow.questionnaireClosed()
                    case .failed(let error):
                        flow.questionnaireFailed(error)
                    }
                }
            )
        }
            .rxScaleTheme(rx)
            // The payment page covers the screen while the flow shows it. The flow clears it when a
            // status read finds the payment, or the patient taps "Done"; and it goes with the screen.
            .fullScreenCover(item: Binding(
                get: { flow.paymentPage.map(PaymentPage.init(url:)) },
                set: { page in
                    if page == nil {
                        flow.paymentPageClosed()
                    }
                }
            )) { page in
                SafariPage(url: page.url, onDone: { flow.paymentPageClosed() })
                    .ignoresSafeArea()
            }
            // While a call runs on a step with back, its answer decides where the flow goes.
            .navigationBarBackButtonHidden(flow.holdsNavigation)
            .interactiveDismissDisabled(flow.holdsNavigation)
            .onAppear {
                flow.appeared()
            }
            .onDisappear {
                flow.disappeared()
            }
    }
}

/// The payment page the screen shows, by its address.
struct PaymentPage: Identifiable {
    let url: URL

    var id: URL {
        url
    }
}

/// The payment page in Safari View Controller. "Done" calls `onDone`, so that the flow shows it again
/// only on "Open the payment page again".
struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    let onDone: @MainActor () -> Void

    func makeCoordinator() -> SafariPageDelegate {
        SafariPageDelegate(onDone: onDone)
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let safari = SFSafariViewController(url: url)
        safari.delegate = context.coordinator
        return safari
    }

    func updateUIViewController(_ safari: SFSafariViewController, context: Context) {
        context.coordinator.onDone = onDone
    }
}

/// Tells the flow that the patient closed the payment page.
@MainActor
final class SafariPageDelegate: NSObject, SFSafariViewControllerDelegate {
    var onDone: @MainActor () -> Void

    init(onDone: @escaping @MainActor () -> Void) {
        self.onDone = onDone
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        onDone()
    }
}
#endif
