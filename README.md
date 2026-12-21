# RxScale Patient SDK for iOS

Swift libraries that connect your iOS app to the RxScale patient APIs. The SDK holds the
configuration, fetches tokens from your backend when it needs them, sends every request with
retries and maps failures to typed errors.

| Library | What it contains |
|---|---|
| `RxScaleCore` | `RxScale`, its configuration, token handling, errors, logging and `RxTheme`. |
| `RxScaleUI` | The shared SwiftUI support of the SDK's screens. You do not call it directly; the screen libraries depend on it. |
| `RxScaleScheduling` | Appointment booking without UI: appointment types, free slots, hold, confirm, cancel, rebook and join. |
| `RxScaleQuestionnaire` | Questionnaires as a SwiftUI screen, and without UI: read a questionnaire and its products, submit the patient's answers. |
| `RxScaleChat` | The chat between the patient and their doctor as a SwiftUI screen, and without UI: open a conversation, read and send messages, the read marker and typing. |
| `RxScaleStorefront` | A request for a doctor's review through your storefront, from the email code to the paid request's status, as a SwiftUI flow, and without UI. |

The video call, `RxVideoCallView`, is in its own package,
[rxscale-swift-sdk-video](https://github.com/rxscale/rxscale-swift-sdk-video), released with the
same version as this one.

## Requirements

- iOS 16 or later
- Xcode 16 or later (Swift 6.0 or later). The package is built in the Swift 5 language mode.

## Installation

Add the package with Swift Package Manager. In Xcode choose **File > Add Package
Dependencies…** and enter `https://github.com/rxscale/rxscale-swift-sdk`, or add it to your
`Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/rxscale/rxscale-swift-sdk", .upToNextMinor(from: "0.1.0")),
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [
            .product(name: "RxScaleCore", package: "rxscale-swift-sdk"),
            .product(name: "RxScaleScheduling", package: "rxscale-swift-sdk"),
            .product(name: "RxScaleQuestionnaire", package: "rxscale-swift-sdk"),
            .product(name: "RxScaleChat", package: "rxscale-swift-sdk"),
            .product(name: "RxScaleStorefront", package: "rxscale-swift-sdk"),
        ]
    ),
]
```

Before 1.0, a minor version can change the API, so `.upToNextMinor` is the safe range.

## Quick start

Create one `RxScale` per signed-in patient and drop it when the patient signs out: the tokens and
sessions it fetched for that patient live in the instance, so the next patient on the device must
not use it. The SDK has no sign-out call; dropping the instance, and the screens that use it, is
the sign-out.

```swift
import RxScaleCore

/// The SDK for the signed-in patient; `nil` while nobody is signed in.
var rxScale: RxScale?

func patientSignedIn() {
    rxScale = RxScale(configuration: RxScaleConfiguration(
        // Your backend signs the booking token for the signed-in patient.
        bookingTokenProvider: { try await MyBackend.fetchRxScaleBookingToken() }
    ))
}

func patientSignedOut() {
    // With the storefront, first call rxScale?.storefront.forgetTrackingToken() (see Storefront).
    rxScale = nil
}
```

`bookingTokenProvider` is an `async throws` closure. The SDK calls it when it needs a token,
keeps the token in memory, and calls it again when the token's `exp` is less than 30 seconds
away. Requests that need a token at the same time share one call. A request whose task is
cancelled stops waiting for it; the call goes on while another request still waits, and its task
is cancelled when none does. The SDK sets no timeout of its own on the provider call. A call
that sent the booking token and receives 404 asks for a new token and sends that call once
more, without waiting. A second 404 is `notFound`. A call that did not send the booking token
is not sent again.

- **Slow providers.** If your app cancels SDK calls after a timeout of its own that is shorter
  than your provider takes to answer, an attempt that times out while no other SDK call waits for
  the provider cancels it, and the next attempt starts it again, so it never finishes. Give SDK
  calls more time than your provider needs.
- **Cancellation.** Your provider should honour cancellation, for example by using `URLSession`'s
  `async` methods. A provider that ignores it keeps running after the SDK cancels it, and its
  answer is dropped.

Mint the token on your own backend: the signing secret must never be in the app. How to mint
booking tokens is described in the
[RxScale API reference](https://docs.rxscale.com/api-reference/scheduling/appointments).

## Theme

Colours, logo and font are set in code. Every value is optional: an unset `primary` is your
app's tint, the other colours are the system colours, and the font is the system font.

```swift
RxScaleConfiguration(
    bookingTokenProvider: { try await MyBackend.fetchRxScaleBookingToken() },
    theme: RxTheme(
        colors: RxColors(primary: Color("Brand"), onPrimary: .white),
        darkColors: nil, // dark mode keeps your primary colour on the system's dark colours
        logo: RxLogo(image: Image("Logo"), accessibilityLabel: "Example Health"),
        font: RxFont(regular: "Inter-Regular", medium: "Inter-Medium", bold: "Inter-SemiBold")
    )
)
```

The colour tokens are `primary` (required), `onPrimary`, `background`, `surface`, `text`,
`textSecondary`, `border`, `error` and `success`. An unset `onPrimary` is black or white,
whichever reads better on your `primary` (or your tint). `RxFont` takes the PostScript names of
fonts your app bundles; Dynamic Type keeps working. In a debug build the SDK logs a
`theme_low_contrast` warning when a text colour has less than 4.5:1 contrast with its
background (WCAG AA) and at least one of the two is a colour you set.

## Scheduling

`rxScale.scheduling` books appointments for the signed-in patient. Import `RxScaleScheduling`
next to `RxScaleCore`. Every call is `async throws` and throws an `RxError` when it fails. `hold`,
`confirm`, `cancel`, `rebook` and `join` act for the patient and need `bookingTokenProvider`;
without one they stop with a precondition failure before sending anything, because that is a
configuration mistake.

```swift
import RxScaleCore
import RxScaleScheduling

let scheduling = rxScale.scheduling

// No booking token needed for these two.
let types = try await scheduling.appointmentTypes(shopUid: "your-shop-uid")
let now = Date()
let slots = try await scheduling.searchSlots(SlotQuery(
    shopUid: "your-shop-uid",
    appointmentTypeUid: types[0].uid,
    from: now,
    to: now.addingTimeInterval(7 * 24 * 60 * 60) // at most 31 days after `from`
))

// These use the booking token from your bookingTokenProvider.
let hold = try await scheduling.hold(slots[0], visitReason: "Follow-up on my prescription")
switch try await scheduling.confirm(hold) {
case .confirmed(let appointment):
    showBooked(appointment)
case .paymentRequired:
    showPaidBookingNotSupported()
}
```

- `hold` reserves the slot until `hold.expiresAt`; `confirm` turns it into an `Appointment`.
  When `hold` fails, for example on a network error, call it again with the same slot and visit
  reason: the SDK repeats the request with the same idempotency key, so the slot is never held
  twice. `rebook` works the same way.
- `confirm` sends an idempotency key and keeps it for every retry of the same hold. A network
  failure or a `502`, `503` or `504` is retried. A timeout is not retried by itself; call
  `confirm` again with the same hold and it sends the same key. When the appointment was already
  booked, that call returns the appointment. A 404 is sent once more after a fresh booking token;
  a second 404 is `RxError.notFound`.
- This version books **unpriced appointment types only**. For an appointment type with a price,
  `confirm` returns `.paymentRequired` and the appointment is not booked.
- A slot search whose window is longer than 31 days, or that does not end after it starts, fails
  with `RxError.validation` without a request.
- `cancel(appointmentUid:reason:)` cancels; `rebook(appointmentUid:newStartDate:newDoctorUid:)`
  moves the appointment and returns the new appointment's uid.
- Printing a `Hold` or an `Appointment` (`print`, string interpolation, `dump`) shows
  `<redacted>` instead of the visit and cancellation reasons, so logging them does not log what the
  patient wrote.

### Joining the video call

```swift
if canJoin(appointment) {
    do {
        let payload = try await scheduling.join(appointmentUid: appointment.uid)
        // payload.roomName, payload.token, payload.expiresAt, payload.serverURL, payload.displayTitle
    } catch let error as RxError where error.isOutsideJoinWindow {
        showJoinOpensLater()
    }
}
```

An appointment can be joined from 10 minutes before its start until 60 minutes after its end.
`canJoin(_:now:)` applies the same window on the device, so you can show a countdown instead of
an error. It checks the time only, not the appointment's status: for an appointment that was
cancelled (`rebook` cancels the old one) it is `true` inside the window, and `join` fails with
`RxError.notFound`. `JoinPayload.serverURL` is the video server for this appointment's token;
`displayTitle` is `nil` when the room's title could not be loaded. Each request `join` makes for
the video server and for the room title gives up after 5 seconds without an answer; `join` then
uses the video server named in the join token, or no title.
Printing a `JoinPayload` shows `<redacted>` instead of the room name and the token. The video package's
`RxVideoCallView` shows the call for it, see
[rxscale-swift-sdk-video](https://github.com/rxscale/rxscale-swift-sdk-video).

## Questionnaire

`RxScaleQuestionnaire` shows a questionnaire from the RxScale admin for the patient to fill in, and
submits the answers. The pages are rendered by the SDK's own copy of the SurveyJS renderer in a
`WKWebView`, so every question type, the logic and the translations of the questionnaire editor
work as on the web.

```swift
import RxScaleQuestionnaire

RxQuestionnaireView(rx: rxScale, questionnaireId: "your-questionnaire-uid", locale: Locale(identifier: "de")) { result in
    switch result {
    case .completed(let anamnesisUid):
        myBackend.attachAnamnesis(anamnesisUid)
    case .cancelled:
        dismiss()
    case .failed(let error):
        showError(error)
    }
}
```

- **One result.** `.completed(anamnesisUid:)` comes only after the API accepted the answers.
  `.cancelled` comes when the patient taps "Close" in the header (or presses Escape on a
  keyboard). `.failed(_:)` comes when the questionnaire cannot be filled in:
  - `RxError.notFound` for an unknown questionnaire, or for an archived one when the answers are
    sent: an archived questionnaire still loads and can be filled in, and the server refuses its
    answers;
  - `RxError.server(status:)` with a `2xx` status for a model that cannot be shown;
  - `RxError.featureUnavailable(feature:)` with `renderer` when the page itself cannot be shown:
    the app was built without the package's resources, which only a new build fixes, or WebKit
    could not set up the page's protections (its content rules). Trying again on the screen fixes
    neither.

  Leaving the screen is your navigation's, and the screen reports nothing when it leaves, except
  while the answers are being sent: then the screen hides the navigation bar's back button (which
  also turns off the swipe back of a SwiftUI `NavigationStack`) and turns off the swipe-down of a
  sheet, so that the patient cannot leave before the result arrives (and send the same answers
  again on a second visit). The SDK cannot reach a navigation of your own: inside a
  `UINavigationController`, or with a close button of your own, keep the patient on the screen for
  that time yourself, for example by turning off the controller's
  `interactivePopGestureRecognizer` until `onResult` is called.
- **The submission is anonymous.** Link the anamnesis to the patient from your backend with the
  [Management API](https://docs.rxscale.com/api-reference/management/anamnesis), or attach it to
  the order.
- **Failed sends keep the answers.** When the server refuses the answers (`400`) or they cannot be
  sent (no connection, or `502` while the server cannot check them), the page stays where the
  patient was, with their answers, and says why; the patient sends them again. When the
  questionnaire cannot be loaded, the screen offers "Try again".
- **The answers stay on the device until they are sent,** in the page's memory only: the web view
  keeps no cookies, storage or cache. They survive SwiftUI updating the screen and a dark-mode
  switch, but not the screen leaving the view hierarchy, nor the end of the app. After a dark-mode
  switch the page keeps the colours it started with: repainting it would mean loading it again,
  without the answers. Keep the view's identity stable while the patient fills it in: SwiftUI
  treats a view with a new identity as a new screen. The answers never reach your `RxLogger`, an
  `RxError` or the device log.
- **Theme.** The questionnaire's own theme from the RxScale admin styles the pages, with your
  `RxTheme` colours on top (the resolved colours, so your app's tint and the system colours where
  `RxTheme` leaves a colour unset). Your `RxFont` is served to the page from the font files of the
  fonts it names (`.ttf`, `.otf` and `.ttc` files, such as the fonts your app bundles). Your logo
  appears in the header.
- **Languages.** The questionnaire shows in `locale`'s language when it has a translation in
  English, German or Czech, otherwise in the questionnaire's default language. The screen's own
  texts are in English and German and follow your app's language.
- **The page loads nothing from the network but questionnaire images.** The SDK reads the
  questionnaire and its products and submits the answers itself. The page may only show images of
  the questionnaire hosted on `https://api.rxscale.com`; every other request and every navigation
  is refused, and links in a questionnaire do not open.
- **Questions whose choices come from a URL (`choicesByUrl`) do not work in the app**: the page
  requests nothing, and SurveyJS shows a request error under such a question. Put the choices into
  the questionnaire, or use the product question for the questionnaire's products.
- **File and signature questions.** A file question opens WebKit's file picker, for one file or,
  when the question allows several, for several at once. That picker offers to take a photo or a
  video with the camera, so **your app's `Info.plist` needs `NSCameraUsageDescription`**: without
  it iOS ends your app when the patient chooses the camera. The page itself gets no access to the
  camera or the microphone. The answers are sent inside the request as base64 data URLs: large
  photos make large requests. The server takes at most 32 MiB per submission, which leaves about
  24 MB of files, since base64 makes them a third larger. The SDK sends at most 32 MiB less 64 KiB
  of answers, which leaves room for the request's headers; answers over that are not sent: the page
  tells the patient to use smaller files. Set SurveyJS's `maxSize` on your file questions to keep
  each file well below it. The API keeps the answers of file and signature questions at the
  top level of the questionnaire as files of the anamnesis; a file question inside a dynamic panel or
  a matrix keeps its data in the answers.

Without the screen, `rxScale.questionnaires` has `questionnaire(id:)` (the SurveyJS `model` and
`theme` as `[String: RxJSON]`, and `type`, `identifier` and `version`), `products(questionnaireId:)`
and `submit(questionnaireId:data:)`, which returns the anamnesis uid. `submit` sends `data` as it
is; file and signature answers go as the data URLs SurveyJS stores. A refused submit is
`RxError.validation` without fields or messages, because the server's messages can quote answers.
Answers larger than the server takes fail with `RxError.validation` whose one message is the
server's `Request body too large`; the SDK does not send a body over 32 MiB less 64 KiB (counted
in UTF-8 bytes). Each `submit` creates an anamnesis, so the SDK does not repeat a failed one.
Printing a `Questionnaire` leaves out its model and its theme.

For UI automation, the questionnaire screen's accessibility identifiers are stable: the screen is `rx_questionnaire_state_<state>` (`loading`, `ready`, `submitting`, `sent`, `load_failed`, `unavailable`, `closed`), its elements `rx_questionnaire_logo`, `rx_questionnaire_close`, `rx_questionnaire_progress`, `rx_questionnaire_page` (the web view with the questions), `rx_questionnaire_status`, `rx_questionnaire_message` and `rx_questionnaire_retry`. An identifier your app sets on `RxQuestionnaireView` leaves these in place. The questions themselves are web content: XCUITest and Maestro find them by their text.

## Chat

`RxScaleChat` is the chat between the patient and their doctor, one conversation at a time: the
screen `RxChatView`, and without UI `rxScale.chat`. The doctor starts a conversation; your backend
learns its uid from RxScale.

The SDK gets into a conversation with an **invite**: a single-use token your backend gets from the
RxScale Management API for the patient's conversation. Pass a provider for it:

```swift
RxScaleConfiguration(
    // Your backend fetches a new invite for the conversation on every call.
    chatTokenProvider: { conversationUid in try await MyBackend.fetchRxScaleChatInvite(conversationUid) }
)
```

The SDK redeems the invite for a session of that conversation, which it keeps in memory only and
never writes to disk. Before the session runs out (30 seconds before its expiry), and when the API
refuses it, the SDK asks your provider for a new invite. An invite works once: return a new one on
every call. When the API refuses an invite (expired, used before, or for another conversation),
the SDK asks once more; when that one is refused too, the call fails with
`RxError.unauthorized`. An organisation without chat cannot redeem invites: the API refuses them
the same way, without saying why, so that is `RxError.unauthorized` too.
`RxError.featureUnavailable` with `chat` comes only from a chat route, when chat is switched off
for your organisation while a conversation is open. A provider that throws is
`RxError.tokenProvider`, as for the booking token. Without a `chatTokenProvider`, every chat call
stops with a precondition failure before it sends anything.

The SDK has no sign-out call. Create one `RxScale` per signed-in patient and drop it when the
patient signs out: sessions and messages are held only in that instance's memory.

```swift
import RxScaleChat

RxChatView(rx: rxScale, conversationUid: conversationUid) { event in
    switch event {
    case .opened, .messageSent:
        break
    case .sendFailed:
        break // the message stays on the screen with "Send again"
    case .failed(let error):
        showChatError(error)
    }
}
```

- **The conversation.** The screen shows the latest 100 messages and everything that comes after,
  with the patient's and the doctor's messages apart and a separator for each day. Older history is
  not shown. A message the doctor deleted keeps its place as "This message was deleted." Times
  are in the device's time zone, in the language's format, in 24 hours or 12 as the device is set;
  a change of that setting shows when the app comes back to the foreground.
- **Reading.** While the screen is shown and the app is in the foreground, it reads new messages
  every 4 seconds, and the latest 100 again every 15 seconds. In the background it reads nothing;
  back in the foreground it reads at once, on a clock that goes on while the device sleeps. When
  reads fail, it waits longer each time: 4, 8, 16 and 32 seconds, then every 60 seconds, until a
  read works or the app comes back to the foreground. While the screen is showing, it marks the
  conversation as read up to the newest message in the list's visible area. A message the patient
  has not scrolled to is not marked, and the screen does not mark while it is not showing. A mark
  that did not reach the API is sent again. The SDK learns whether your app is in the foreground,
  for those reads, from `UIApplication`'s notifications, which are about the app, not one of its
  scenes.
- **Sending.** The patient's message shows at once, as "Sending…", and the list shows the newest
  message. One that cannot be sent stays with "Not sent" and "Send again"; the SDK does not send it
  again by itself. The API takes a message once, however often it is sent: "Send again" after a
  lost answer does not add it twice. When a send's answer is lost after the API took the message,
  the message shows twice until "Send again": as sent, in the conversation, and as not sent; "Send
  again" then answers the sent message, and the copy goes. A send goes on when the patient leaves
  the screen, a swipe-down of a sheet included. Texts are sent without the white space around them,
  with 1 to 8192 characters, counted as Unicode scalars (an emoji with a skin tone counts two); the
  field says when a text is too long.
- **Typing.** "Your doctor is typing…" shows while the doctor types. The screen tells the doctor
  when the patient types, at most once every 4 seconds.
- **States.** When the chat cannot be loaded, for example because your provider fails without a
  connection (`RxError.tokenProvider`) or the first read fails on the server's side, the screen
  says "The conversation could not be loaded" and offers "Try again". It also tries again by itself
  while the app is in the foreground: after 4 seconds, then 8, 16 and 32 seconds, then every 60
  seconds, and at once when the app comes back to the foreground. When the chat is open but its
  first read fails for the connection, the screen says the patient is offline and loads by itself
  once the connection is back, reading as above. When a read fails while the conversation shows, it
  says "Connection problem. Trying again…" above the messages. When chat is switched off for your
  organisation while the chat is open (`RxError.featureUnavailable` with `chat`) or there is no
  such conversation for the patient (`RxError.notFound`), it says the chat is not available. When
  the API refuses the patient's access (`RxError.unauthorized`, also for an organisation without
  chat), it offers "Try again", which asks your provider for a new invite. These last two do not
  try again by themselves.
- **Events.** `.opened` comes once per screen, when it first shows the conversation. `.failed`
  comes when the screen comes to a state that cannot show the chat, the three above. It does not
  come again while the screen tries again by itself; after "Try again", or after a read that
  worked, a new failure is reported. Events reach `onEvent` only while the screen is shown, on the
  main thread: a send under way when the patient leaves the screen still finishes, and its message
  is sent or stays as not sent, but its `.messageSent` or `.sendFailed` is not reported. A screen
  shown again (back from a screen your app pushed over it) keeps its state and reports nothing
  again.
- **Privacy.** Message texts, what the patient types and both tokens never reach your `RxLogger`,
  an `RxError` or an event. Printing a `ChatMessage` shows `<redacted>` instead of the text. What
  the patient types stays in the screen's memory while the view keeps its identity, never on disk.
- **Senders and kinds of message.** A message from a sender this SDK version does not name
  (`ChatSender.other`, for example a kind of sender the API adds later) shows in the middle, in a
  neutral bubble labelled "Message" ("Nachricht"), and reads "Message" for VoiceOver where a
  doctor's message reads "Your doctor": the SDK does not attribute it to the doctor. A message
  that is not text shows "This message cannot be shown.", like one whose text the server cannot
  return.
- **Accessibility.** The title is a header. Each message is one element for VoiceOver, with its
  sender, its time and its text. A message from the other side that arrives while the screen shows
  is announced once, after what VoiceOver is saying; so are "Your doctor is typing…", the
  connection notice and a state that cannot show the chat. When the screen shows again after
  another screen covered it, the newest message from the other side that came meanwhile is
  announced once, the ones before it are not.
- The screen's texts are in English and German and follow your app's language.

Without the screen, `rxScale.chat` has:

- `open(_:)`: opens the conversation and returns its `ChatSession` (`conversationUid`,
  `expiresAt`). The other calls open it themselves; call it to learn early whether the patient can
  get in.
- `messages(_:)`: an `AsyncThrowingStream` of the messages (`ChatMessage`: `uid`,
  `sequenceNumber`, `sender` `.patient`, `.doctor` or `.other`, `body`, `isDeleted`, `createdAt`,
  `clientMessageUuid`, `delivery` `.sending`, `.sent` or `.failed`), oldest first, with the ones
  this device has not sent yet at the end. It reads as the screen does once you start iterating it,
  for one reader; a reader that falls behind gets the newest list. Streams of one conversation share
  the reads, which stop when the last stream ends. A read that fails with `.network`, `.timeout`,
  `.rateLimited` or `.server` is skipped, and so is the API's fixed `400 {"error": "Bad request"}`,
  which it answers for some failures of its own (`.validation` with that message and no fields).
  The next read waits as the screen's does. Any other error finishes the stream by throwing it, also
  another `.validation` and an answer the SDK cannot read (`.server` with a `2xx` status).
- `send(_:text:)`: sends the message and returns it as the API answered. It is in `messages(_:)` at
  once; when the send fails, it stays there as `.failed`, and `retry(_:message:)` sends it again with
  the same `clientMessageUuid`. A text that is empty or too long is `RxError.validation` on the
  field `body`, without a request; so is `retry(_:message:)` of a message that is not a failed one.
- `markRead(_:upTo:)`: marks the conversation as read up to a sequence number. The marker never
  moves backwards, and a call that failed does not move it: a number at or below the last one the
  API accepted is not sent.
- `typing(_:)`: tells the doctor the patient is typing; at most one call in 4 seconds is sent.
- `typingStatus(_:)`: an `AsyncThrowingStream` of whether the doctor is typing, read as often as the
  API asks while the app is in the foreground. Its failures pass as for `messages(_:)`; after one,
  the next read waits at least 5 seconds, then twice as long after each further failure, at most 60
  seconds.

A conversation uid that cannot be sent in a URL path is `RxError.notFound`, without asking your
provider.

For UI automation, the chat screen's accessibility identifiers are stable: the screen's content below its header (the logo and the title) is `rx_chat_state_<state>` (`loading`, `ready`, `empty`, `offline`, `load_failed`, `unavailable`, `unauthorized`), its elements `rx_chat_logo`, `rx_chat_title`, `rx_chat_status`, `rx_chat_status_detail`, `rx_chat_try_again`, `rx_chat_messages` (the list), `rx_chat_empty`, `rx_chat_day`, `rx_chat_message` (each message, one element whose label is its sender, its time and its text), `rx_chat_message_failed`, `rx_chat_send_again`, `rx_chat_reconnecting`, `rx_chat_typing`, `rx_chat_input`, `rx_chat_send` and `rx_chat_too_long`. Inside a message, its parts carry `rx_chat_message_text`, `rx_chat_message_deleted`, `rx_chat_message_unavailable`, `rx_chat_message_time`, `rx_chat_message_sending` and `rx_chat_message_sender` (the label of a message from a sender this SDK version does not name). VoiceOver reads each message as one element; XCUITest and Maestro find its parts by these identifiers too, and read the whole message through `rx_chat_message`'s label. An identifier your app sets on `RxChatView` leaves these in place.

The screen has no `rx_chat_announcement`, which Android's has: VoiceOver hears new messages through announcements, without an element.

## Storefront

`RxScaleStorefront` lets a patient ask a doctor to review a request through your storefront, and
pay the review fee: the flow `RxStorefrontView`, and without UI `rxScale.storefront`. Name the
storefront in the configuration, with the slug and the publishable key the RxScale admin shows for
it. The publishable key only names the storefront; it may be shipped in the app.

```swift
RxScaleConfiguration(
    storefront: RxStorefrontAddress(slug: "your-storefront", publishableKey: "<the storefront's publishable key>")
)
```

Without a storefront in the configuration, every storefront call fails with
`RxError.featureUnavailable` with `storefront`, and the flow says the storefront is not available.

```swift
import RxScaleStorefront

RxStorefrontView(rx: rxScale) { event in
    switch event {
    case .verified, .submitted:
        break
    case .statusChanged(let status):
        break // for example to update your own screens
    case .failed(let error):
        showStorefrontError(error)
    }
}
```

The flow goes step by step:

1. **Email.** The patient's email address. The storefront sends a 6-digit code to it; the request
   is filed under that address.
2. **Code.** The code from the email, valid for 15 minutes, with "Send a new code" (which voids the
   earlier one). After 5 wrong codes even the right one is refused; the patient asks for a new one.
3. **Questionnaire.** The storefront's questionnaire, on the questionnaire screen of
   `RxScaleQuestionnaire` (see there). Its answers go with the request.
4. **Details.** The further details the storefront asks for, if any. A date of birth is typed as
   `DD.MM.YYYY` or `YYYY-MM-DD`; the patient must be 18 or older.
5. **Address and pharmacy.** The patient's home address, and the email address of the pharmacy the
   signed prescription is sent to, which must not be the patient's own. The country code starts as
   `DE`; a patient who lives elsewhere changes it.
6. **Before paying.** The review fee and the texts the storefront asks the patient to confirm; the
   required ones must be ticked. In test mode the screen says that no money is taken.
7. **Payment.** The payment page opens in Safari View Controller, and only an `https` page. While it
   shows, the app stays in the foreground and the flow reads the request's status; once the payment
   arrived, the page closes by itself. The patient can also close it with "Done"; "Open the payment
   page again" opens it once more.
8. **Status.** How far the request has come, and the pharmacy address the prescription goes to (or
   went to, once it was sent); none for a request that sends no prescription. While the request
   awaits payment, "Open the payment page again" is here too.

- **Back.** The flow's "Back" goes to the previous step and keeps everything the patient entered. A
  confirmed address stays confirmed for an hour from the code request: back on the email step with
  the same address, "Continue" goes on without a new code. Going back to the questionnaire starts it
  over, because the questionnaire screen cannot be given earlier answers yet; its new answers replace
  the ones before. While a call is under way on the code, questionnaire, details, address and review
  steps, the screen hides the navigation bar's back button and turns off the swipe-down of a sheet,
  so that the call's answer is not lost. Inside a `UINavigationController` of your own, turn off its
  `interactivePopGestureRecognizer` for that time as well. On the other steps (email, payment and
  status, and the steps that load the storefront or say it cannot be used), your navigation's back
  leaves the screen and cancels a call under way. Leaving the screen drops what the patient entered.
- **An expired confirmation.** If the confirmation is no longer usable when the patient pays (an
  hour after the code request, say), the flow asks the patient to confirm the address again and then
  comes back to the review, with the answers and everything else kept. A new address that is the
  pharmacy's goes to the address step first.
- **Medicines.** The flow's request names no medicines: the doctor reviews the questionnaire's
  answers and writes the prescription. To name medicines, build the request yourself (below).
- **Status reads.** The status is read only while the app is in the foreground, and at once when it
  comes back: every 4 seconds while the payment is awaited, every 15 seconds once it is paid, and
  every minute while a doctor has the request. A finished request (a prescription sent, a decline, a
  refund, a payment that did not go through) is read again only when the app comes back to the
  foreground. After failed reads the flow waits longer each time, at most a minute, and says the
  status could not be updated. A state this SDK version does not know shows that the request is
  being processed. The waits count on a clock that goes on while the device sleeps. The SDK learns
  whether your app is in the foreground from `UIApplication`'s notifications, as the chat does.
- **Coming back.** The tracking token of the submitted request, and its payment page while the
  request may await payment, are kept in the Keychain of this device, one request per storefront:
  they are the patient's way back to the request. They are readable after the device's first unlock
  and never move to another device in a backup. When the flow opens and a request is kept, it shows
  that request's status. While the request awaits payment, it offers "Open the payment page again",
  for example after the patient left the payment step, or the app ended while the payment page was
  open; the page is dropped once a status read says anything else. Once nothing more happens to the
  request, it offers "Start a new request", and only then. A new request replaces the kept one; if
  it cannot be kept, the one before is forgotten all the same, so that it is never taken for the new
  one. The Keychain keeps its items when the app is deleted, so the first start after the app was
  installed again forgets every kept request, using a marker in the app's `UserDefaults`; before
  the device's first unlock, when neither can be read, nothing is forgotten. The kept request
  belongs to your app: its extensions, and other apps that share a Keychain access group with it,
  neither see nor remove it.
- **Signing out.** Call `try await rxScale.storefront.forgetTrackingToken()` when the patient signs
  out, so the next patient on the device does not see the request. It forgets the kept payment page
  too.
- **What is kept.** Everything else the patient enters lives in memory only while the view keeps its
  identity, never on disk. It is dropped once the request is submitted.
- **Questionnaires with files.** The storefront takes no file answers. A storefront whose
  questionnaire has a file or signature question is refused before the patient starts: the screen
  says the storefront is not available here, and `.failed` carries `RxError.featureUnavailable` with
  `file_questions`. Change the questionnaire in the RxScale admin.
- **Events.** `.verified` when the patient confirmed the code, `.submitted` when the request was sent
  and the payment page opens, `.statusChanged` once per state the screen shows, and `.failed` when
  the flow cannot start: `featureUnavailable` (`storefront`, `file_questions`, or the questionnaire
  screen's `renderer`), `notFound` (no storefront with this slug and key), `server` with a `2xx`
  status (a questionnaire the SDK cannot show), or anything else when the storefront could not be
  loaded and the screen offers "Try again". Events reach `onEvent` on the main thread while the
  screen is shown; those that come while another screen of your app covers it arrive when it shows
  again. No event carries anything the patient entered, or a token.
- **Privacy.** The email address, the code, the details, the address, the pharmacy address, the
  answers, the verification and tracking tokens and the payment page's address never reach your
  `RxLogger`, an `RxError`, an event or an accessibility identifier. Printing the models shows
  `<redacted>` for them.
- **Accessibility.** Each step's title is a header, and VoiceOver hears each new step by its title.
  Each field is one element with its label, its value and its problem; each text to confirm is one
  element with its text, "(required)" and its problem. A change of status and a step's message are
  announced once, after what VoiceOver is saying. Nothing is said over the payment page; once it
  closes, VoiceOver hears the step and the status the flow shows then, such as the payment that
  arrived.
- The flow's texts are in English and German and follow your app's language.

Without the flow, `rxScale.storefront` has:

- `configurator()`: what the storefront offers (`StorefrontConfigurator`: `slug`, `displayName`,
  `supportEmail`, `continueURL`, `isTestMode`, `reviewFee` in cents, `questionnaire` with its `model`
  and `theme` as `RxJSON`, `acknowledgments`, `profileFields`). A storefront that cannot take
  payments at the moment is `RxError.validation` with the message `This storefront cannot take
  payments right now`.
- `requestCode(email:)`: sends the patient a code. The API answers the same whether or not it sent
  one, so that nobody learns which addresses it knows: if no code arrives, the patient checks the
  address and asks again a minute later.
- `confirm(email:code:)`: returns the verification token for the request. A wrong, expired, used or
  void code is `RxError.validation` with the message `Invalid or expired code`.
- `submitRequest(_:)`: submits the request (`StorefrontRequest`: the verification token, the
  questionnaire's answers, the pharmacy's email, the delivery address, the medicines as
  `StorefrontLine`s if any, the uids of the confirmed texts, the details by key) and returns the
  `SubmittedRequest` with `checkoutURL` and `trackingToken`. It keeps the tracking token before it
  returns, also when the calling task is cancelled once the request exists. The SDK keeps the
  payment page only for its own screen: without the screen, keep `checkoutURL` yourself if you want
  to offer the page again. A refusal is `RxError.validation` naming the field
  (`delivery_address.country`), or with messages that belong to no field. Medicine quantities over
  the storefront's limit name the limit and every line: `cart_quantity`, `max_grams` and
  `lines.<index>.quantity`. A verification token that expired (an hour after the code was asked
  for), was used or belongs to another storefront is `RxError.notFound`.
- `status(trackingToken:)`: the request's `StorefrontRequestStatus` (`status`, `submittedAt`,
  `destination` with `pharmacyEmail` and `canChange`). `StorefrontStatus` is `.awaitingPayment`,
  `.paymentFailed`, `.awaitingReview`, `.inReview`, `.signed`, `.declined`, `.refunded`,
  `.needsAttention`, or `.unknown` for a state this SDK version does not know. An unknown, expired or
  withdrawn tracking token is `RxError.notFound`.
- `setDestinationPharmacyEmail(trackingToken:email:)`: sends the prescription to another pharmacy
  while `canChange` allows it; when a prescription was sent already, the new pharmacy gets it by
  email. It returns the new `StorefrontDestination`. It takes the tracking token because the API
  requires it: the token is what authorises the change, as it authorises the status read. Pass the
  kept one (`savedTrackingToken()`) or the one `submitRequest(_:)` returned.
- `savedTrackingToken()` and `forgetTrackingToken()`: the kept tracking token of this storefront,
  and forgetting the kept request.

`requestCode(email:)`, `submitRequest(_:)` and `setDestinationPharmacyEmail(trackingToken:email:)`
are not repeated after a failure: each sends an email or opens a payment. Too many calls from one
device in a short time are `RxError.rateLimited`; wait a minute. Treat the checkout address and the
tracking token as credentials: keep them out of your logs.

For UI automation, the storefront flow's accessibility identifiers are stable: the screen's content is `rx_storefront_state_<step>` (`loading`, `load_failed`, `unavailable`, `refused`, `email`, `code`, `questionnaire`, `details`, `address`, `review`, `payment`, `status`), its elements `rx_storefront_logo`, `rx_storefront_back`, `rx_storefront_title`, `rx_storefront_text`, `rx_storefront_notice`, `rx_storefront_progress`, `rx_storefront_email`, `rx_storefront_send_code`, `rx_storefront_code`, `rx_storefront_confirm`, `rx_storefront_resend`, `rx_storefront_profile_<key>` (each detail, by its key), `rx_storefront_first_name`, `rx_storefront_last_name`, `rx_storefront_street`, `rx_storefront_house_number`, `rx_storefront_zip_code`, `rx_storefront_city`, `rx_storefront_country`, `rx_storefront_pharmacy_email`, `rx_storefront_continue`, `rx_storefront_fee`, `rx_storefront_test_mode`, `rx_storefront_acknowledgment_<n>` (each text to confirm, from 0), `rx_storefront_pay`, `rx_storefront_open_payment`, `rx_storefront_status`, `rx_storefront_status_detail`, `rx_storefront_status_stale`, `rx_storefront_destination`, `rx_storefront_new_request` and `rx_storefront_try_again`. On the email step, `rx_storefront_send_code` reads "Continue" when the address is confirmed already. Each field's label, and its problem when it has one, are its accessibility label. The questionnaire step shows the questionnaire screen with its own `rx_questionnaire_*` identifiers. An identifier your app sets on `RxStorefrontView` leaves these in place.

The flow has no `rx_storefront_announcement`, which Android's has: VoiceOver hears a change of status and a step's message through announcements, without an element.

## Errors

Every failure of an SDK call is an `RxError`, also when your token provider throws or returns a
token that an HTTP header cannot carry (`RxError.tokenProvider`). The exceptions: a call that
needs a provider you did not configure stops with a precondition failure before sending anything
(a storefront call without a storefront in the configuration is `RxError.featureUnavailable` with
`storefront` instead), and cancelling the calling task throws `CancellationError`.

```swift
do {
    // any SDK call
} catch let error as RxError {
    switch error {
    case .validation(let fields, let messages):
        showFieldErrors(fields, messages)
    case .rateLimited(let retryAfter):
        retryLater(after: retryAfter)
    case .notFound:
        showNotFound()
    case .network, .timeout:
        showOffline()
    default:
        showGenericError()
    }
}
```

| Case | When |
|---|---|
| `network(underlying:)` | The request did not reach the server or the connection broke. Its description names the method and the route with placeholders for its values, such as `POST /v1/scheduling/appointments/{uid}/join`, never the values or the query string; `underlying` is a `URLError` with the failure's code. |
| `timeout` | The server did not answer in time. |
| `rateLimited(retryAfter:)` | Too many requests; `retryAfter` is set (in seconds) when the server sent `Retry-After`. |
| `notFound` | The resource does not exist, or the token does not grant access to it. |
| `validation(fields:messages:)` | The request was refused as invalid. |
| `conflict(message:)` | The request conflicts with the current state, e.g. a time slot already taken. |
| `paymentRequired` | Payment is required first. |
| `server(status:)` | The server failed. |
| `unauthorized(code:)` | The token was refused; for the chat, the invites or the session. |
| `featureUnavailable(feature:)` | The feature cannot be used: it is not enabled for your organisation, or it is not available on this device or in this app. For the chat, `chat` comes when chat is switched off while a conversation is open; an organisation without chat gets `unauthorized` when the SDK redeems an invite. The questionnaire screen reports `renderer` when the app cannot load the SDK's questionnaire page, or WebKit cannot set up its protections. The storefront reports `storefront` without a storefront in the configuration, and `file_questions` for a questionnaire with file or signature questions. |
| `tokenProvider(underlying:)` | Your token provider threw `underlying` (your error, as thrown), or returned a token with a line break or another character that HTTP headers do not allow. The error never contains a token your provider returned. |

Requests that are safe to repeat (GET, HEAD, PUT, DELETE, and POST with an `Idempotency-Key`
header) are retried up to twice after a network failure or a `502`, `503` or `504`. A 404 on a
call that sent the booking token is sent once more after a fresh token, including a POST with
no `Idempotency-Key`. The same request is sent again, so a key it already carries is reused.
There is no wait. A second 404 is the result.

## Logging

Pass an `RxLogger` to receive the SDK's events, for example to forward them to your crash
reporting:

```swift
RxScaleConfiguration(
    logger: RxLogger { event in
        print("RxScale", event.name, event.attributes)
    }
)
```

Events carry names and status codes only, never request or response bodies, tokens, names or
answers.

The questionnaire screen adds `questionnaire_message_refused` (a message from another frame or
origin than the page's), `questionnaire_message_ignored` (a message that is not one of the page's,
or not expected now) and `questionnaire_page_error` (the page reported an error; its `code` is
`invalid_message`, `invalid_init`, `render_failed` or `unknown`).

The chat adds `chat_invite_refused` (warning: the API refused an invite from your chat token
provider; `attempt` is `1` or `2`), `chat_session_refused` (info: the API refused the session,
and the SDK asks your provider for a new invite) and `chat_sync_failed` (error: the reads met a
failure they do not expect and ended; `error` is its type's name). A chat token provider that
throws is logged as `http_error` with `status` `token_provider`, as the booking-token provider is.

The storefront adds `storefront_tracking_token_not_saved` (warning: the request could not be kept,
and the one kept before was forgotten; the request goes on, and the flow shows its status until it
leaves), `storefront_tracking_token_unreadable` (warning: a kept tracking token or payment page
held no text the SDK wrote, and was dropped) and `storefront_tracking_token_unavailable` (warning:
the Keychain could not be read now, for example before the device's first unlock; the value stays
for the next read, and `error` is the Keychain's status, such as `-25308`).

## Privacy manifests

The libraries that send the patient's data to the RxScale API ship a privacy manifest
(`PrivacyInfo.xcprivacy`), which Xcode adds to your app's privacy report. None of them tracks.
Each declares the data it sends, linked to the patient and used for your app's own function:

| Library | Data | Why |
|---|---|---|
| `RxScaleScheduling` | Health | The consultations the patient books, and their visit reasons. |
| `RxScaleQuestionnaire` | Health, photos or videos | The questionnaire's answers, and the photos a file question uploads. |
| `RxScaleChat` | Other user content, health | The messages, which are the patient's health communication with their doctor. |
| `RxScaleStorefront` | Name, email address, phone number, physical address, health, purchase history, other data | The code's address, the patient's details (a phone number and a date of birth when the storefront asks for them), the delivery address, the questionnaire's answers, and the paid request. |

`RxScaleStorefront` also declares its use of `UserDefaults`, which marks the app's installation
for the kept request, for its own data only (reason `CA92.1`). `RxScaleCore` and `RxScaleUI` need
no manifest. Your app's privacy details in App Store Connect are still yours to complete, for
everything your app sends.

## Verifying a release

Every release commit and version tag in this repository is signed with this SSH key
(fingerprint `SHA256:sdumAstf/kwim7krvQz1fAkJmDMgdKfMYzBejbwomAQ`):

```text
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPidTeL/tvgbOzM6ZkbX6wn31L4dIKCZa1nXbaokjmaN
```

To check a tag, name the key as an allowed signer and let Git verify the tag:

```bash
echo 'noreply@rxscale.com namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPidTeL/tvgbOzM6ZkbX6wn31L4dIKCZa1nXbaokjmaN' > allowed_signers
git -c gpg.ssh.allowedSignersFile=allowed_signers verify-tag v0.1.0
```

Git answers `Good "git" signature for noreply@rxscale.com`, followed by the fingerprint above.
GitHub shows these commits and tags as "Unverified", because the key belongs to no GitHub
account. `git verify-tag` is the check to rely on.

## Building from source

```bash
swift build
swift test
```

Needs Xcode 16 or later on macOS. These tests run on the Mac and need no simulator. The code paths
that only exist on iOS (UIKit) are tested on the iOS Simulator:

```bash
xcodebuild test -scheme RxScalePatientKit-Package -destination 'platform=iOS Simulator,name=iPhone 16'
```

## License

Apache License 2.0, see [LICENSE](LICENSE) and [NOTICE](NOTICE).

`RxScaleQuestionnaire` bundles a build of [SurveyJS](https://github.com/surveyjs/survey-library)
(MIT) and the libraries it is built with; their licences are in
`Sources/RxScaleQuestionnaire/Resources/renderer/THIRD_PARTY_NOTICES.txt`.

Questions and bug reports: open an issue in this repository.
