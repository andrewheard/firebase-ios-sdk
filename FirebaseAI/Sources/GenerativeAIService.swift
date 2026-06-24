// Copyright 2023 Google LLC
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
protocol GenerativeAIServiceLogger: Sendable {
  func didCreateRequest(_ request: URLRequest, body: Data?)
  func didReceiveNonHTTPResponse(_ response: URLResponse)
  func didReceiveResponseError(_ response: HTTPURLResponse, body: Data)
  func didReceiveStreamResponseError(_ response: HTTPURLResponse, body: String)
  func didReceiveStreamLine(_ line: String)
  func didDecodeBackendError(_ error: BackendError)
  func didFailToParseResponse(data: Data, error: Error)
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct NoopGenerativeAIServiceLogger: GenerativeAIServiceLogger {
  func didCreateRequest(_ request: URLRequest, body: Data?) {}
  func didReceiveNonHTTPResponse(_ response: URLResponse) {}
  func didReceiveResponseError(_ response: HTTPURLResponse, body: Data) {}
  func didReceiveStreamResponseError(_ response: HTTPURLResponse, body: String) {}
  func didReceiveStreamLine(_ line: String) {}
  func didDecodeBackendError(_ error: BackendError) {}
  func didFailToParseResponse(data: Data, error: Error) {}
}

@available(iOS 15.0, macOS 12.0, macCatalyst 15.0, tvOS 15.0, watchOS 8.0, *)
struct GenerativeAIService {
  /// The language of the SDK in the format `gl-<language>/<version>`.
  static let languageTag = "gl-swift/5"

  private let urlSession: URLSession
  private let unaryMiddlewares: [any UnaryRequestMiddleware]
  private let streamingMiddlewares: [any StreamingRequestMiddleware]
  private let logger: any GenerativeAIServiceLogger

  init(
    urlSession: URLSession,
    unaryMiddlewares: [any UnaryRequestMiddleware] = [],
    streamingMiddlewares: [any StreamingRequestMiddleware] = [],
    logger: any GenerativeAIServiceLogger = NoopGenerativeAIServiceLogger()
  ) {
    self.urlSession = urlSession
    self.unaryMiddlewares = unaryMiddlewares
    self.streamingMiddlewares = streamingMiddlewares
    self.logger = logger
  }

  func loadRequest<T: GenerativeAIRequest>(request: T) async throws -> T.Response {
    let urlRequest = try urlRequest(request: request)
    let body = try JSONEncoder().encode(request)
    logger.didCreateRequest(urlRequest, body: body)

    let unaryResponse = try await loadUnaryRequest(urlRequest, body: body)
    let response = unaryResponse.response
    let data = unaryResponse.body

    // Verify the status code is 200
    guard response.statusCode == 200 else {
      logger.didReceiveResponseError(response, body: data)
      throw parseError(responseData: data)
    }

    return try parseResponse(T.Response.self, from: data)
  }

  @available(macOS 12.0, *)
  func loadRequestStream<T: GenerativeAIRequest>(request: T)
    -> AsyncThrowingStream<T.Response, Error> where T: Sendable {
    return AsyncThrowingStream { continuation in
      Task {
        let urlRequest: URLRequest
        let body: Data
        do {
          urlRequest = try self.urlRequest(request: request)
          body = try JSONEncoder().encode(request)
        } catch {
          continuation.finish(throwing: error)
          return
        }
        logger.didCreateRequest(urlRequest, body: body)

        let streamingResponse: StreamingResponse
        do {
          streamingResponse = try await loadStreamingRequest(urlRequest, body: body)
        } catch {
          continuation.finish(throwing: error)
          return
        }

        // Verify the status code is 200
        let response = streamingResponse.response
        let stream = streamingResponse.stream
        guard response.statusCode == 200 else {
          var responseBody = ""
          do {
            for try await line in stream.lines {
              responseBody += line + "\n"
            }
          } catch {
            continuation.finish(throwing: error)
            return
          }

          logger.didReceiveStreamResponseError(response, body: responseBody)
          continuation.finish(throwing: parseError(responseBody: responseBody))
          return
        }

        // Received lines that are not server-sent events (SSE); these are not prefixed with "data:"
        var extraLines = ""

        do {
          for try await line in stream.lines {
            logger.didReceiveStreamLine(line)

            if line.hasPrefix("data:") {
              // We can assume 5 characters since it's utf-8 encoded, removing `data:`.
              let jsonText = String(line.dropFirst(5))
              let data: Data
              do {
                data = try jsonData(jsonText: jsonText)
              } catch {
                continuation.finish(throwing: error)
                return
              }

              // Handle the content.
              do {
                let content = try parseResponse(T.Response.self, from: data)
                continuation.yield(content)
              } catch {
                continuation.finish(throwing: error)
                return
              }
            } else {
              extraLines += line
            }
          }
        } catch {
          continuation.finish(throwing: error)
          return
        }

        if extraLines.count > 0 {
          continuation.finish(throwing: parseError(responseBody: extraLines))
          return
        }

        continuation.finish(throwing: nil)
      }
    }
  }

