import Foundation
import XCTest
@testable import AtlantisCaptureCore

final class LadderTests: XCTestCase {
  let sure = DeviceParseResult(
    parser: "device:rules", confidence: 0.9,
    operations: [DeviceOperation(kind: "expense", amount: "25", currency: "TMT", accountID: "a", date: "2026-12-11", confidence: 0.9)]
  )
  let unsure = DeviceParseResult(
    parser: "device:rules", confidence: 0.8,
    operations: [DeviceOperation(kind: "expense", amount: "25", currency: "TMT", accountID: "a", date: "2026-12-11", confidence: 0.8)]
  )

  func testRoutes() {
    XCTAssertEqual(CaptureLadder.route(device: sure, reachable: true), .device(sure))
    XCTAssertEqual(CaptureLadder.route(device: unsure, reachable: true), .server(fallback: unsure))
    XCTAssertEqual(CaptureLadder.route(device: nil, reachable: true), .server(fallback: nil))
    XCTAssertEqual(CaptureLadder.route(device: sure, reachable: false), .queue(sure))
    XCTAssertEqual(CaptureLadder.route(device: unsure, reachable: false), .queue(nil))
    XCTAssertEqual(CaptureLadder.route(device: nil, reachable: false), .queue(nil))
  }

  struct FixedTier: CaptureDeviceTier {
    let parser: String
    let result: DeviceParseResult?
    var asked: Counter? = nil
    func parse(_ text: String, context: CaptureContext, today: String) async -> DeviceParseResult? {
      asked?.count += 1
      return result
    }
  }

  final class Counter: @unchecked Sendable {
    var count = 0
  }

  func model(_ confidence: Double) -> DeviceParseResult {
    DeviceParseResult(parser: "device:apple_fm", confidence: confidence, operations: sure.operations)
  }

  func testTiersAreAskedInOrderAndNeedTheThreshold() async {
    let model = model(0.88)
    let ladder = CaptureLadder(tiers: [FixedTier(parser: "device:rules", result: unsure), FixedTier(parser: "device:apple_fm", result: model)])
    let result = await ladder.deviceResult(for: "x", context: CaptureContext(), today: "2026-12-11")
    XCTAssertEqual(result, model)

    let none = await CaptureLadder().deviceResult(for: "coffee 25 tmt", context: nil, today: "2026-12-11")
    XCTAssertNil(none)
  }

  func testTierZeroSureSkipsTierOne() async {
    let asked = Counter()
    let ladder = CaptureLadder(tiers: [
      FixedTier(parser: "device:rules", result: sure),
      FixedTier(parser: "device:apple_fm", result: model(0.9), asked: asked),
    ])
    let outcome = await ladder.run(for: "coffee 25 tmt", context: CaptureContext(), today: "2026-12-11")
    XCTAssertEqual(outcome.usable, sure)
    XCTAssertEqual(asked.count, 0)
    XCTAssertEqual(outcome.trail.count, 1)
  }

  func testBelowThresholdKeepsTheBestAsFallback() async {
    let debt = model(0.8)
    let uncategorized = DeviceParseResult(parser: "device:rules", confidence: 0.7, operations: sure.operations)
    let ladder = CaptureLadder(tiers: [
      FixedTier(parser: "device:rules", result: uncategorized),
      FixedTier(parser: "device:apple_fm", result: debt),
    ])
    let outcome = await ladder.run(for: "lent 300 manat to Merdan", context: CaptureContext(), today: "2026-12-11")
    XCTAssertNil(outcome.usable)
    XCTAssertEqual(outcome.fallback, debt)
    XCTAssertTrue(outcome.trail[1].hasPrefix("device:apple_fm 0.80 "), outcome.trail[1])

    // Online: the server parses, with the phone's result kept for later.
    XCTAssertEqual(CaptureLadder.route(outcome, reachable: true), .server(fallback: debt))
    // Offline: only a sure result goes into the outbox with the text.
    XCTAssertEqual(CaptureLadder.route(outcome, reachable: false), .queue(nil))

    let empty = DeviceParseResult(parser: "device:apple_fm", confidence: 0.95, operations: [])
    let none = await CaptureLadder(tiers: [FixedTier(parser: "device:apple_fm", result: empty)])
      .run(for: "x", context: CaptureContext(), today: "2026-12-11")
    XCTAssertEqual(none, LadderResult(usable: nil, fallback: nil, trail: none.trail))
  }

