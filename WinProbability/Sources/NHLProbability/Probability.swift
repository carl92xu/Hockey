import Foundation

public struct GameState: Sendable {
  public var homeScore, awayScore, period, secondsRemaining, manpower: Int
  public var homePulled, awayPulled, isHome, playoffs, final: Bool
  public var xGFor, xGAgainst: Double
  public var anchor: Double?
  public init(
    homeScore: Int, awayScore: Int, period: Int, secondsRemaining: Int, manpower: Int = 0,
    homePulled: Bool = false, awayPulled: Bool = false, xGFor: Double = 0, xGAgainst: Double = 0,
    isHome: Bool = true, anchor: Double? = nil, playoffs: Bool = false, final: Bool = false
  ) {
    self.homeScore = homeScore
    self.awayScore = awayScore
    self.period = period
    self.secondsRemaining = secondsRemaining
    self.manpower = manpower
    self.homePulled = homePulled
    self.awayPulled = awayPulled
    self.xGFor = xGFor
    self.xGAgainst = xGAgainst
    self.isHome = isHome
    self.anchor = anchor
    self.playoffs = playoffs
    self.final = final
  }
}

public struct Coefficients: Sendable {
  public var home = 0.016029, time = 0.064732, score = -0.038417, interaction = 0.717356
  public var floorSeconds = 120.0, strength = 0.063117, homePull = 0.033968, awayPull = -0.094155
  public var expectedGoals = 0.06
  public init() {}

  // Experimental play-weighted logistic fit. See README for holdout results.
  public static let refit2025: Self = {
    var c = Self()
    c.home = 0.11394629
    c.time = 0.12912850
    c.score = -0.27301517
    c.interaction = 0.81888670
    c.strength = 0.05854151
    c.homePull = 0.51580306
    c.awayPull = -0.14840295
    c.expectedGoals = 0.22760048
    return c
  }()
}

func sigmoid(_ z: Double) -> Double { 1 / (1 + exp(-z)) }
public func liveWinProbability(_ state: GameState, coefficients c: Coefficients = .init()) -> Double
{
  let s = state
  let diff = s.homeScore - s.awayScore
  let shootout = !s.playoffs && s.period >= 5
  let overtime = s.period > 3 && !shootout
  if s.final || (overtime && diff != 0) {
    if diff == 0 { return 0.5 }
    return (diff > 0) == s.isHome ? 1 : 0
  }
  let sign = s.isHome ? 1.0 : -1.0
  var offset = 0.0
  if let market = s.anchor {
    let homeMarket = min(1 - 1e-12, max(1e-12, s.isHome ? market : 1 - market))
    offset = log(homeMarket / (1 - homeMarket)) - (c.home + c.time)
  }
  var z = offset
  if !shootout {
    let seconds =
      overtime
      ? min(s.playoffs ? 1200 : 300, max(0, s.secondsRemaining))
      : min(3600, max(0, (3 - s.period) * 1200 + s.secondsRemaining))
    let t = Double(seconds) / 3600
    z += c.home + c.time * sqrt(t)
    z += Double(diff) * (c.score + c.interaction / sqrt(t + c.floorSeconds / 3600))
    z += sign * (c.strength * Double(s.manpower) + c.expectedGoals * (s.xGFor - s.xGAgainst))
    if !overtime && seconds <= 120 {
      if diff < 0 && s.homePulled { z += c.homePull }
      if diff > 0 && s.awayPulled { z += c.awayPull }
    }
  }
  let home = min(0.99, max(0.01, sigmoid(z)))
  return s.isHome ? home : 1 - home
}

public func shotXG(x: Double, y: Double, attacksRight: Bool) -> Double {
  let dx = 89 - (attacksRight ? x : -x)
  let distance = hypot(dx, y)
  let angle = atan2(abs(y), dx) * 180 / Double.pi
  let table = [
    [0.25, 0.15, 0.06], [0.14, 0.08, 0.03], [0.06, 0.035, 0.015], [0.02, 0.012, 0.005],
  ]
  let row = distance < 10 ? 0 : distance < 20 ? 1 : distance < 40 ? 2 : 3
  return table[row][angle <= 30 ? 0 : angle <= 60 ? 1 : 2]
}

public struct PlayFeed: Decodable {
  struct Side: Decodable {
    let id: Int
    let score: Int?
  }
  struct Period: Decodable {
    let number: Int
    let periodType: String?
  }
  struct Clock: Decodable {
    let secondsRemaining: Int
    let inIntermission: Bool?
  }
  struct Play: Decodable {
    struct Details: Decodable {
      let xCoord, yCoord: Double?
      let eventOwnerTeamId: Int?
    }
    let timeInPeriod: String?
    let typeDescKey: String
    let situationCode, homeTeamDefendingSide: String?
    let periodDescriptor: Period
    let details: Details?
  }
  struct Situation: Decodable {
    struct Team: Decodable {
      let strength: Int?
      let goaliePulled: Bool?
    }
    let homeTeam, awayTeam: Team?
  }
  let homeTeam, awayTeam: Side
  let gameState: String
  let periodDescriptor: Period?
  let gameType: Int
  let clock: Clock?
  let plays: [Play]
  let situation: Situation?

