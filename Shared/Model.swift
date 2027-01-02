import ActivityKit
import Security
import SwiftUI
import WidgetKit

enum WinSource: String {
  case polymarket, local
  static let key = "liveWinSource"
  static var current: Self { Self(rawValue: prefs.string(forKey: key) ?? "") ?? .polymarket }
}

enum OddsKey {
  private static var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "NYLeafs.Odds",
     kSecAttrAccount as String: "pregame"]
  }
  static func read() -> String? {
    var q = query
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
          let data = value as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }
  static func save(_ key: String) -> Bool {
    if key.isEmpty {
      let status = SecItemDelete(query as CFDictionary)
      return status == errSecSuccess || status == errSecItemNotFound
    }
    let fields: [String: Any] = [kSecValueData as String: Data(key.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
    if status == errSecItemNotFound {
      return SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
    return status == errSecSuccess
  }
}

let group = Bundle.main.object(forInfoDictionaryKey: "GroupID") as! String
let prefs = UserDefaults(suiteName: group)!
var picks: [String] {
  guard let codes = prefs.stringArray(forKey: "teams"), codes.count == 2,
    Set(codes).count == 2, codes.allSatisfy({ colors[$0] != nil }) else { return ["NYR", "TOR"] }
  return codes
}
let file =
  (FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
  ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0])
  .appendingPathComponent("scores.json")
func ink(_ hex: String) -> Color {
  let n = Int(hex, radix: 16) ?? 0
  return Color(
    red: Double(n >> 16) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
}
func red(_ dark: Bool) -> Color { ink(dark ? "ff453a" : "d70015") }
func resultColor(_ s: String, _ dark: Bool) -> Color {
  if s == "OTW" { return ink(dark ? "42DFDE" : "007577") }
  if s == "W" { return dark ? ink("3ecf8e") : .green }
  return ink(s == "L" ? (dark ? "f0567a" : "d70015") : "f59e0b")
}
struct Logo: View {
  let code: String
  let size: CGFloat
  var standard = false
  @Environment(\.colorScheme) var scheme
  var body: some View {
    Image(
      code + (scheme == .dark && !standard && ["TOR", "TBL"].contains(code) ? "_dark" : "_light")
    ).resizable().scaledToFit().frame(width: size, height: size).accessibilityLabel(code)
  }
}
var east: Calendar {
  var c = Calendar(identifier: .gregorian)
  c.timeZone = TimeZone(identifier: "America/New_York")!
  return c
}
func fmt(_ d: Date, _ pattern: String) -> String {
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_US_POSIX")
  f.timeZone = east.timeZone
  f.dateFormat = pattern
  return f.string(from: d)
}
func ord(_ n: Int) -> String { String(n) + ([1: "st", 2: "nd", 3: "rd"][n] ?? "th") }
typealias Local = [String: String]
struct Team: Codable, Identifiable {
  var teamAbbrev, placeName, teamCommonName: Local
  var divisionName, conferenceName: String
  var gamesPlayed, wins, losses, otLosses, points, divisionSequence, leagueSequence: Int
  var streakCode: String?
  var streakCount, wildcardSequence, l10Wins, l10Losses, l10OtLosses: Int?
  var id: String { teamAbbrev["default"] ?? "" }
  var place: String {
    if id == "NYR" || id == "NYI" { return "New York" }
    return placeName["default"] ?? ""
  }
  var common: String { teamCommonName["default"] ?? id }
  var name: String { place + " " + common }
  var record: String { "\(wins)-\(losses)-\(otLosses)" }
  var streak: String { (streakCode ?? "") + String(streakCount ?? 0) }
  var ten: String { "\(l10Wins ?? 0)-\(l10Losses ?? 0)-\(l10OtLosses ?? 0)" }
  func color(_ dark: Bool) -> Color {
    let adjusted = [
      "CBJ": "5489CC", "FLA": "587ECC", "WPG": "517DB9", "EDM": "557ECB", "TBL": "508AFF",
      "VAN": "4884E2", "BUF": "498DFF", "NYI": "489EEF", "MIN": "48A881",
    ]
    return ink((dark ? adjusted[id] : nil) ?? colors[id] ?? "888888")
  }
}
struct Side: Codable, Hashable {
  var abbrev: String
  var score, sog: Int?
}
struct Period: Codable, Hashable {
  var number: Int?
  var periodType: String?
}
struct Outcome: Codable, Hashable { var lastPeriodType: String? }
struct Clock: Codable, Hashable {
  var timeRemaining: String?
  var inIntermission: Bool?
}
struct Station: Codable, Hashable { var network: String? }
struct IceSituation: Codable, Hashable {
  struct Club: Codable, Hashable {
    var situationDescriptions: [String]?
  }
  var awayTeam, homeTeam: Club?

  func indicators(away: Bool) -> [String] {
    let tags = (away ? awayTeam : homeTeam)?.situationDescriptions ?? []
    return ["PP", "EN"].filter { tags.contains($0) }
  }
}

struct GameStats: Codable, Hashable {
  var hits, blocks, faceoffs: Int?
}

private struct GameRail: Decodable {
  struct Stat: Decodable {
    let category: String
    let awayValue, homeValue: Double?
    enum CodingKeys: CodingKey { case category, awayValue, homeValue }
    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      category = try values.decode(String.self, forKey: .category)
      // Some unrelated categories contain fractions encoded as strings.
      awayValue = try? values.decode(Double.self, forKey: .awayValue)
      homeValue = try? values.decode(Double.self, forKey: .homeValue)
    }
  }
  let teamGameStats: [Stat]
  func stats(away: Bool) -> GameStats {
    func value(_ category: String, scale: Double = 1) -> Int? {
      guard let row = teamGameStats.first(where: { $0.category == category }),
            let number = away ? row.awayValue : row.homeValue else { return nil }
      return Int(exactly: (number * scale).rounded())
    }
    return GameStats(hits: value("hits"), blocks: value("blockedShots"),
                     faceoffs: value("faceoffWinningPctg", scale: 100))
  }
}

struct Game: Codable, Identifiable, Hashable {
  var id: Int
  var startTimeUTC: Date
  var homeTeam, awayTeam: Side
  var gameState: String
  var gameScheduleState: String?
  var periodDescriptor: Period?
  var gameOutcome: Outcome?
  var clock: Clock?
  var situation: IceSituation?
  var tvBroadcasts: [Station]?
  var fetched: Date?
  var awayStats, homeStats: GameStats?
  var marketHomeAnchor: Double?
  var localAwayPercent: Int?
  var polymarketAwayPercent: Int?
  var awayTrend: [UInt8]?
  var gameType: Int?

  // Also covers demo games and a temporarily unavailable play feed.
  func awayPercent(feed: PlayFeed? = nil) -> Int? {
    guard live, let h = homeTeam.score, let a = awayTeam.score,
          let period = periodDescriptor?.number else { return nil }
    let anchor = marketHomeAnchor
    var state: GameState
    if let current = feed?.state(homeAnchor: anchor), current.homeScore == h,
       current.awayScore == a, current.period == period {
      state = current
    } else {
      let parts = clock?.timeRemaining?.split(separator: ":").compactMap { Int($0) } ?? []
      let paused = clock?.inIntermission == true
      guard paused || parts.count == 2 || periodDescriptor?.periodType == "SO" else { return nil }
      let seconds = paused || parts.count != 2 ? 0 : parts[0] * 60 + parts[1]
      let home = situation?.indicators(away: false) ?? []
      let away = situation?.indicators(away: true) ?? []
      state = GameState(homeScore: h, awayScore: a, period: period, secondsRemaining: seconds,
                        manpower: (home.contains("PP") ? 1 : 0) - (away.contains("PP") ? 1 : 0),
                        homePulled: home.contains("EN"), awayPulled: away.contains("EN"),
                        anchor: anchor, playoffs: gameType == 3 || (period >= 5 && self.period == "OT"))
    }
    return 100 - Int((liveWinProbability(state) * 100).rounded())
  }
  var url: URL { URL(string: "https://www.nhl.com/gamecenter/\(id)")! }
  var live: Bool { ["LIVE", "CRIT"].contains(gameState) }
  var done: Bool { ["OFF", "FINAL", "OVER"].contains(gameState) }
  var tv: String { (tvBroadcasts ?? []).compactMap(\.network).joined(separator: ", ") }
  var period: String {
    let p = periodDescriptor
    return p?.periodType == "SO" ? "SO" : p?.periodType == "OT" ? "OT" : ord(p?.number ?? 1)
  }
  func side(_ c: String) -> Side { homeTeam.abbrev == c ? homeTeam : awayTeam }
  func other(_ c: String) -> Side { homeTeam.abbrev == c ? awayTeam : homeTeam }
  func result(_ c: String) -> String {
    let p = gameOutcome?.lastPeriodType ?? periodDescriptor?.periodType ?? ""
    return (["OT", "SO"].contains(p) ? p : "")
      + ((side(c).score ?? 0) > (other(c).score ?? 0) ? "W" : "L")
  }
  func day(_ now: Date, _ small: Bool = false) -> String {
    let n =
      east.dateComponents(
        [.day], from: east.startOfDay(for: now), to: east.startOfDay(for: startTimeUTC)
      ).day ?? 0
    if !done || small {
      if n == 0 { return "TODAY" }
      if n == 1 { return small ? "TMR" : "Tomorrow" }
    }
    return fmt(startTimeUTC, small ? "EEE" : n < -7 ? "MMM d" : "EEE, MMM d")
  }
}
struct Match: ActivityAttributes {
  static let demoID = -1
  var id: Int
  struct ContentState: Codable, Hashable {
    var game: Game
    var code: String
    var primary: Bool
  }
}
struct Table: Codable { var standings: [Team] }
struct Season: Codable { var games: [Game] }
struct Snapshot: Codable {
  var teams: [Team] = []
  var schedules: [String: [Int]] = [:]
  var games: [Int: Game] = [:]
  var updated: Date?
  func team(_ c: String) -> Team? { teams.first { $0.id == c } }
  func list(_ c: String, _ done: Bool = false) -> [Game] {
    (schedules[c] ?? []).compactMap { games[$0] }.filter {
      $0.done == done && !["PPD", "CNCL"].contains($0.gameScheduleState ?? "")
    }.sorted {
      if $0.live != $1.live { return $0.live }
      return done ? $0.startTimeUTC > $1.startTimeUTC : $0.startTimeUTC < $1.startTimeUTC
    }
  }
  func activityPlan(_ clubs: [String], now: Date) -> [Int: String] {
    var plan = [Int: String]()
    for code in clubs.reversed() {
      let games = list(code)
      for game in games where game.live ||
        (game.startTimeUTC <= now && game.startTimeUTC > now.addingTimeInterval(-4 * 3600)) {
        plan[game.id] = code
      }
      if let next = games.first(where: { !$0.live && $0.startTimeUTC > now }) {
        plan[next.id] = code
      }
    }
    return plan
  }
  func due(_ c: String) -> Bool {
    schedules[c] == nil
      || list(c).contains {
        $0.live
          ? Date().timeIntervalSince($0.fetched ?? .distantPast) >= 60 : $0.startTimeUTC <= Date()
      }
  }
  static func read() -> Self {
    if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Self.self, from: d) {
      return s
    }
    var s = Self()
    if let u = Bundle.main.url(forResource: "seed", withExtension: "json"),
      let t = try? JSONDecoder().decode(Table.self, from: Data(contentsOf: u))
    {
      s.teams = t.standings
    }
    return s
  }
}
func get<T: Decodable>(_ path: String) async -> T? {
  do {
    let url = URL(string: "https://api-web.nhle.com/v1/" + path)!
    let (data, response) = try await URLSession.shared.data(
      for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Bundle.main.bundleURL.pathExtension == "appex" ? 3 : 12))
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: data)
  } catch { return nil }
}
private let archivedShots: [String: [Int]] = {
  guard let u = Bundle.main.url(forResource: "Shots", withExtension: "json"),
    let data = try? Data(contentsOf: u)
  else { return [:] }
  return (try? JSONDecoder().decode([String: [Int]].self, from: data)) ?? [:]
}()
actor Feed {
  static let shared = Feed()
  var pending: [Int: Task<Game?, Never>] = [:]
  private var markets = Pregame()
  private var configuredKey: String?

  func detail(_ id: Int, snapshot: Snapshot) async -> Game? {
    if let task = pending[id] { return await task.value }
    let task = Task<Game?, Never> {
      async let rail: GameRail? = get("gamecenter/\(id)/right-rail")
      guard var game: Game = await get("gamecenter/\(id)/landing") else { return nil }
      if game.live {
        game.marketHomeAnchor = snapshot.games[id]?.marketHomeAnchor
        async let plays: PlayFeed? = get("gamecenter/\(id)/play-by-play")
        let away = game.awayTeam.abbrev
        let home = game.homeTeam.abbrev
        if WinSource.current == .polymarket, let a = snapshot.team(away), let h = snapshot.team(home) {
          let slug = "nhl-\(away.lowercased())-\(home.lowercased())-" + fmt(game.startTimeUTC, "yyyy-MM-dd")
          if let quote = await Polymarket.shared.live(slug: slug, away: a.common, home: h.common,
                                                     start: game.startTimeUTC),
             WinSource.current == .polymarket {
            game.polymarketAwayPercent = quote.percent
            game.awayTrend = quote.trend
          }
        }
        let feed = await plays
        game.localAwayPercent = game.awayPercent(feed: feed)
        if game.polymarketAwayPercent == nil, let feed, let state = feed.state(), state.homeScore == game.homeTeam.score,
           state.awayScore == game.awayTeam.score, state.period == game.periodDescriptor?.number {
          game.awayTrend = feed.awayHistory(homeAnchor: game.marketHomeAnchor)
        }
      }
      if let stats = await rail {
        game.awayStats = stats.stats(away: true)
        game.homeStats = stats.stats(away: false)
      }
      return game
    }
    pending[id] = task
    var g = await task.value
    pending[id] = nil
    g?.fetched = Date()
    return g
  }
  func refresh(_ clubs: [String], table: Bool = false, poll: [Int] = []) async -> Snapshot {
    let old = Snapshot.read()
    async let standings: Table? = table ? get("standings/now") : nil
    var batches = [String: [Game]]()
    await withTaskGroup(of: (String, Season?).self) { group in
      for c in Set(clubs) { group.addTask { (c, await get("club-schedule-season/\(c)/now")) } }
      for await (c, s) in group { if let games = s?.games, !games.isEmpty { batches[c] = games } }
    }
    var ids = Set(poll)
    // The season feed can lag the game center around puck drop.
    let now = Date()
    for club in clubs {
      for game in old.list(club) where game.live ||
        (0..<14400).contains(now.timeIntervalSince(game.startTimeUTC)) {
        ids.insert(game.id)
      }
    }
    for games in batches.values {
      for g in games where g.live || (g.done && old.games[g.id]?.done == false) { ids.insert(g.id) }
    }
    var details = [Game]()
    await withTaskGroup(of: Game?.self) { group in
      for id in ids { group.addTask { await self.detail(id, snapshot: old) } }
      for await g in group { if let g, g.live || g.done { details.append(g) } }
    }
    // Some landing responses omit the situation. Only merge a matching live snapshot.
    if details.contains(where: { $0.live && $0.situation == nil && $0.clock?.inIntermission != true }),
       let scores: Season = await get("score/now") {
      for i in details.indices where details[i].live && details[i].situation == nil {
        let game = details[i]
        if let current = scores.games.first(where: { $0.id == game.id && $0.live }),
           current.periodDescriptor?.number == game.periodDescriptor?.number,
           current.clock?.timeRemaining == game.clock?.timeRemaining {
          details[i].situation = current.situation
        }
      }
    }
    let host = Bundle.main.bundleURL.pathExtension != "appex"
    let key = host ? OddsKey.read() : nil
    if configuredKey != key {
      configuredKey = key
      markets = Pregame(Configuration(apiKey: key, crossCheck: key != nil))
    }
    var marketsByID = [Int: Double]()
    for game in batches.values.joined() where host && !game.live && !game.done &&
      (picks.contains(game.homeTeam.abbrev) || picks.contains(game.awayTeam.abbrev)) &&
      (0...1800).contains(game.startTimeUTC.timeIntervalSinceNow) &&
      old.games[game.id]?.marketHomeAnchor == nil && marketsByID[game.id] == nil {
      marketsByID[game.id] = await markets.pregameWinProbability(
        gameId: game.id, homeTeam: old.team(game.homeTeam.abbrev)?.name ?? game.homeTeam.abbrev,
        awayTeam: old.team(game.awayTeam.abbrev)?.name ?? game.awayTeam.abbrev,
        startTime: game.startTimeUTC)?.home
    }
    let rows = await standings
    var s = Snapshot.read()
    guard !Task.isCancelled, !batches.isEmpty || !details.isEmpty || rows?.standings.count == 32
    else { return s }
    if let rows, rows.standings.count == 32 { s.teams = rows.standings }
    for (c, games) in batches {
      s.schedules[c] = games.map(\.id)
      for var g in games {
        g.marketHomeAnchor = marketsByID[g.id] ?? s.games[g.id]?.marketHomeAnchor
        if g.done, let pair = archivedShots[String(g.id)], pair.count == 2 {
          g.homeTeam.sog = pair[0]
          g.awayTeam.sog = pair[1]
        }
        if let prior = s.games[g.id] {
          if prior.done && g.done {
            g.awayStats = prior.awayStats
            g.homeStats = prior.homeStats
            g.homeTeam.sog = prior.homeTeam.sog ?? g.homeTeam.sog
            g.awayTeam.sog = prior.awayTeam.sog ?? g.awayTeam.sog
          }
          if prior.live && !g.done { continue }
        }
        s.games[g.id] = g
      }
    }
    for var g in details {
      g.tvBroadcasts = g.tvBroadcasts ?? s.games[g.id]?.tvBroadcasts
      s.games[g.id] = g
    }
    s.updated = Date()
    try? JSONEncoder().encode(s).write(to: file, options: .atomic)
    return s
  }
}
