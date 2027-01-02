import Foundation
import XCTest

@testable import NHLProbability

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private final class Stub: URLProtocol {
  static let lock = NSLock()
  static var calls = 0
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    var body = "{}"
    if url.host == "api.the-odds-api.com" {
      Self.lock.lock()
      Self.calls += 1
      Self.lock.unlock()
      let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(600))
      body =
        #"[{"home_team":"Toronto Maple Leafs","away_team":"New York Rangers","commence_time":"\#(date)","bookmakers":[{"markets":[{"key":"h2h","outcomes":[{"name":"Toronto Maple Leafs","price":150},{"name":"New York Rangers","price":-150}]}]}]}]"#
    } else if url.path.hasSuffix("standings/now") {
      body =
        #"{"standings":[{"teamAbbrev":{"default":"TOR"},"pointPctg":0.6},{"teamAbbrev":{"default":"NYR"},"pointPctg":0.5}]}"#
    } else if url.path.hasSuffix("/US/now") {
      body =
        #"{"games":[{"gameId":-42,"homeTeam":{"odds":[{"description":"MONEY_LINE_2_WAY","value":-150}]},"awayTeam":{"odds":[{"description":"MONEY_LINE_2_WAY","value":150}]}}]}"#
    }
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

final class MarketTests: XCTestCase {
  func testSourcesAndGate() async throws {
    let settings = URLSessionConfiguration.ephemeral
    settings.protocolClasses = [Stub.self]
    let session = URLSession(configuration: settings)
    let flag = "NHLProbability.crossCheck.-42"
    UserDefaults.standard.removeObject(forKey: flag)
    defer { UserDefaults.standard.removeObject(forKey: flag) }
    let config = Configuration(apiKey: UUID().uuidString, crossCheck: true)
    let client = Pregame(config, session: session)
    let start = Date().addingTimeInterval(600)
    let mixed = await client.pregameWinProbability(
      gameId: -42, homeTeam: "Toronto Maple Leafs", awayTeam: "New York Rangers", startTime: start)
    XCTAssertEqual(mixed?.home, 0.5)
    let second = Pregame(config, session: session)
    _ = await second.pregameWinProbability(
      gameId: -42, homeTeam: "Toronto Maple Leafs", awayTeam: "New York Rangers", startTime: start)
    let missing = await client.pregameWinProbability(
      gameId: -43, homeTeam: "TOR", awayTeam: "NYR", startTime: Date.distantPast)
    XCTAssertNil(missing)
    let prior = await client.anchor(
      gameId: -43, homeTeam: "TOR", awayTeam: "NYR", startTime: Date.distantPast)
    XCTAssertNil(prior)
    XCTAssertEqual(Stub.calls, 1)
  }
}
