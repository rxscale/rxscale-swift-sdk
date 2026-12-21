#if os(iOS)
import SwiftUI
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleUI

/// The logo's height in the chat's header; its width follows the image.
private let logoHeight: CGFloat = 28

/// The widest a message's bubble gets.
private let bubbleWidth: CGFloat = 300

/// The list's last row, which it scrolls to for the newest message.
private let listBottom = "rx_chat_list_bottom"

/// The list's coordinate space: the part of the scroll view the patient sees.
private let listSpace = "rx_chat_list"

/// How far below the list's visible bottom its last row may end while the list still shows its
/// newest message: a few points the patient did not scroll on purpose.
private let listBottomSlack: CGFloat = 16

/// The chat screen for `model`, in the app's theme. Below the header, its content carries the
/// state's identifier, on an element of its own next to the header's, so an identifier the app sets
/// on `RxChatView` does not replace it.
struct ChatScreen: View {
    @ObservedObject var model: ChatScreenModel

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleLogo) private var logo
    @Environment(\.rxScaleFont) private var font
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let state = model.state
        ZStack {
            colors.background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Rectangle()
                    .fill(colors.border)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    content(state)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if state.phase.showsConversation {
                        typingLine(state.doctorTyping)
                        composer
                    }
                }
                // Next to the header's elements, this container is an element of its own. Around
                // the whole screen it would be the only element in RxChatView's container, SwiftUI
                // would make the two one element, and the app's identifier would replace this one.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(ChatIdentifier.state(state.phase))
            }
        }
        // The device's 24-hour setting changes in the system's settings, outside the app.
        .onChange(of: scenePhase) { phase in
            model.setSceneActive(phase == .active)
            if phase == .active {
                model.localeChanged()
            }
        }
        .onAppear {
            model.setSceneActive(scenePhase == .active)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let logo = logo {
                logo.image
                    .resizable()
                    .scaledToFit()
                    .frame(height: logoHeight)
                    .accessibilityLabel(Text(logo.accessibilityLabel))
                    .accessibilityIdentifier(ChatIdentifier.logo)
            }
            Text(chatText(.title))
                .font(chatFont(font, style: .title2, weight: .bold))
                .foregroundStyle(colors.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(ChatIdentifier.title)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func content(_ state: ChatScreenState) -> some View {
        switch state.phase {
        case .loading:
            VStack(spacing: 16) {
                ProgressView()
                    .tint(colors.primary)
                Text(chatText(.loading))
                    .font(chatFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .accessibilityIdentifier(ChatIdentifier.status)
            }
        case .ready, .empty:
            conversation(state)
        case .offline, .loadFailed, .unavailable, .unauthorized:
            status(state.phase)
        }
    }

    /// A state without the conversation: what happened, what it means, and "Try again" when it can
    /// help.
    private func status(_ phase: ChatPhase) -> some View {
        VStack(spacing: 4) {
            if let headline = statusHeadline(phase) {
                Text(chatText(headline))
                    .font(chatFont(font, style: .headline, weight: .medium))
                    .foregroundStyle(colors.text)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier(ChatIdentifier.status)
            }
            if let message = statusMessage(phase) {
                Text(chatText(message))
                    .font(chatFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier(ChatIdentifier.statusDetail)
            }
            if phase.offersRetry {
                Button {
                    model.tryAgain()
                } label: {
                    Text(chatText(.tryAgain))
                        .font(chatFont(font, style: .body, weight: .medium))
                        .padding(.horizontal, 24)
                        .frame(minWidth: 200, minHeight: 48)
                }
                .buttonStyle(ChatButtonStyle(fill: colors.primary, foreground: colors.onPrimary))
                .padding(.top, 20)
                .accessibilityIdentifier(ChatIdentifier.tryAgain)
            }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
    }

    private func conversation(_ state: ChatScreenState) -> some View {
        VStack(spacing: 0) {
            if state.reconnecting {
                Text(chatText(.reconnecting))
                    .font(chatFont(font, style: .footnote, weight: .regular))
                    .foregroundStyle(colors.error)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier(ChatIdentifier.reconnecting)
            }
            if state.phase == .empty {
                Text(chatText(.empty))
                    .font(chatFont(font, style: .subheadline, weight: .regular))
                    .foregroundStyle(colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier(ChatIdentifier.empty)
            } else {
                messageList
            }
        }
    }

    /// The messages, oldest first, the newest at the bottom above the field; a short conversation
    /// sits at the bottom too, as in every chat.
    private var messageList: some View {
        let today = chatDay(of: Date(), calendar: model.times.calendar)
        return GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.rows, id: \.key) { row in
                            rowView(row, today: today, visibleHeight: geometry.size.height)
                        }
                        // Where the last row is tells whether the list shows its newest message: the
                        // patient may have scrolled up to read older ones. Far out of sight, the lazy
                        // stack drops the row, and the list does not show its newest message either.
                        Color.clear
                            .frame(height: 1)
                            .id(listBottom)
                            .background {
                                GeometryReader { row in
                                    newestReader(bottom: row.frame(in: .named(listSpace)).maxY, visibleHeight: geometry.size.height)
                                }
                            }
                            .onDisappear {
                                model.listShowsNewest = false
                            }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottom)
                }
                .coordinateSpace(name: listSpace)
                .accessibilityIdentifier(ChatIdentifier.messages)
                .onAppear {
                    proxy.scrollTo(listBottom, anchor: .bottom)
                    // Once more after the first layout: when the list appears, the lazy stack has not
                    // laid out the end of a long conversation yet.
                    Task { @MainActor in
                        proxy.scrollTo(listBottom, anchor: .bottom)
                    }
                }
                .onChange(of: model.followRequests) { _ in
                    withAnimation {
                        proxy.scrollTo(listBottom, anchor: .bottom)
                    }
                }
            }
        }
    }

    /// Tells the model whether the list's last row, whose bottom edge is at `bottom` in the list's
    /// coordinate space, ends within the `visibleHeight` the patient sees.
    private func newestReader(bottom: CGFloat, visibleHeight: CGFloat) -> some View {
        let showsNewest = bottom <= visibleHeight + listBottomSlack
        return Color.clear
            .onAppear {
                model.listShowsNewest = showsNewest
            }
            .onChange(of: showsNewest) { shows in
                model.listShowsNewest = shows
            }
    }

    @ViewBuilder
    private func rowView(_ row: ChatRow, today: ChatDay, visibleHeight: CGFloat) -> some View {
        switch row {
        case .day(let day):
            Text(model.times.dayLabel(day, today: today))
                .font(chatFont(font, style: .caption, weight: .medium))
                .foregroundStyle(colors.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .accessibilityIdentifier(ChatIdentifier.day)
        case .message(let message):
            ChatBubble(
                message: message,
                text: chatMessageText(message, times: model.times),
                onSendAgain: { model.sendAgain(message) }
            )
            .background {
                messageReader(message, visibleHeight: visibleHeight)
            }
        }
    }

    /// Tells the model whether this message's row meets the list's visible area. The slack is the
    /// same one the list uses to decide that it shows its newest message.
    private func messageReader(_ message: ChatMessage, visibleHeight: CGFloat) -> some View {
        GeometryReader { row in
            let frame = row.frame(in: .named(listSpace))
            let onScreen = frame.maxY > -listBottomSlack && frame.minY < visibleHeight + listBottomSlack
            Color.clear
                .onAppear {
                    model.setMessageOnScreen(message.sequenceNumber, onScreen)
                }
                .onChange(of: onScreen) { shows in
                    model.setMessageOnScreen(message.sequenceNumber, shows)
                }
                // A sent message keeps its row when the API confirms it with a sequence number.
                .onChange(of: message.sequenceNumber) { sequence in
                    model.setMessageOnScreen(sequence, onScreen)
                }
                .onDisappear {
                    model.setMessageOnScreen(message.sequenceNumber, false)
                }
        }
    }

    /// "Your doctor is typing…", which VoiceOver hears when it appears.
    private func typingLine(_ typing: Bool) -> some View {
        HStack(spacing: 0) {
            if typing {
                Text(chatText(.typing))
                    .font(chatFont(font, style: .footnote, weight: .regular))
                    .italic()
                    .foregroundStyle(colors.textSecondary)
                    .accessibilityIdentifier(ChatIdentifier.typing)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, typing ? 4 : 0)
    }

    private var composer: some View {
        let allowed = model.composer
        let draft = Binding(
            get: { model.draft },
            set: { text in model.updateDraft(text) }
        )
        return VStack(alignment: .leading, spacing: 4) {
            if allowed.tooLong {
                Text(chatText(.tooLong))
                    .font(chatFont(font, style: .footnote, weight: .regular))
                    .foregroundStyle(colors.error)
                    .accessibilityIdentifier(ChatIdentifier.tooLong)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(chatText(.inputLabel), text: draft, axis: .vertical)
                    .lineLimit(1...5)
                    .font(chatFont(font, style: .body, weight: .regular))
                    .foregroundStyle(colors.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(allowed.tooLong ? colors.error : colors.border, lineWidth: 1)
                    }
                    .accessibilityIdentifier(ChatIdentifier.input)
                Button {
                    model.send()
                } label: {
                    Text(chatText(.send))
                        .font(chatFont(font, style: .body, weight: .medium))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                }
                .buttonStyle(ChatButtonStyle(fill: colors.primary, foreground: colors.onPrimary))
                .disabled(!allowed.canSend)
                .accessibilityIdentifier(ChatIdentifier.send)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// One message, which VoiceOver reads as one element: who wrote it, when, and its text. A message
/// that was not sent has "Not sent" and "Send again" under it.
private struct ChatBubble: View {
    let message: ChatMessage
    let text: ChatMessageText
    let onSendAgain: () -> Void

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font

    var body: some View {
        let outgoing = message.sender == .patient
        // Someone this SDK version does not name: apart from both sides, in a neutral bubble that
        // says it is a message, so a sighted patient does not take it for the doctor's either.
        let other = message.sender == .other
        let side: HorizontalAlignment = outgoing ? .trailing : (other ? .center : .leading)
        let frameSide: Alignment = outgoing ? .trailing : (other ? .center : .leading)
        let fill: Color = outgoing ? colors.primary : (other ? colors.background : colors.surface)
        let content: Color = outgoing ? colors.onPrimary : colors.text
        let shape = RoundedRectangle(cornerRadius: 16)
        VStack(alignment: side, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                if other {
                    Text(text.sender)
                        .font(chatFont(font, style: .caption2, weight: .regular))
                        .foregroundStyle(colors.textSecondary)
                        .accessibilityIdentifier(ChatIdentifier.messageSender)
                }
                Text(text.text)
                    .font(chatFont(font, style: .body, weight: .regular))
                    .italic(text.isPlaceholder)
                    .foregroundStyle(content)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(text.textIdentifier)
                if message.delivery != .failed {
                    Text(text.status)
                        .font(chatFont(font, style: .caption2, weight: .regular))
                        .foregroundStyle(content)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier(message.delivery == .sending ? ChatIdentifier.messageSending : ChatIdentifier.messageTime)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(fill, in: shape)
            .overlay {
                if !outgoing {
                    shape.stroke(colors.border, lineWidth: 1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(text.description))
            .accessibilityIdentifier(ChatIdentifier.message)
            .frame(maxWidth: bubbleWidth, alignment: frameSide)
            if message.delivery == .failed {
                HStack(spacing: 8) {
                    Text(text.status)
                        .font(chatFont(font, style: .footnote, weight: .medium))
                        .foregroundStyle(colors.error)
                        .accessibilityIdentifier(ChatIdentifier.messageFailed)
                    Button(action: onSendAgain) {
                        // The text colour, not the brand colour: it is readable on the background
                        // in light and dark.
                        Text(chatText(.sendAgain))
                            .font(chatFont(font, style: .footnote, weight: .medium))
                            .foregroundStyle(colors.text)
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier(ChatIdentifier.sendAgain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: frameSide)
    }
}

/// The screen's filled button.
private struct ChatButtonStyle: ButtonStyle {
    let fill: Color
    let foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        ChatButtonBody(configuration: configuration, fill: fill, foreground: foreground)
    }
}

private struct ChatButtonBody: View {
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

enum ChatTextWeight {
    case regular
    case medium
    case bold
}

/// The app's `RxFont` in `weight`, scaled with Dynamic Type like `style`; the system font without
/// one.
func chatFont(_ font: RxFont?, style: Font.TextStyle, weight: ChatTextWeight) -> Font {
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
    return Font.custom(name, size: defaultChatSize(of: style), relativeTo: style)
}

/// The size of `style` at the default Dynamic Type setting.
private func defaultChatSize(of style: Font.TextStyle) -> CGFloat {
    switch style {
    case .title2:
        return 22
    case .headline, .body:
        return 17
    case .subheadline:
        return 15
    case .footnote:
        return 13
    case .caption:
        return 12
    case .caption2:
        return 11
    default:
        return 17
    }
}
#endif