  func testServerReplyCheckKeepsTheServerUnlessItCouldNotParse() {
    let debt = model(0.8)
    XCTAssertEqual(ServerReplyCheck.action(status: "draft", operationCount: 1, fallback: debt), .keep)
    XCTAssertEqual(ServerReplyCheck.action(status: "needs_input", operationCount: 0, fallback: debt), .keep)
    XCTAssertEqual(ServerReplyCheck.action(status: "auto_saved", operationCount: 1, fallback: debt), .keep)
    XCTAssertEqual(ServerReplyCheck.action(status: "failed", operationCount: 0, fallback: debt), .resendWithDevice(debt))
    XCTAssertEqual(ServerReplyCheck.action(status: "draft", operationCount: 0, fallback: debt), .patchWithDevice(debt))
    XCTAssertEqual(ServerReplyCheck.action(status: "failed", operationCount: 0, fallback: nil), .keep)
  }

  func testCaptureDay() {
    let date = Date(timeIntervalSince1970: 1_796_947_200) // 2026-12-11T00:00:00Z
    XCTAssertEqual(captureDay(date, timeZone: TimeZone(identifier: "UTC")!), "2026-12-11")
    XCTAssertEqual(captureDay(date, timeZone: TimeZone(identifier: "America/New_York")!), "2026-12-10")
  }
}

final class CircuitBreakerTests: XCTestCase {
  func testOpensAfterTwoFailuresAndBacksOff() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var breaker = CircuitBreaker()
    breaker.recordFailure(now: start)
    XCTAssertFalse(breaker.isOpen(now: start))

    breaker.recordFailure(now: start)
    XCTAssertTrue(breaker.isOpen(now: start.addingTimeInterval(59)))
    XCTAssertFalse(breaker.isOpen(now: start.addingTimeInterval(60)))

    // The trial request fails: open again for twice as long.
    let retry = start.addingTimeInterval(61)
    breaker.recordFailure(now: retry)
    XCTAssertTrue(breaker.isOpen(now: retry.addingTimeInterval(119)))
    XCTAssertFalse(breaker.isOpen(now: retry.addingTimeInterval(120)))

    var now = retry
    for _ in 0..<10 {
      now = now.addingTimeInterval(700)
      breaker.recordFailure(now: now)
    }
    XCTAssertEqual(breaker.openUntil, now.addingTimeInterval(600), "capped at 10 minutes")

    breaker.recordSuccess()
    XCTAssertEqual(breaker, CircuitBreaker())
    breaker.recordFailure(now: now)
    XCTAssertFalse(breaker.isOpen(now: now))
  }
}

