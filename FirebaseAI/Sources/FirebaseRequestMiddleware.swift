// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import FirebaseCore
import Foundation

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct FirebaseRequestMiddleware: Sendable {
  /// The Firebase SDK version in the format `fire/<version>`.
  static let firebaseVersionTag = "fire/\(FirebaseVersion())"

  let firebaseInfo: FirebaseInfo

  func applyFirebaseHeaders(to request: URLRequest) async throws -> URLRequest {
    var request = request
    #if DEBUG
      let accessToken = ProcessInfo.processInfo.environment[Constants.gCloudAccessTokenEnvVarKey]
    #else
      let accessToken: String? = nil
    #endif // DEBUG

    if let accessToken {
      request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    } else {
      request.setValue(firebaseInfo.apiKey, forHTTPHeaderField: "x-goog-api-key")
    }

    if let bundleID = Bundle.main.bundleIdentifier {
      request.setValue(bundleID, forHTTPHeaderField: "x-ios-bundle-identifier")
    }

    request.setValue(
      "\(GenerativeAIService.languageTag) \(Self.firebaseVersionTag)",
      forHTTPHeaderField: "x-goog-api-client"
    )

    if let appCheck = firebaseInfo.appCheck {
      let tokenResult = try await appCheck.fetchAppCheckToken(
        limitedUse: firebaseInfo.useLimitedUseAppCheckTokens
      )
      request.setValue(tokenResult.token, forHTTPHeaderField: "X-Firebase-AppCheck")
      if let error = tokenResult.error {
        AILog.error(
          code: .appCheckTokenFetchFailed,
          "Failed to fetch AppCheck token. Error: \(error)"
        )
      }
    }

    if let auth = firebaseInfo.auth,
       let authToken = try await auth.getToken(forcingRefresh: false),
       accessToken == nil {
      request.setValue("Firebase \(authToken)", forHTTPHeaderField: "Authorization")
    }

    if firebaseInfo.app.isDataCollectionDefaultEnabled {
      request.setValue(firebaseInfo.firebaseAppID, forHTTPHeaderField: "X-Firebase-AppId")
      if let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
        request.setValue(appVersion, forHTTPHeaderField: "X-Firebase-AppVersion")
      }
    }

    return request
  }
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
extension FirebaseRequestMiddleware: UnaryRequestMiddleware {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> UnaryResponse
  ) async throws -> UnaryResponse {
    let request = try await applyFirebaseHeaders(to: request)
    return try await next(request, body)
  }
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
extension FirebaseRequestMiddleware: StreamingRequestMiddleware {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> StreamingResponse
  ) async throws -> StreamingResponse {
    let request = try await applyFirebaseHeaders(to: request)
    return try await next(request, body)
  }
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
extension GenerativeAIService {
  init(firebaseInfo: FirebaseInfo, urlSession: URLSession) {
    let firebaseRequestMiddleware = FirebaseRequestMiddleware(firebaseInfo: firebaseInfo)
    self.init(
      urlSession: urlSession,
      unaryMiddlewares: [firebaseRequestMiddleware],
      streamingMiddlewares: [firebaseRequestMiddleware],
      logger: FirebaseGenerativeAIServiceLogger(projectID: firebaseInfo.projectID)
    )
  }
}
