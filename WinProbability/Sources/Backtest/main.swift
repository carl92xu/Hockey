import Foundation
import NHLProbability

struct Metrics {
  var count = 0
  var loss = 0.0, brier = 0.0
  mutating func add(_ p: Double, _ y: Double) {
    count += 1
    loss -= log(y == 1 ? p : 1 - p)
    brier += (p - y) * (p - y)
  }
  func report(_ label: String) {
    print(label, "plays", count, "log loss", loss / Double(count), "Brier", brier / Double(count))
  }
}
struct Row: Decodable {
  let game_id: Int, period: Int, period_time: String, home_score: Int, away_score: Int
  let home_skaters, away_skaters, home_goalie_in, away_goalie_in: Int?
  let event_type, event_team_type: String?
  let x_fixed, y: Double?
  let home_won: Int, home_anchor: Double
  let event_idx: Int
}
enum InputError: Error {
  case invalidRow(Int)
  case empty
}
let coefficients: Coefficients = CommandLine.arguments.contains("--refit-2025") ? .refit2025 : .init()
var anchored = Metrics()
var raw = Metrics()
var games = [Int: (idx: Int, home: Double, away: Double, anchor: Double, winner: Int)]()
var lineNo = 0
let decoder = JSONDecoder()
while let line = readLine() {
  lineNo += 1
  let row = try decoder.decode(Row.self, from: Data(line.utf8))
  var g = games[row.game_id] ?? (-1, 0, 0, row.home_anchor, row.home_won)
  let playoff = (row.game_id / 10000) % 100 == 3
  let clock = row.period_time.split(separator: ":").compactMap { Int($0) }
  guard clock.count == 2, row.event_idx > g.idx, g.anchor == row.home_anchor,
    g.winner == row.home_won,
    (0...1).contains(g.winner), (0...1).contains(g.anchor)
  else { throw InputError.invalidRow(lineNo) }
  g.idx = row.event_idx
  let event = row.event_type?.uppercased().replacingOccurrences(of: "_", with: "-")
    .replacingOccurrences(of: " ", with: "-")
  if playoff || row.period < 5,
    ["GOAL", "SHOT", "SHOT-ON-GOAL", "MISS", "MISSED-SHOT"].contains(event),
    let x = row.x_fixed, let y = row.y
  {
    let home = row.event_team_type?.lowercased()
    let xg = shotXG(x: abs(x), y: y, attacksRight: true)
    if home == "home" { g.home += xg }
    if home == "away" { g.away += xg }
  }
  games[row.game_id] = g
  if row.period > 3 && (playoff || row.period == 4) && row.home_score != row.away_score { continue }
  if ["GAME-END", "GAME-OFFICIAL", "GAME-OVER"].contains(event) { continue }
  let duration = !playoff && row.period == 4 ? 300 : 1200
  var s = GameState(
    homeScore: row.home_score, awayScore: row.away_score, period: row.period,
    secondsRemaining: max(0, duration - clock[0] * 60 - clock[1]),
    manpower: (row.home_skaters ?? 5) - (row.away_skaters ?? 5),
    homePulled: row.home_goalie_in == 0, awayPulled: row.away_goalie_in == 0, xGFor: g.home,
    xGAgainst: g.away,
    anchor: g.anchor, playoffs: playoff)
  anchored.add(liveWinProbability(s, coefficients: coefficients), Double(g.winner))
  s.anchor = nil
  raw.add(liveWinProbability(s, coefficients: coefficients), Double(g.winner))
}
guard anchored.count > 0 else { throw InputError.empty }
anchored.report("anchored")
raw.report("unanchored")
