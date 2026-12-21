#if os(iOS)
import SwiftUI
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleUI

/// The chat of the conversation `conversationUid` with the patient's doctor, in your `RxTheme`
/// colours, with your logo. It needs `RxScaleConfiguration.chatTokenProvider` (see `ChatClient`).
///
/// The screen shows the messages (`ChatClient.messages(_:)`) with the patient's and the doctor's
/// apart and a separator for each day, a placeholder for a deleted message, "Your doctor is
/// typing…", and a field to write in. A message the patient sends shows at once, and the list
/// shows the newest message; one that could not be sent stays with "Send again". While the
/// conversation shows and the screen is showing, it marks as read the newest message on screen and
/// tells the doctor when the patient types. A message the list has not reached is not marked, and
/// a mark that did not reach the API is sent again. It reads while it is on the screen and the app
/// is in the foreground.
///
/// When the chat cannot be loaded, for example because your provider fails without a connection,
/// the screen says so and offers "Try again". It also tries again by itself while the app is in the
/// foreground: after 4 seconds, then 8, 16 and 32 seconds, then every 60 seconds, and at once when
/// the app comes back to the foreground. When the chat is open but its first read fails for the
/// connection, it says the patient is offline and loads by itself once the connection is back. When
/// chat is switched off for the organisation while the chat is open, or there is no such
/// conversation, it says the chat is not available. When the API refuses the patient's access (also
/// for an organisation without chat, whose invites the API refuses), it offers "Try again", which
/// asks your chat token provider for a new invite. Each of these is reported as `.failed`.
///
/// Events reach `onEvent` only while the screen is shown, on the main thread. A send under way when
/// the patient leaves the screen (a swipe-down of a sheet included) still finishes; only its
/// `.messageSent` or `.sendFailed` is not reported. What the patient types stays in memory while
/// the view keeps its identity, never on disk.
///
/// For UI automation, the screen has stable accessibility identifiers: `rx_chat_state_<state>` on
/// the screen's content below its header and `rx_chat_<element>` on its elements (see the README).
public struct RxChatView: View {
    private let rx: RxScale
    private let conversationUid: String
    private let onEvent: (RxChatEvent) -> Void

    /// - Parameters:
    ///   - rx: your `RxScale`; its theme styles the screen.
    ///   - conversationUid: the conversation your backend learned from RxScale.
    ///   - onEvent: what happened on the screen, on the main thread; no event carries message text.
    public init(rx: RxScale, conversationUid: String, onEvent: @escaping (RxChatEvent) -> Void) {
        self.rx = rx
        self.conversationUid = conversationUid
        self.onEvent = onEvent
    }

    public var body: some View {
        ChatContainer(rx: rx, conversationUid: conversationUid, onEvent: onEvent)
            // Another conversation is another screen.
            .id(conversationUid)
            // A container, so an identifier the app sets on this view names one element instead of
            // each element inside. The state's identifier sits on the content below the header, an
            // element of its own inside this one, and stays in place.
            .accessibilityElement(children: .contain)
    }
}

/// `RxChatView` for one conversation: its state lives as long as the view keeps its identity.
@MainActor
struct ChatContainer: View {
    private let rx: RxScale
    private let onEvent: (RxChatEvent) -> Void
    @StateObject private var model: ChatScreenModel

    init(rx: RxScale, conversationUid: String, onEvent: @escaping (RxChatEvent) -> Void) {
        self.rx = rx
        self.onEvent = onEvent
        _model = StateObject(wrappedValue: ChatScreenModel(conversationUid: conversationUid, client: rx.chat, onEvent: onEvent))
    }

    var body: some View {
        // The app's latest closure receives the next events.
        let _ = model.setEventHandler(onEvent)
        ChatScreen(model: model)
            .rxScaleTheme(rx)
            .onAppear {
                model.appeared()
            }
            .onDisappear {
                model.disappeared()
            }
    }
}
#endif
