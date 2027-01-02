import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct Configuration: Sendable {
  public var apiKey: String?
  public var country: String
  public var crossCheck: Bool
  public init(apiKey: String? = nil, country: String = "US", crossCheck: Bool = false) {
    self.apiKey = apiKey
    self.country = country
    self.crossCheck = crossCheck
  }
}
public typealias Chances = (home: Double, away: Double)
public func implied(_ line: Double) -> Double? {
  guard line.isFinite, abs(line) >= 100 else { return nil }
  return line < 0 ? -line / (100 - line) : 100 / (100 + line)
}
public func normalized(home: Double, away: Double) -> Chances? {
  guard let h = implied(home), let a = implied(away) else { return nil }
  let p = h / (h + a)
  return (p, 1 - p)
}

// Claim before sending, even if the request subsequently fails.
private actor CrossCheckGate {
  static let shared = CrossCheckGate()
  func claim(_ id: Int) -> Bool {
    let key = "NHLProbability.crossCheck.\(id)"
    guard !UserDefaults.standard.bool(forKey: key) else { return false }
    UserDefaults.standard.set(true, forKey: key)
    return true
  }
}

public actor Pregame {
  typealias Object = [String: Any]
  private let config: Configuration
  private var cache = [Int: Double]()
  private var pending = [Int: Task<Double?, Never>]()
  private let session: URLSession
  public init(_ configuration: Configuration = .init(), session: URLSession = .shared) {
    config = configuration
    self.session = session
  }
  private func fetch(_ url: URL?) async -> Any? {
    guard let url,
      let (data, response) = try? await session.data(
        for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return try? JSONSerialization.jsonObject(with: data)
  }
  private let base = "https://api-web.nhle.com/v1/"
  static func number(_ value: Any?) -> Double? {
    if let n = value as? Double { return n }
    return (value as? String).flatMap(Double.init)
  }
  static func partner(_ object: Object) -> Double? {
    func line(_ side: String) -> Double? {
      guard let team = object[side] as? Object, let odds = team["odds"] as? [Object] else {
        return nil
      }
      return number(odds.first { $0["description"] as? String == "MONEY_LINE_2_WAY" }?["value"])
    }
    guard let h = line("homeTeam"), let a = line("awayTeam") else { return nil }
    return normalized(home: h, away: a)?.home
  }
  static func canonical(_ name: String) -> String {
    name.folding(
      options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")
    ).lowercased().filter { $0.isLetter }
  }
  static func external(_ events: [Object], home: String, away: String, start: Date) -> Double? {
    for e in events {
      guard let h = e["home_team"] as? String, let a = e["away_team"] as? String,
        canonical(h) == canonical(home), canonical(a) == canonical(away),
        let utc = e["commence_time"] as? String, let date = ISO8601DateFormatter().date(from: utc),
        abs(date.timeIntervalSince(start)) < 3600
      else { continue }
      let values: [Double] = (e["bookmakers"] as? [Object] ?? []).compactMap { book in
        guard let markets = book["markets"] as? [Object],
          let pairs = markets.first(where: { $0["key"] as? String == "h2h" })?["outcomes"]
            as? [Object], pairs.count == 2,
          let hl = number(pairs.first { $0["name"] as? String == h }?["price"]),
          let al = number(pairs.first { $0["name"] as? String == a }?["price"])
        else { return nil }
        return normalized(home: hl, away: al)?.home
      }
      if !values.isEmpty { return values.reduce(0, +) / Double(values.count) }
    }
    return nil
  }

  public func pregameWinProbability(
    gameId: Int, homeTeam: String, awayTeam: String, startTime: Date? = nil
  ) async -> Chances? {
    if let p = cache[gameId] { return (p, 1 - p) }
    if let startTime, startTime <= Date() { return nil }
    let task: Task<Double?, Never>
    if let existing = pending[gameId] {
      task = existing
    } else {
      task = Task { await self.market(gameId, homeTeam, awayTeam, startTime) }
      pending[gameId] = task
    }
    let p = await task.value
    pending[gameId] = nil
    if let p {
      if !config.crossCheck || startTime.map({ $0.timeIntervalSinceNow <= 1800 }) == true {
        cache[gameId] = p
      }
      return (p, 1 - p)
    }
    return nil
  }
  private func market(_ id: Int, _ home: String, _ away: String, _ scheduled: Date?) async
    -> Double?
  {
    guard config.country.count == 2, config.country.allSatisfy({ $0.isLetter }) else { return nil }
    let prefix = base + "partner-game/" + config.country.uppercased() + "/"
    var game: Object?
    for path in ["\(id)/now", "now"] {
      guard let board = await fetch(URL(string: prefix + path)) as? Object else { continue }
      game = (board["games"] as? [Object] ?? [board]).first {
        ($0["gameId"] as? Int ?? $0["id"] as? Int) == id
      }
      if game != nil { break }
    }
    let boardDate = (game?["startTimeUTC"] as? String).flatMap {
      ISO8601DateFormatter().date(from: $0)
    }
    guard scheduled.map({ $0 > Date() }) ?? true, boardDate.map({ $0 > Date() }) ?? true else {
      return nil
    }
    if let phase = game?["gameState"] as? String, !["FUT", "PRE"].contains(phase) { return nil }
    let nhl = game.flatMap(Self.partner)
    guard let start = boardDate ?? scheduled else { return nhl }
    guard config.crossCheck, let key = config.apiKey, !key.isEmpty,
      start.timeIntervalSinceNow <= 1800
    else { return nhl }
    var url = URLComponents(string: "https://api.the-odds-api.com/v4/sports/icehockey_nhl/odds")!
    url.queryItems = ["regions": "us", "markets": "h2h", "oddsFormat": "american", "apiKey": key]
      .map { URLQueryItem(name: $0.key, value: $0.value) }
    guard await CrossCheckGate.shared.claim(id), start > Date() else { return nhl }
    guard let slate = await fetch(url.url) as? [Object],
      let other = Self.external(slate, home: home, away: away, start: start)
    else { return nhl }
    return nhl.map { ($0 + other) / 2 } ?? other
  }

  public func anchor(gameId: Int, homeTeam: String, awayTeam: String, startTime: Date? = nil) async
    -> Chances?
  {
    await pregameWinProbability(
      gameId: gameId, homeTeam: homeTeam, awayTeam: awayTeam, startTime: startTime)
  }
}

// Read-only market data. Store only rounded samples in the activity payload.
public actor Polymarket {
  public static let shared = Polymarket()
  private var tokens = [String: String]()
  private struct Event: Decodable { let markets: [Market] }
  struct Market: Decodable {
    let slug, sportsMarketType, outcomes, clobTokenIds: String?
    let active, closed, acceptingOrders: Bool?

    func token(slug expected: String, away: String, home: String) -> String? {
      func strings(_ json: String?) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data((json ?? "").utf8))) ?? []
      }
      let names = strings(outcomes).map(Pregame.canonical)
      let ids = strings(clobTokenIds)
      guard slug == expected, sportsMarketType == "moneyline", active == true,
            closed == false, acceptingOrders == true, names.count == 2, ids.count == 2,
            let i = names.firstIndex(of: Pregame.canonical(away)),
            names[1-i] == Pregame.canonical(home), !ids[i].isEmpty, ids[i].allSatisfy(\.isNumber)
      else { return nil }
      return ids[i]
    }
  }

  struct Book: Decodable {
    struct Level: Decodable { let price: String }
    let timestamp, asset_id: String
    let bids, asks: [Level]
    func percent(token: String, now: Date) -> Int? {
      guard asset_id == token, let stamp = Double(timestamp),
            (-5...90).contains(now.timeIntervalSince1970 - stamp / 1000),
            let bid = bids.compactMap({ Double($0.price) }).max(),
            let ask = asks.compactMap({ Double($0.price) }).min(),
            bid > 0, ask < 1, bid <= ask, ask - bid <= 0.100001 else { return nil }
      return min(99, max(1, Int(((bid + ask) * 50).rounded())))
    }
  }

  private struct History: Decodable {
    struct Point: Decodable { let t: Int; let p: Double }
    let history: [Point]
  }

  private func read<T: Decodable>(_ path: String) async -> T? {
    guard let url = URL(string: path),
          let (data, response) = try? await URLSession.shared.data(for:
            URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  public func live(slug: String, away: String, home: String, start: Date) async
    -> (percent: Int, trend: [UInt8])? {
    if tokens[slug] == nil {
      guard let event: Event = await read("https://gamma-api.polymarket.com/events/slug/" + slug),
            let token = event.markets.compactMap({ $0.token(slug: slug, away: away, home: home) }).first
      else { return nil }
      tokens[slug] = token
    }
    guard let token = tokens[slug] else { return nil }
    let base = "https://clob.polymarket.com/"
    let from = Int(start.timeIntervalSince1970)
    let to = Int(Date().timeIntervalSince1970)
    async let history: History? = read(base + "prices-history?market=\(token)&startTs=\(from)&endTs=\(to)&fidelity=1")
    guard let book: Book = await read(base + "book?token_id=" + token),
          let percent = book.percent(token: token, now: Date()) else { return nil }
    let points = (await history)?.history.filter {
      $0.t >= from && $0.t <= to && (0...1).contains($0.p)
    }.sorted { $0.t < $1.t } ?? []
    let count = min(80, points.count)
    let trend = (0..<count).map { i in
      UInt8((points[i * points.count / count].p * 100).rounded())
    }
    return (percent, trend)
  }
}
