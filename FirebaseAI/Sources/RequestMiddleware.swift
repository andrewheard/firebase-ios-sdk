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

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
protocol UnaryRequestMiddleware: Sendable {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> UnaryResponse
  ) async throws -> UnaryResponse
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
protocol StreamingRequestMiddleware: Sendable {
  func intercept(
    _ request: URLRequest,
    body: Data?,
    next: @Sendable (URLRequest, Data?) async throws -> StreamingResponse
  ) async throws -> StreamingResponse
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct UnaryResponse: Sendable {
  let response: HTTPURLResponse
  let body: Data
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct StreamingResponse: Sendable {
  let response: HTTPURLResponse
  let stream: URLSession.AsyncBytes
}
