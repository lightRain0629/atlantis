import Foundation
import Network
import XCTest
@testable import AtlantisCaptureCore

/// Talks to a local listener that answers after `delay` (or never).
final class FailFastTransportTests: XCTestCase {
  final class Server {
    let listener: NWListener
    private var connections: [NWConnection] = []

    init(delay: TimeInterval?) throws {
      listener = try NWListener(using: .tcp, on: .any)
      listener.newConnectionHandler = { [unowned self] connection in
        connections.append(connection)
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
          guard let delay else { return }
          DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            let body = "{\"ok\":true}"
            let response = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
          }
        }
      }
    }

    func start() async throws -> URL {
      let ready = expectation(description: "listening")
      listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
      listener.start(queue: .global())
      await XCTWaiter().fulfillment(of: [ready], timeout: 5)
      return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/api")!
    }

    private func expectation(description: String) -> XCTestExpectation { XCTestExpectation(description: description) }

    deinit { listener.cancel() }
  }

  let session = URLSession(configuration: .ephemeral)

  func post(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Data("{}".utf8)
    request.timeoutInterval = 30
    return request
  }

  func testAnswerWithinBudget() async throws {
    let server = try Server(delay: 0.1)
    let url = try await server.start()
    let (data, response) = try await FailFastTransport.data(for: post(url), session: session, connectTimeout: 1, budget: 3)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"ok\":true}")
  }

  func testConnectedButSlowWaitsForTheBudgetNotTheConnectTimeout() async throws {
    let server = try Server(delay: 1.2)
    let url = try await server.start()
    let (_, response) = try await FailFastTransport.data(for: post(url), session: session, connectTimeout: 0.4, budget: 3)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
  }

  func testStopsAtTheBudget() async throws {
    let server = try Server(delay: nil)
    let url = try await server.start()
    let start = Date()
    do {
      _ = try await FailFastTransport.data(for: post(url), session: session, connectTimeout: 0.3, budget: 1)
      XCTFail("expected a timeout")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .timedOut)
    }
    XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.9)
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
  }

  func testGivesUpConnectingAfterTheConnectTimeout() async throws {
    // A non-routable address: connecting hangs (or fails at once on some networks).
    let start = Date()
    do {
      _ = try await FailFastTransport.data(
        for: post(URL(string: "http://10.255.255.1:81/api")!), session: session, connectTimeout: 0.5, budget: 10
      )
      XCTFail("expected a failure")
    } catch {}
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
  }
}