final class CaptureStoreTests: XCTestCase {
  var directory: URL!

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: directory)
  }

  func testOutboxKeepsOrderAndReplacesByClientRef() {
    let store = CaptureStore(directory: directory)
    XCTAssertEqual(store.outbox(), [])
    let first = OutboxItem(clientRef: "a", text: "coffee 25", source: "siri", createdAt: Date(timeIntervalSince1970: 1))
    let second = OutboxItem(clientRef: "b", text: "taxi 15", source: "siri", createdAt: Date(timeIntervalSince1970: 2))
    store.enqueue(first)
    store.enqueue(second)
    var retried = first
    retried.attempts = 1
    store.enqueue(retried)

    let reopened = CaptureStore(directory: directory)
    XCTAssertEqual(reopened.outbox().map(\.clientRef), ["a", "b"])
    XCTAssertEqual(reopened.outbox().first?.attempts, 1)

    reopened.removeFromOutbox(clientRef: "a")
    XCTAssertEqual(store.outbox().map(\.clientRef), ["b"])
  }

  func testContextAndBreakerPersist() {
    let store = CaptureStore(directory: directory)
    XCTAssertNil(store.cachedContext())
    let context = CaptureContext(version: "v1", familyCurrency: "TMT", accounts: [.init(id: "a", name: "Cash", currency: "TMT", everyday: true)])
    store.saveContext(CachedCaptureContext(etag: "W/\"v1\"", fetchedAt: Date(timeIntervalSince1970: 5), context: context))
    store.updateBreaker { $0.recordFailure(now: Date(timeIntervalSince1970: 10)) }
    store.updateBreaker { $0.recordFailure(now: Date(timeIntervalSince1970: 10)) }

    let reopened = CaptureStore(directory: directory)
    XCTAssertEqual(reopened.cachedContext()?.context, context)
    XCTAssertEqual(reopened.cachedContext()?.etag, "W/\"v1\"")
    XCTAssertTrue(reopened.breaker().isOpen(now: Date(timeIntervalSince1970: 20)))

    reopened.clear()
    XCTAssertNil(store.cachedContext())
    XCTAssertEqual(store.breaker(), CircuitBreaker())
  }

  func testRequestBody() throws {
    let device = DeviceParseResult(
      parser: "device:rules", confidence: 0.9,
      operations: [DeviceOperation(kind: "expense", amount: "25", currency: "TMT", accountID: "a", categoryID: "c", date: "2026-12-11", confidence: 0.9)]
    )
    let item = OutboxItem(clientRef: "r", text: "coffee 25 tmt", source: "siri", locale: "en", device: device)
    let body = item.requestBody
    XCTAssertEqual(body["client_ref"] as? String, "r")
    XCTAssertEqual(body["parser"] as? String, "device:rules")
    let operations = try XCTUnwrap(body["operations"] as? [[String: Any]])
    XCTAssertEqual(operations.first?["category_id"] as? String, "c")
    XCTAssertNil(operations.first?["to_account_id"])

    let textOnly = OutboxItem(clientRef: "r", text: "borrowed 5", source: "siri").requestBody
    XCTAssertNil(textOnly["operations"])
    XCTAssertNil(textOnly["parser"])
  }

  func testContextDecodesLeniently() throws {
    let json = """
    {"version":"v","family_currency":"TMT","accounts":[{"id":"a","name":"Cash","currency":"TMT","everyday":true},{"name":"no id"}],
     "categories":"oops","history":[{"name":"Coffee","category_id":null,"account_id":"a","count":3}],"extra":1}
    """
    let context = try JSONDecoder().decode(CaptureContext.self, from: Data(json.utf8))
    XCTAssertEqual(context.accounts.map(\.id), ["a"])
    XCTAssertEqual(context.categories, [])
    XCTAssertEqual(context.history.first?.categoryID, nil)
    XCTAssertEqual(context.history.first?.count, 3)
  }
}

final class OutboxPolicyTests: XCTestCase {
  let device = DeviceParseResult(
    parser: "device:rules", confidence: 0.9,
    operations: [DeviceOperation(kind: "expense", amount: "25", currency: "TMT", accountID: "a", date: "2026-12-11", confidence: 0.9)]
  )

  func testSteps() {
    let item = OutboxItem(clientRef: "r", text: "coffee 25 tmt", source: "siri", device: device)
    XCTAssertEqual(OutboxPolicy.step(after: .delivered, item: item), .remove)

    guard case .stop(let kept) = OutboxPolicy.step(after: .unreachable, item: item, error: "offline") else { return XCTFail() }
    XCTAssertEqual(kept.attempts, 1)
    XCTAssertEqual(kept.lastError, "offline")
    XCTAssertEqual(kept.operations, device.operations)

    guard case .stop = OutboxPolicy.step(after: .busy, item: item) else { return XCTFail() }
    guard case .stop = OutboxPolicy.step(after: .unauthorized, item: item) else { return XCTFail() }

    guard case .keep(let textOnly) = OutboxPolicy.step(after: .rejected, item: item) else { return XCTFail() }
    XCTAssertNil(textOnly.operations)
    XCTAssertNil(textOnly.parser)
    XCTAssertEqual(OutboxPolicy.step(after: .rejected, item: textOnly), .remove)
  }
}