  // MARK: - Private Helpers

  private func urlRequest<T: GenerativeAIRequest>(request: T) throws -> URLRequest {
    var urlRequest = try URLRequest(url: request.getURL())
    urlRequest.httpMethod = "POST"
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.timeoutInterval = request.options.timeout
    return urlRequest
  }

  private func loadUnaryRequest(_ request: URLRequest, body: Data?) async throws -> UnaryResponse {
    var next: @Sendable (URLRequest, Data?) async throws -> UnaryResponse = { request, body in
      var request = request
      request.httpBody = body
      let data: Data
      let rawResponse: URLResponse
      (data, rawResponse) = try await urlSession.data(for: request)
      return UnaryResponse(
        response: try httpResponse(urlResponse: rawResponse),
        body: data
      )
    }

    for middleware in unaryMiddlewares.reversed() {
      let downstream = next
      next = { request, body in
        return try await middleware.intercept(request, body: body, next: downstream)
      }
    }

    return try await next(request, body)
  }

  private func loadStreamingRequest(_ request: URLRequest, body: Data?) async throws
    -> StreamingResponse {
    var next: @Sendable (URLRequest, Data?) async throws -> StreamingResponse = { request, body in
      var request = request
      request.httpBody = body
      let stream: URLSession.AsyncBytes
      let rawResponse: URLResponse
      (stream, rawResponse) = try await urlSession.bytes(for: request)
      return StreamingResponse(
        response: try httpResponse(urlResponse: rawResponse),
        stream: stream
      )
    }

    for middleware in streamingMiddlewares.reversed() {
      let downstream = next
      next = { request, body in
        return try await middleware.intercept(request, body: body, next: downstream)
      }
    }

    return try await next(request, body)
  }

  private func httpResponse(urlResponse: URLResponse) throws -> HTTPURLResponse {
    // The following condition should always be true: "Whenever you make HTTP URL load requests, any
    // response objects you get back from the URLSession, NSURLConnection, or NSURLDownload class
    // are instances of the HTTPURLResponse class."
    guard let response = urlResponse as? HTTPURLResponse else {
      logger.didReceiveNonHTTPResponse(urlResponse)
      throw URLError(
        .badServerResponse,
        userInfo: [NSLocalizedDescriptionKey: "Response was not an HTTP response."]
      )
    }

    return response
  }

  private func jsonData(jsonText: String) throws -> Data {
    guard let data = jsonText.data(using: .utf8) else {
      throw DecodingError.dataCorrupted(DecodingError.Context(
        codingPath: [],
        debugDescription: "Could not parse response as UTF8."
      ))
    }
    return data
  }

  private func parseError(responseBody: String) -> Error {
    do {
      let data = try jsonData(jsonText: responseBody)
      return parseError(responseData: data)
    } catch {
      return error
    }
  }

  private func parseError(responseData: Data) -> Error {
    do {
      let rpcError = try JSONDecoder().decode(BackendError.self, from: responseData)
      logger.didDecodeBackendError(rpcError)
      return rpcError
    } catch {
      // TODO: Return an error about an unrecognized error payload with the response body
      return error
    }
  }

  private func parseResponse<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      logger.didFailToParseResponse(data: data, error: error)
      throw error
    }
  }
}