  private func signedShot(_ play: Play) -> Double {
    guard play.periodDescriptor.periodType != "SO",
          ["goal", "shot-on-goal", "missed-shot"].contains(play.typeDescKey),
          let d = play.details, let x = d.xCoord, let y = d.yCoord,
          let id = d.eventOwnerTeamId, id == homeTeam.id || id == awayTeam.id
    else { return 0 }
    let home = id == homeTeam.id
    let right = play.homeTeamDefendingSide.map { ($0 == "left") == home } ?? (x >= 0)
    return (home ? 1 : -1) * shotXG(x: x, y: y, attacksRight: right)
  }

  // Equally spaced game-clock samples. The caller supplies the live endpoint.
  public func awayHistory(homeAnchor: Double? = nil) -> [UInt8] {
    guard let current = state(homeAnchor: homeAnchor), !current.final else { return [] }
    let playoffs = gameType == 3
    func duration(_ period: Int) -> Int {
      playoffs || period <= 3 ? 1200 : (period == 4 ? 300 : 0)
    }
    func start(_ period: Int) -> Int {
      playoffs ? (period - 1) * 1200 : min(3900, (period - 1) * 1200)
    }
    let elapsed = start(current.period) + max(0, duration(current.period) - current.secondsRemaining)
    guard elapsed > 0 else { return [] }
    var s = GameState(homeScore: 0, awayScore: 0, period: 1, secondsRemaining: 1200,
                      anchor: homeAnchor, playoffs: playoffs)
    var result = [UInt8]()
    var index = 0
    let count = min(80, elapsed)
    for n in 0...count {
      let time = n * elapsed / count
      let period = playoffs ? time / 1200 + 1 : min(4, time / 1200 + 1)
      s.period = period
      s.secondsRemaining = duration(period) - (time - start(period))
      while index < plays.count {
        let play = plays[index]
        let p = play.periodDescriptor.number
        guard let parts = play.timeInPeriod?.split(separator: ":"), parts.count == 2,
              let minutes = Int(parts[0]), let seconds = Int(parts[1]) else { return [] }
        if start(p) + minutes * 60 + seconds > time { break }
        index += 1
        if play.periodDescriptor.periodType == "SO" { continue }
        if play.typeDescKey == "goal" {
          if play.details?.eventOwnerTeamId == homeTeam.id { s.homeScore += 1 }
          else if play.details?.eventOwnerTeamId == awayTeam.id { s.awayScore += 1 }
        }
        let shot = signedShot(play)
        s.xGFor += max(0, shot)
        s.xGAgainst += max(0, -shot)
        if let ice = play.situationCode?.compactMap({ $0.wholeNumberValue }), ice.count == 4 {
          s.manpower = ice[2] - ice[1]
          s.homePulled = ice[3] == 0
          s.awayPulled = ice[0] == 0
        }
      }
      if n < count { result.append(UInt8(100 - Int((100 * liveWinProbability(s)).rounded()))) }
    }
    guard index > 0, s.homeScore == current.homeScore, s.awayScore == current.awayScore else { return [] }
    return result
  }

  public func state(homeAnchor: Double? = nil) -> GameState? {
    guard let period = periodDescriptor, let h = homeTeam.score, let a = awayTeam.score else {
      return nil
    }
    let final = ["OFF", "FINAL", "OVER"].contains(gameState)
    guard final || clock != nil else { return nil }
    var home = 0.0
    var away = 0.0
    for play in plays {
      let value = signedShot(play)
      home += max(0, value)
      away += max(0, -value)
    }
    let code =
      plays.last(where: {
        $0.periodDescriptor.number == period.number && $0.situationCode?.count == 4
      })?.situationCode ?? "1551"
    let digits = code.compactMap { $0.wholeNumberValue }
    let ice = digits.count == 4 ? digits : [1, 5, 5, 1]
    let hs = situation?.homeTeam?.strength ?? ice[2]
    let asCount = situation?.awayTeam?.strength ?? ice[1]
    return GameState(
      homeScore: h, awayScore: a, period: period.number,
      secondsRemaining: clock?.inIntermission == true ? 0 : clock?.secondsRemaining ?? 0,
      manpower: hs - asCount, homePulled: situation?.homeTeam?.goaliePulled ?? (ice[3] == 0),
      awayPulled: situation?.awayTeam?.goaliePulled ?? (ice[0] == 0), xGFor: home, xGAgainst: away,
      anchor: homeAnchor, playoffs: gameType == 3, final: final)
  }
}
