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

import Foundation
import os.log

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct FirebaseGenerativeAIServiceLogger: GenerativeAIServiceLogger {
  let projectID: String

  func didCreateRequest(_ request: URLRequest, body: Data?) {
    #if DEBUG
      guard AILog.additionalLoggingEnabled() else {
        return
      }
      let command = cURLCommand(from: request, body: body)
      os_log(.debug, log: AILog.logObject, """
      \(AILog.service) Creating request with the equivalent cURL command:
      ----- cURL command -----
      \(command, privacy: .private)
      ------------------------
      """)
    #endif // DEBUG
  }

  func didReceiveNonHTTPResponse(_ response: URLResponse) {
    AILog.error(
      code: .generativeAIServiceNonHTTPResponse,
      "Response wasn't an HTTP response, internal error \(response)"
    )
  }

  func didReceiveResponseError(_ response: HTTPURLResponse, body: Data) {
    AILog.error(
      code: .loadRequestResponseError,
      "The server responded with an error: \(response)"
    )
    if let responseString = String(data: body, encoding: .utf8) {
      AILog.error(
        code: .loadRequestResponseErrorPayload,
        "Response payload: \(responseString)"
      )
    }
  }

  func didReceiveStreamResponseError(_ response: HTTPURLResponse, body: String) {
    AILog.error(
      code: .loadRequestStreamResponseError,
      "The server responded with an error: \(response)"
    )
    AILog.error(
      code: .loadRequestStreamResponseErrorPayload,
      "Response payload: \(body)"
    )
  }

  func didReceiveStreamLine(_ line: String) {
    AILog.debug(code: .loadRequestStreamResponseLine, "Stream response: \(line)")
  }

  func didDecodeBackendError(_ error: BackendError) {
    if error.isVertexAIInFirebaseServiceDisabledError() {
      AILog.error(code: .vertexAIInFirebaseAPIDisabled, """
      The Firebase AI SDK requires the Firebase AI API \
      (`firebasevertexai.googleapis.com`) to be enabled in your Firebase project. Enable this API \
      by visiting the Firebase Console at
      https://console.firebase.google.com/project/\(projectID)/genai/ and clicking "Get started". \
      If you enabled this API recently, wait a few minutes for the action to propagate to our \
      systems and then retry.
      """)
    }
  }

  func didFailToParseResponse(data: Data, error: Error) {
    if let json = String(data: data, encoding: .utf8) {
      AILog.error(code: .loadRequestParseResponseFailedJSON, "JSON response: \(json)")
    }
    AILog.error(
      code: .loadRequestParseResponseFailedJSONError,
      "Error decoding server JSON: \(error)"
    )
  }

  #if DEBUG
    private func cURLCommand(from request: URLRequest, body: Data?) -> String {
      var returnValue = "curl "
      if let allHeaders = request.allHTTPHeaderFields {
        for (key, value) in allHeaders {
          returnValue += "-H '\(key): \(value)' "
        }
      }

      guard let url = request.url else { return "" }
      returnValue += "'\(url.absoluteString)' "

      guard let body,
            let jsonStr = String(bytes: body, encoding: .utf8) else { return "" }
      let escapedJSON = jsonStr.replacingOccurrences(of: "'", with: "'\\''")
      returnValue += "-d '\(escapedJSON)'"

      return returnValue
    }
  #endif // DEBUG
}
