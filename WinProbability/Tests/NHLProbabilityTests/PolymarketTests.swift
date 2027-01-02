import Foundation
import XCTest
@testable import NHLProbability

final class PolymarketTests: XCTestCase {
  func testAwayToken() {
    let slug = "nhl-nyr-tor-2026-10-22"
    func token(_ type: String = "moneyline", closed: Bool = false, home: String = "Maple Leafs") -> String? {
      Polymarket.Market(slug: slug, sportsMarketType: type, outcomes: #"["Maple Leafs","Rangers"]"#,
                        clobTokenIds: #"["12","34"]"#, active: true, closed: closed, acceptingOrders: true)
        .token(slug: slug, away: "Rangers", home: home)
    }
    XCTAssertEqual(token(), "34")
    XCTAssertNil(token("totals"))
    XCTAssertNil(token(closed: true))
    XCTAssertNil(token(home: "Bruins"))
  }

  func testQuote() {
    func quote(_ asks: [String], now: Double = 1000, token: String = "34") -> Int? {
      Polymarket.Book(timestamp: "1000000", asset_id: "34", bids: [.init(price: "0.60")],
                      asks: asks.map { .init(price: $0) })
        .percent(token: token, now: Date(timeIntervalSince1970: now))
    }
    XCTAssertEqual(quote(["0.90","0.64"]), 62)
    XCTAssertNil(quote(["0.64"], now: 1091))
    XCTAssertNil(quote(["0.64"], token: "12"))
    XCTAssertNil(quote([]))
    XCTAssertNil(quote(["0.73"]))
    XCTAssertNil(quote(["0.57"]))
  }
}
