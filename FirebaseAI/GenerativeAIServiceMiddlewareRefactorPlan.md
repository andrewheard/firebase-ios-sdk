# GenerativeAIService Middleware Refactor Plan

## Goal

Refactor `GenerativeAIService` so it can act as a generic Gemini API client without depending on Firebase or Apple-platform-specific Firebase code. Firebase-specific headers, authentication, App Check, app metadata, and logging should move into higher-layer middleware that is configured by `FirebaseAI`.

This keeps the current Firebase AI behavior intact while making it possible to reuse the service for a future Linux-compatible Gemini client.

## Current Coupling

`GenerativeAIService` currently owns both generic client behavior and Firebase behavior.

Generic behavior that should remain in `GenerativeAIService`:

- Build a `URLRequest` from `GenerativeAIRequest.getURL()`.
- Set `POST`, `Content-Type`, timeout, and JSON body.
- Send unary requests with `URLSession.data(for:)`.
- Send streaming requests with `URLSession.bytes(for:)`.
- Validate `HTTPURLResponse`.
- Decode success responses.
- Decode backend error payloads.
- Parse server-sent event lines for streaming responses.

Firebase-specific behavior that should move out:

- `FirebaseInfo` storage.
- Firebase API key header.
- Firebase Auth token header.
- App Check token header.
- Firebase app ID and app version headers.
- iOS bundle identifier header.
- `fire/<FirebaseVersion()>` client tag.
- Firebase-specific backend error logging that references the Firebase Console.
- `AILog` and `os.log` cURL/debug logging.

## Middleware Shape

Use two separate middleware protocols, one for unary requests and one for streaming requests. This avoids forcing streaming into the same response shape as unary JSON requests.

```swift
protocol UnaryRequestMiddleware: Sendable {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> UnaryResponse
  ) async throws -> UnaryResponse
}

protocol StreamingRequestMiddleware: Sendable {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> StreamingResponse
  ) async throws -> StreamingResponse
}
```

Response wrappers:

```swift
struct UnaryResponse: Sendable {
  let response: HTTPURLResponse
  let body: Data
}

struct StreamingResponse: Sendable {
  let response: HTTPURLResponse
  let stream: URLSession.AsyncBytes
}
```

Do not add `GenerativeAIRequestContext` yet. The current use cases do not need operation-specific metadata, and the Firebase middleware can capture everything it needs in initializer state.

## GenerativeAIService Target Shape

`GenerativeAIService` should be initialized with a `URLSession` and middleware stacks:

```swift
struct GenerativeAIService {
  let urlSession: URLSession
  let unaryMiddlewares: [any UnaryRequestMiddleware]
  let streamingMiddlewares: [any StreamingRequestMiddleware]
}
```

The service should:

1. Create the base `URLRequest`.
2. Encode the request body to `Data` once.
3. Run the unary or streaming middleware chain.
4. Use `URLSession` as the final transport.
5. Parse the response body or stream after the middleware chain returns.

The middleware chain should follow the `ClientMiddleware` pattern from `swift-openapi-generator`: each middleware receives a request, body, and `next` closure. It may mutate the request, inspect or transform the response, log, retry, or short-circuit.

## Firebase Middleware

Create a Firebase-specific middleware that owns Firebase request decoration:

```swift
struct FirebaseRequestMiddleware: Sendable {
  let firebaseInfo: FirebaseInfo
}
```

It can conform to both protocols if unary and streaming header behavior remains identical.

Responsibilities:

- Prefer debug gCloud bearer token when available.
- Otherwise set `x-goog-api-key` from `firebaseInfo.apiKey`.
- Set `Authorization: Firebase <token>` when Firebase Auth is available and no debug bearer token is used.
- Fetch App Check token and set `X-Firebase-AppCheck`.
- Set `X-Firebase-AppId` and `X-Firebase-AppVersion` when data collection is enabled.
- Set `x-ios-bundle-identifier` where available.
- Set `x-goog-api-client` with the generic Swift tag and Firebase version tag.

Remove the App Check `domain` argument from this path if it is only being used as an error-domain label. That value should not shape the generic client or middleware API.

## Logging Middleware

Move Firebase logging out of `GenerativeAIService` into Firebase-owned middleware.

Possible type:

```swift
struct FirebaseLoggingMiddleware: Sendable {}
```

Responsibilities:

- Log cURL command in debug builds when additional logging is enabled.
- Log non-200 response metadata and payloads.
- Log streaming response lines if existing behavior should be preserved.
- Log response decoding failures with payload and decoding error.
- Log Firebase-specific backend guidance, including the Firebase Console URL for API enablement errors.

