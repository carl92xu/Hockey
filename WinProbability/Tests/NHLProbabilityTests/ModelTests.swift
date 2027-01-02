import Foundation
import XCTest

@testable import NHLProbability

final class ModelTests: XCTestCase {
  func testLines() throws {
    XCTAssertEqual(implied(-150), 0.6)
    XCTAssertEqual(implied(150), 0.4)
    XCTAssertNil(implied(0))
    let p = try XCTUnwrap(normalized(home: -150, away: 130))
    XCTAssertEqual(p.home + p.away, 1)
    XCTAssertEqual(p.home, 0.6 / (0.6 + 100.0 / 230), accuracy: 1e-12)
  }
  func testNoMarketKeepsModelIntercept() {
    for c in [Coefficients(), .refit2025] {
      var s = GameState(homeScore: 0, awayScore: 0, period: 1, secondsRemaining: 1200)
      let home = liveWinProbability(s, coefficients: c)
      XCTAssertEqual(home, sigmoid(c.home + c.time), accuracy: 1e-12)
      s.isHome = false
      XCTAssertEqual(liveWinProbability(s, coefficients: c), 1 - home, accuracy: 1e-12)
      s.anchor = 0.5
      XCTAssertEqual(liveWinProbability(s, coefficients: c), 0.5, accuracy: 1e-12)
    }
  }
  func testOpeningAndSymmetry() {
    var s = GameState(homeScore: 0, awayScore: 0, period: 1, secondsRemaining: 1200, anchor: 0.67)
    XCTAssertEqual(liveWinProbability(s), 0.67, accuracy: 1e-12)
    s.homeScore = 1
    s.manpower = 1
    s.xGFor = 2
    let p = liveWinProbability(s)
    s.isHome = false
    s.anchor = 0.33
    s.manpower = -1
    s.xGFor = 0
    s.xGAgainst = 2
    XCTAssertEqual(p + liveWinProbability(s), 1, accuracy: 1e-12)
  }
  func testTimeAndLead() {
    var s = GameState(homeScore: 1, awayScore: 0, period: 2, secondsRemaining: 600)
    let p = liveWinProbability(s)
    s.homeScore = 2
    XCTAssertGreaterThan(liveWinProbability(s), p)
    s.homeScore = 1
    s.period = 3
    s.secondsRemaining = 30
    XCTAssertGreaterThan(liveWinProbability(s), p)
    s.homeScore = 10
    XCTAssertEqual(liveWinProbability(s), 0.99)
  }
  func testExtraAndFinal() {
    var s = GameState(homeScore: 2, awayScore: 2, period: 4, secondsRemaining: 300, anchor: 0.6)
    let before = liveWinProbability(s)
    s.secondsRemaining = 10
    XCTAssertNotEqual(liveWinProbability(s), before)
    s.homeScore = 3
    XCTAssertEqual(liveWinProbability(s), 1)
    s.period = 5
    s.manpower = 1
    s.xGFor = 5
    let offset = log(1.5) - 0.016029 - 0.064732
    XCTAssertEqual(liveWinProbability(s), 1 / (1 + exp(-offset)), accuracy: 1e-12)
    s.playoffs = true
    XCTAssertEqual(liveWinProbability(s), 1)
    s.period = 3
    s.final = true
    XCTAssertEqual(liveWinProbability(s), 1)
    s.isHome = false
    XCTAssertEqual(liveWinProbability(s), 0)
  }
  func testFeed() throws {
    let json =
      #"{"gameType":2,"gameState":"LIVE","homeTeam":{"id":1,"score":1},"awayTeam":{"id":2,"score":2},"periodDescriptor":{"number":3},"clock":{"secondsRemaining":80},"plays":[{"periodDescriptor":{"number":3},"homeTeamDefendingSide":"left","situationCode":"1560","typeDescKey":"shot-on-goal","details":{"eventOwnerTeamId":1,"xCoord":83,"yCoord":0}}]}"#
    let s = try XCTUnwrap(
      JSONDecoder().decode(PlayFeed.self, from: Data(json.utf8)).state(homeAnchor: 0.55))
    XCTAssertEqual(s.xGFor, 0.25)
    XCTAssertEqual(s.manpower, 1)
    XCTAssertTrue(s.homePulled)
  }
  func testTrendReplaysGoalAndRejectsMissingScoringPlays() throws {
    let json = """
    {"gameType":2,"gameState":"LIVE","homeTeam":{"id":1,"score":0},
     "awayTeam":{"id":2,"score":1},"periodDescriptor":{"number":1},
     "clock":{"secondsRemaining":600},"plays":[
       {"typeDescKey":"goal","timeInPeriod":"05:00","periodDescriptor":{"number":1},
        "details":{"eventOwnerTeamId":2,"xCoord":80,"yCoord":0}}]}
    """
    let feed = try JSONDecoder().decode(PlayFeed.self, from: Data(json.utf8))
    let values = feed.awayHistory(homeAnchor: 0.55)
    XCTAssertEqual(values.count, 80)
    XCTAssertEqual(values.first, 45)
    if values.count == 80 { XCTAssertGreaterThan(values[40], values[39]) }
    let missing = json.replacingOccurrences(of: "goal", with: "missed-shot")
    let incomplete = try JSONDecoder().decode(PlayFeed.self, from: Data(missing.utf8))
    XCTAssertTrue(incomplete.awayHistory().isEmpty)
  }
}
