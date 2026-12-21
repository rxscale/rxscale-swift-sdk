import RxScaleCore

/// What `RxChatView` tells the app. Events carry no message text.
public enum RxChatEvent: Sendable {
    /// The screen shows the conversation for the first time. Reported once per screen; SwiftUI
    /// updating the view does not report it again.
    case opened

    /// A message the patient wrote on the screen was sent.
    case messageSent

    /// A message the patient wrote on the screen could not be sent: the error says why. It stays in
    /// the list as not sent, with "Send again".
    case sendFailed(RxError)

    /// The chat cannot be shown: the error says why.
    ///
    /// - `RxError.unauthorized`: the API refused the invites from your chat token provider or the
    ///   session, also for an organisation without chat (the API does not say why it refuses an
    ///   invite). The screen offers "Try again", which asks your provider again.
    /// - `RxError.featureUnavailable` (chat was switched off for the organisation while the chat was
    ///   open) and `RxError.notFound` (no such conversation for this patient) end the screen.
    /// - Anything else, for example `RxError.tokenProvider` when your provider fails, or a first read
    ///   that fails on the server's side (`RxError.server`, `.rateLimited`, the API's fixed
    ///   `400 "Bad request"`): the screen says the conversation could not be loaded, offers "Try
    ///   again" and tries again by itself. A first read that fails for the connection shows that the
    ///   patient is offline instead, and is not reported.
    ///
    /// Reported when the screen comes to one of these states: not again while it stays there, as it
    /// tries again by itself; again after "Try again", or after a read that worked.
    case failed(RxError)
}