If response decoding remains after middleware execution inside `GenerativeAIService`, expose a narrow logging hook instead of importing `AILog` into the generic service.

## Client Tags

Split client tags by ownership:

- Generic service/client owns `gl-swift/5`.
- Firebase middleware owns `fire/<FirebaseVersion()>`.

This prevents a future non-Firebase Gemini client from importing FirebaseCore solely to construct the client tag.

## LiveSessionService Follow-Up

`LiveSessionService.createWebsocket()` duplicates much of the same Firebase header logic. After the unary/streaming request middleware is introduced, evaluate whether WebSocket setup should reuse the same Firebase request decoration.

Options:

1. Add a small shared Firebase request decorator used by both HTTP middleware and Live WebSocket creation.
2. Add a third WebSocket-specific middleware protocol only if WebSocket behavior needs full interception.

Prefer option 1 unless WebSocket request/response interception becomes necessary.

## Migration Steps

1. [Done] Add `UnaryRequestMiddleware`, `StreamingRequestMiddleware`, `UnaryResponse`, and `StreamingResponse`.
2. [Done] Update `GenerativeAIService` to accept middleware stacks instead of `FirebaseInfo`.
3. [Done] Implement middleware chain composition for unary and streaming requests.
4. [Done] Move Firebase header/auth/App Check/app metadata logic into `FirebaseRequestMiddleware`.
5. [Done] Move Firebase logging and Firebase-specific backend error guidance into Firebase-owned middleware or narrow hooks.
6. [Done] Update `FirebaseAI`, `GenerativeModel`, `ImagenModel`, `TemplateGenerativeModel`, and `TemplateImagenModel` to pass configured middleware stacks.
7. Update tests to assert generic service behavior separately from Firebase middleware behavior.
8. Consider reusing Firebase request decoration in `LiveSessionService` after the main refactor is stable.

## Progress Notes

- Added `RequestMiddleware.swift` with separate unary and streaming middleware protocols plus response wrappers.
- Refactored `GenerativeAIService` to build generic base requests, encode bodies once, compose middleware chains, and use `URLSession` only as the final transport.
- Added `FirebaseRequestMiddleware` for Firebase API key, Auth, App Check, app metadata, bundle ID, and Firebase client tag headers.
- Added a Firebase-owned `GenerativeAIService` convenience initializer so existing model constructors continue to inject Firebase behavior without keeping Firebase imports in `GenerativeAIService.swift`.
- Added `FirebaseGenerativeAIServiceLogger` as a narrow logging hook for cURL/debug logging, response payload logging, stream-line logging, parse failures, and Firebase API-disabled guidance.
- Removed the App Check helper's caller-provided `domain` argument and switched its internal error domain to `com.google.firebase.firebaseai.AppCheck`.
- Updated `LiveSessionService` to use the Firebase middleware's version tag and the simplified App Check helper.
- Updated template model types to store `projectID` explicitly instead of reading it from `GenerativeAIService`.
- Updated template model tests and the shared request test utility for the new explicit project ID and Firebase version tag location.
- Verified live diagnostics for touched source files and completed a successful project build.
- Completed a successful build-for-testing pass.
- Checked the active `FirebaseAILogic` test plan; it currently reports zero enabled tests, so no focused XCTest subset was run from this scheme.

## Test Plan

Generic service tests:

- Builds `POST` requests with JSON body, timeout, and `Content-Type`.
- Sends unary requests through middleware in order.
- Sends streaming requests through middleware in order.
- Preserves response parsing and backend error decoding.
- Parses server-sent event streaming responses.

Firebase middleware tests:

- Adds API key when no debug bearer token is present.
- Uses debug bearer token instead of API key and Firebase Auth when configured.
- Adds Firebase Auth token when available.
- Adds App Check token when available.
- Adds Firebase app ID and app version only when data collection is enabled.
- Adds bundle identifier where available.
- Adds expected `x-goog-api-client` tags.

Logging/error tests:

- Non-200 unary responses log response metadata and payload through Firebase logging.
- Non-200 streaming responses log response metadata and payload through Firebase logging.
- Firebase API-disabled backend errors still include Firebase Console guidance with the project ID.

## Non-Goals

- Do not introduce new external dependencies.
- Do not make middleware public API yet.
- Do not redesign request model types.
- Do not complete the Linux target split in this refactor.
- Do not refactor unrelated FirebaseAI model APIs unless needed to inject the new service shape.
