# Changelog

## 0.1.0 — 2026-12-21

### Features

- First release of the `RxScaleCore` and `RxScaleUI` libraries (iOS 16, Xcode 16 or later), with `RxScale(configuration:)` as the entry point. `bookingTokenProvider` fetches tokens from your backend; the SDK keeps them in memory and asks again shortly before they expire. Failures are typed `RxError` cases, safe requests are retried, and an `RxLogger` receives events without personal data. `RxTheme` sets colours, logo and font; an unset primary colour comes from your app's tint.

- New `RxScaleChat` library: `RxChatView(rx:conversationUid:onEvent:)` shows the patient's chat with their doctor in your theme, with "Send again", typing and read marker; messages from a sender type this version does not know show with a neutral label. A chat that cannot load tries again by itself. Without UI: `rxScale.chat` (`open`, `messages`, `send`, `retry`, `markRead`, `typing`, `typingStatus`). Invites come from `chatTokenProvider`; the session stays in memory. Identifiers: `rx_chat_*`.

- `RxError.network(underlying:)` names the method and the route of the failed request in its description, for example `The network request failed: POST /v1/scheduling/slots/search`. A value in the route, such as an appointment uid, appears only as a placeholder (`{uid}`), and the query string never appears. The `underlying` `URLError` keeps the failure's code, and its `failingURL` holds neither the values nor the query.

- Create one `RxScale` per signed-in patient and drop it when the patient signs out: the tokens and sessions it fetched for that patient live in the instance, and the SDK has no sign-out call.

- `RxScaleScheduling`, `RxScaleQuestionnaire`, `RxScaleChat` and `RxScaleStorefront` ship a privacy manifest (`PrivacyInfo.xcprivacy`) that declares the data each sends to the RxScale API, and no tracking; `RxScaleStorefront` also declares its use of `UserDefaults` (reason `CA92.1`). Xcode adds them to your app's privacy report.

- `RxQuestionnaireView` shows the standard question types, product dropdowns and date pickers. A question of another custom type does not appear on the page, and the patient's other answers are submitted without it.

- New `RxScaleQuestionnaire` library: `RxQuestionnaireView(rx:questionnaireId:locale:onResult:)` shows a questionnaire in your theme and submits the answers; `onResult` gets `.completed(anamnesisUid:)`, `.cancelled` or `.failed(_:)`. Without UI: `rxScale.questionnaires` (`questionnaire`, `products`, `submit`). A bundled SurveyJS build renders the pages in a web view that loads only questionnaire images on `api.rxscale.com`, so `choicesByUrl` questions fail. Needs `NSCameraUsageDescription`.

- New `RxScaleScheduling` library, used as `rxScale.scheduling`: `appointmentTypes`, `searchSlots` (windows of up to 31 days), `hold`, `confirm`, `cancel`, `rebook` and `join`. A repeated `hold` or `rebook` reuses its idempotency key. Only unpriced appointment types can be confirmed; a priced one gives `.paymentRequired`. `join` returns a `JoinPayload`; `canJoin` and `isOutsideJoinWindow` cover the join window. Printing these values hides the token, the room name and the patient's reasons.

- New `RxScaleStorefront` library: `RxStorefrontView(rx:onEvent:)` runs a request for a doctor's review through your storefront, from the email code to the paid request's status, in your theme; payment opens in Safari View Controller, and a questionnaire with file questions is refused. Without UI: `rxScale.storefront` (`configurator`, `requestCode`, `confirm`, `submitRequest`, `status`, `setDestinationPharmacyEmail`, `savedTrackingToken`, `forgetTrackingToken`). Identifiers: `rx_storefront_*`.

- SDK calls that need a booking token at the same time share one call of your `bookingTokenProvider`. A cancelled SDK call stops waiting at once; the provider call is cancelled only when no other SDK call waits for it, and the SDK sets no timeout of its own. When your provider throws, or returns a token that an HTTP header cannot carry, the call fails with `RxError.tokenProvider(underlying:)`, which never contains the token, and your `RxLogger` gets an `http_error` event.

### Fixes

- A call that sends the booking token and receives 404 asks your `bookingTokenProvider` for a new token and sends that call once more, without waiting. The same request is sent again, so an `Idempotency-Key` it already carries is reused. A second 404 is still `RxError.notFound`. A call that did not send the booking token is unchanged.

- Closing `RxChatView`, or ending a `rxScale.chat.messages(_:)` stream, while a read of the conversation arrives returns at once. Before, both could wait for each other, and the thread that ended the stream (the main thread when the chat screen closed) stopped responding.

- The chat screen marks a conversation as read up to the newest message on screen, and only while that screen is showing. A message the list has not reached is not marked, and a mark that did not reach the API is sent again.

- `confirm` sends an idempotency key and keeps it for every retry of the same hold. A network failure or a 502, 503 or 504 is retried with that key. A timeout is not retried by itself; call `confirm` again with the same hold and it sends the same key. When the appointment is already booked, that call returns the appointment.

- Questionnaire images load from the origin of the configured `RxEnvironment`. Before, the questionnaire page allowed images from the production API only, so they did not show with any other environment. The environment must use `https` for images to show. The page still makes no other network connection.

- A questionnaire question whose type this SDK does not render is left out of the form. It is not shown, and a required question of such a type does not block completing the questionnaire. When every question is of such a type, the questionnaire can still be completed and submits the answers that remain.

- The README explains how to check that a release tag is signed by RxScale: it lists the SSH key that signs every release commit and tag, and the `git verify-tag` command that checks it.

<!-- released-fragments: 9cafd7b76c12ab0c,7c90fb45a79ba1b8,c64e2f9f393863e9,530779e6d1fed9b2,4e1f056e37c6185e,1ba9b872f08ff48b,6370e24359cb8700,a4043dd666440b63,4e56b80096a5ec95,805477842e9aacf8,9502de7a9fadce42,5eb88762632a8630,e0792d3b6e6109b7,72b3c4d5db0bb812,61242a241fc04a7c,cecd4dd95a54eb6a,4cd03b54d21aced9,cb589a20427a4a61,6d1e42438764d683,42a1496fa5595ffb,24592274084315d7,30aa08d8c983db72,2f2d36d5d8e66030 -->
