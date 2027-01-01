import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main struct BundleOfScores: WidgetBundle {
  var body: some Widget {
    if #available(iOS 18, *) {
      return WidgetBundleBuilder.buildBlock(Scores(), Scores(kind: "TwoClubsList"), LiteScores(), AdaptiveLive())
    }
    return WidgetBundleBuilder.buildBlock(Scores(), Scores(kind: "TwoClubsList"), LiteScores(), Live())
  }
}
struct Entry: TimelineEntry {
  var date: Date
  var s: Snapshot
  let clubs: [String]
  init(date: Date, s source: Snapshot, clubs: [String] = picks) {
    self.date = date
    self.clubs = clubs
    var small = Snapshot()
    small.teams = source.teams
    small.updated = source.updated
    for code in clubs {
      let visible = Array(source.list(code, true).prefix(1)) + Array(source.list(code).prefix(2))
      small.schedules[code] = visible.map(\.id)
      for var game in visible {
        game.tvBroadcasts = nil
        small.games[game.id] = game
      }
    }
    self.s = small
  }
}
struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry {
    Entry(date: Date(), s: .read())
  }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    let entry = Entry(date: Date(), s: .read())
    recordWidgetEvent("Main preview", entry)
    completion(entry)
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    Task {
      var s = Snapshot.read()
      let now = Date()
      let clubs = picks
      recordWidgetEvent("Main started", Entry(date: now, s: s, clubs: clubs))
      let overdue = clubs.filter { c in
        (s.schedules[c] ?? []).isEmpty || s.due(c) || s.list(c).contains {
          $0.startTimeUTC.addingTimeInterval(9900) < now
            && (s.updated ?? .distantPast) < $0.startTimeUTC.addingTimeInterval(9900)
        }
      }
      if !overdue.isEmpty { s = await Feed.shared.refresh(clubs, table: true) }
      let dates = clubs.flatMap { s.list($0).prefix(2) }.flatMap {
        [$0.startTimeUTC, $0.startTimeUTC.addingTimeInterval(9900)]
      }.filter { $0 > now }.sorted()
      let midnight = east.startOfDay(for: now).addingTimeInterval(86400)
      let live = clubs.contains { s.list($0).contains { $0.live } }
      let retry = clubs.contains { (s.schedules[$0] ?? []).isEmpty || s.list($0).contains { $0.startTimeUTC <= now } }
      // Start the minute after fetching so the snapshot's 60-second freshness check can pass.
      let reload = live ? Date().addingTimeInterval(60) : now.addingTimeInterval(retry ? 900 : 43200)
      let next = min(dates.first ?? midnight, midnight, reload)
      let entry = Entry(date: now, s: s, clubs: clubs)
      recordWidgetEvent("Main timeline", entry)
      completion(Timeline(entries: [entry], policy: .after(next)))
    }
  }
}
struct Scores: Widget {
  // Keep the former list identifier working for existing Home Screen placements.
  var kind = "TwoClubs"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: Provider()) { e in
      ScoreFace(e: e)
    }.configurationDisplayName("NYR & TOR Games").description("Last result and next two games")
      .supportedFamilies([.systemMedium, .systemLarge]).contentMarginsDisabled()
  }
}

private struct ScoreFace: View {
  let e: Entry

  var body: some View {
    Panels(e: e).containerBackground(for: .widget) {
      teamGradient(e.clubs)
    }
  }
}

@ViewBuilder private func teamGradient(_ clubs: [String]) -> some View {
  let ends = clubs.map { code in
    ink(code == "NYR" ? "D80D40" : code == "TOR" ? "0858BD" : colors[code] ?? "0038A8")
  }
  LinearGradient(colors: [ends.first ?? .blue, ink("451F60"), ends.last ?? .blue],
                 startPoint: .leading, endPoint: .trailing)
    .overlay(LinearGradient(colors: [.white.opacity(0.045), .clear, ink("050D23").opacity(0.44)],
                            startPoint: .top, endPoint: .bottom))
}

// Keep the widget image payload proportional to the displayed logo.
private struct WidgetLogo: View {
  let code: String
  let height: CGFloat
  var trimPadding = false
  @Environment(\.displayScale) private var scale

  var body: some View {
    if let logo = thumbnail {
      let image = Image(uiImage: logo).renderingMode(.original).resizable()
      Group {
        if #available(iOS 18.0, *) {
          image.widgetAccentedRenderingMode(.fullColor)
        } else {
          image
        }
      }
        .scaledToFit()
        .frame(width: trimPadding ? height : nil, height: height).accessibilityLabel(code)
    } else {
      Text(code).font(.headline).frame(height: height)
    }
  }

  private var thumbnail: UIImage? {
    let useDark = ["TOR", "TBL"].contains(code)
    guard let source = UIImage(named: code + (useDark ? "_dark" : "_light")),
          source.size.height > 0 else { return nil }
    if trimPadding {
      // Normalize the transparent margins in the different club SVGs.
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let canvas = CGSize(width: 96, height: 96)
      let raster = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
        let ratio = min(96 / source.size.width, 96 / source.size.height)
        source.draw(in: CGRect(x: 0, y: 0, width: source.size.width * ratio, height: source.size.height * ratio))
      }
      if let image = raster.cgImage,
         let mask = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8,
                              bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
         let bytes = mask.data?.assumingMemoryBound(to: UInt8.self) {
        mask.clear(CGRect(origin: .zero, size: canvas))
        mask.draw(image, in: CGRect(origin: .zero, size: canvas))
        var left = 96, top = 96, right = -1, bottom = -1
        for y in 0..<96 {
          for x in 0..<96 where bytes[(y * 96 + x) * 4 + 3] > 8 {
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
          }
        }
        if right >= left, bottom >= top,
           let crop = image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) {
          return UIImage(cgImage: crop)
        }
      }
    }
    let size = CGSize(width: height * min(1.5, source.size.width / source.size.height), height: height)
    let format = UIGraphicsImageRendererFormat()
    format.scale = min(scale, 3)
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in
      source.draw(in: CGRect(origin: .zero, size: size))
    }
  }
}
private extension Game {
  var widgetPeriod: String {
    let label: String
    switch periodDescriptor?.periodType {
    case "SO": return "SO"
    case "OT":
      let count = (periodDescriptor?.number ?? 4) - 3
      label = count > 1 ? "\(count)OT" : "OT"
    default:
      label = periodDescriptor?.number.map(ord) ?? ""
    }
    return label
  }

  var widgetTime: String {
    clock?.inIntermission == true ? "INT" : (clock?.timeRemaining ?? "--:--")
  }

  var widgetClock: String {
    let label = widgetPeriod
    if label == "SO" { return label }
    let remaining = widgetTime
    return label.isEmpty ? remaining : label + " " + remaining
  }
}

struct Panels: View {
  let e: Entry
  @Environment(\.widgetFamily) var family
  var large: Bool { family == .systemLarge }
  var body: some View {
    HStack(spacing: 0) {
      ForEach(e.clubs, id: \.self) { c in
        let right = c != e.clubs.first
        if right { Rectangle().fill(.white.opacity(0.23)).frame(width: 0.7) }
        VStack(spacing: large ? 12 : 6) {
          if let team = e.s.team(c) {
            header(team, c, right)
          } else {
            Text(c).bold().frame(height: large ? 150 : 50)
          }
          Rectangle().fill(.white.opacity(0.26)).frame(height: 0.7)
          let next = e.s.list(c)
          let games: [Game?] = [e.s.list(c, true).first, next.first, next.dropFirst().first]
          if games.allSatisfy({ $0 == nil }) {
            Link("Open app to refresh", destination: URL(string: "twoclubs://" + c)!)
              .font(.caption).frame(maxHeight: .infinity)
          } else {
            HStack(spacing: 2) {
              ForEach(0..<3, id: \.self) { i in
                if let g = games[i] {
                  Link(destination: g.url) { column(g, c) }
                    .frame(maxWidth: .infinity)
                } else {
                  Color.clear.frame(maxWidth: .infinity)
                }
              }
            }.frame(maxHeight: .infinity)
          }
        }.frame(maxWidth: .infinity).padding(.horizontal, 7)
      }
    }.padding(.horizontal, 4).padding(.vertical, large ? 16 : 10)
      .foregroundStyle(.white)
      .lineLimit(1).minimumScaleFactor(0.68)
  }

  @ViewBuilder private func header(_ t: Team, _ code: String, _ right: Bool) -> some View {
    let logo = WidgetLogo(code: code, height: large ? 85 : 51)
      .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    let stats = VStack(spacing: large ? 4 : 1) {
      Text(t.record).font(.system(size: large ? 21 : 14, weight: .bold, design: .rounded))
      Text("\(t.points) pts").font(.system(size: large ? 16 : 12, weight: .semibold)).opacity(0.92)
      Text(ord(t.divisionSequence) + " " + (t.divisionName == "Metropolitan" ? "Metro" : t.divisionName))
        .font(.system(size: large ? 13 : 10, weight: .medium)).opacity(0.8)
    }.frame(maxWidth: .infinity)
    if large {
      VStack(spacing: 6) { logo; stats }
    } else {
      HStack(spacing: 1) {
        if !right { logo }
        stats
        if right { logo }
      }
    }
  }

  private func column(_ g: Game, _ c: String) -> some View {
    let opponent = g.other(c)
    let result = g.result(c)
    let score = "\(g.side(c).score ?? 0)-\(opponent.score ?? 0)"
    let day = g.done ? "LAST" : g.day(e.date, true).uppercased()
    let time = fmt(g.startTimeUTC, east.component(.minute, from: g.startTimeUTC) == 0 ? "h a" : "h:mm a")
    return VStack(spacing: large ? 7 : 2) {
      Text(g.live ? "● LIVE" : day)
        .font(.system(size: large ? 12 : 10, weight: .bold)).tracking(0.4)
        .foregroundStyle(g.live ? ink("FF867D") : .white.opacity(0.78))
      HStack(alignment: .firstTextBaseline, spacing: 1) {
        Text(g.homeTeam.abbrev == c ? "vs" : "@")
          .font(.system(size: large ? 11 : 9, weight: .bold)).foregroundStyle(ink("FFD479"))
        Text(opponent.abbrev).font(.system(size: large ? 15 : 13, weight: .heavy))
      }
      HStack(spacing: 2) {
        if g.done {
          Text(result).foregroundStyle(resultColor(result, true)).bold()
        }
        Text(g.done || g.live ? score : time)
      }.font(.system(size: large ? 14 : 11.5, weight: .semibold, design: .rounded))
        .monospacedDigit().padding(.vertical, large ? 4 : 2)
      if g.live {
        Text(g.widgetClock)
          .font(.system(size: large ? 12 : 10, weight: .bold))
          .monospacedDigit().foregroundStyle(ink("92FFDA"))
      } else {
        Text(fmt(g.startTimeUTC, "MMM d"))
          .font(.system(size: large ? 12 : 10, weight: .medium)).opacity(0.78)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
struct Live: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: Match.self) { context in
      LivePresentation(state: context.state, stale: context.isStale)
        .widgetURL(URL(string: "twoclubs://" + context.state.code))
    } dynamicIsland: { ctx in
      let c = ctx.state.code
      let g = ctx.state.game
      return DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) { Banner(state: ctx.state, stale: ctx.isStale) }
      } compactLeading: {
        if g.live || g.done {
          CompactScores(first: g.side(c), second: g.other(c))
        } else {
          HStack(spacing: 1) {
            WidgetLogo(code: c, height: 16).frame(width: 16)
            WidgetLogo(code: g.other(c).abbrev, height: 16).frame(width: 16)
          }
        }
      } compactTrailing: {
        if g.live {
          VStack(spacing: 1) {
            Text(g.widgetPeriod.isEmpty ? "LIVE" : g.widgetPeriod)
              .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            if g.widgetPeriod != "SO" {
              Text(g.widgetTime).font(.system(size: 11, weight: .bold)).monospacedDigit()
            }
          }.lineLimit(1).minimumScaleFactor(0.7)
        } else if g.done {
          Text(g.result(c)).font(.caption2.bold())
        } else {
          Text(fmt(g.startTimeUTC, "h:mm a")).font(.caption2.bold()).minimumScaleFactor(0.75)
        }
      } minimal: {
        CompactScores(first: g.side(c), second: g.other(c))
      }
      .widgetURL(URL(string: "twoclubs://" + c))
    }
  }
}

private struct LivePresentation: View {
  @Environment(\.isActivityFullscreen) private var fullscreen
  let state: Match.ContentState
  let stale: Bool

  var body: some View {
    if fullscreen {
      StandByScoreboard(state: state, stale: stale)
        .background {
          teamGradient([state.game.awayTeam.abbrev, state.game.homeTeam.abbrev])
            .ignoresSafeArea()
        }
        .activityBackgroundTint(.black)
    } else {
      Group {
        if #available(iOS 18, *) {
          ActivityCard(state: state, stale: stale)
        } else {
          Banner(state: state, stale: stale)
        }
      }
      .background(scoreboardBackground(state.game))
      .activityBackgroundTint(.clear)
    }
  }
}

private struct CompactScores: View {
  let first: Side
  let second: Side

  var body: some View {
    ViewThatFits {
      pair(logo: 17, digits: 11)
      pair(logo: 16, digits: 10)
      pair(logo: 15, digits: 10)
      pair(logo: 14, digits: 10)
      pair(logo: 13, digits: 9)
      pair(logo: 12, digits: 9)
    }
  }

  private func pair(logo: CGFloat, digits: CGFloat) -> some View {
    VStack(spacing: 0) {
      row(first, logo: logo, digits: digits)
      row(second, logo: logo, digits: digits)
    }
  }

  private func row(_ side: Side, logo: CGFloat, digits: CGFloat) -> some View {
    HStack(spacing: 1) {
      WidgetLogo(code: side.abbrev, height: logo, trimPadding: true)
      Text(side.score.map(String.init) ?? "–")
        .font(.system(size: min(14, logo - 1), weight: .bold, design: .rounded))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
        .frame(width: digits)
    }
    .padding(.leading, 2)
    .padding(.trailing, 1)
    .accessibilityElement(children: .combine)
  }
}

@available(iOS 18, *)
private struct AdaptiveLive: Widget {
  var body: some WidgetConfiguration {
    Live().body.supplementalActivityFamilies([.small])
  }
}

@available(iOS 18, *)
private struct ActivityCard: View {
  @Environment(\.activityFamily) private var family
  let state: Match.ContentState
  let stale: Bool

  var body: some View {
    if family == .small {
      watchScoreboard
    } else {
      Banner(state: state, stale: stale)
    }
  }

  private let clubWidth: CGFloat = 32

  private var watchScoreboard: some View {
    let g = state.game
    let playing = g.live || g.done
    let away = g.awayTeam.sog.map(String.init) ?? "–"
    let home = g.homeTeam.sog.map(String.init) ?? "–"
    return VStack(spacing: 2) {
      HStack(spacing: 2) {
        club(g.awayTeam)
        if playing { goals(g.awayTeam) }
        Text(g.done ? "Final" : g.live ? g.widgetClock : fmt(g.startTimeUTC, "h:mm a"))
          .font(.system(size: 13, weight: .semibold, design: .rounded))
          .frame(maxWidth: .infinity)
        if playing { goals(g.homeTeam) }
        club(g.homeTeam)
      }
      HStack(spacing: 5) {
        Text(g.awayTeam.abbrev).frame(width: clubWidth)
        Spacer(minLength: 0)
        if g.id == Match.demoID {
          Text("DEMO")
        } else if stale && g.live {
          Text("Stale")
        } else if let situation = g.activeSituation {
          IceIndicators(situation: situation, compact: true)
        } else if playing {
          Text("SOG " + away + " - " + home)
        } else {
          Text("ET")
        }
        Spacer(minLength: 0)
        Text(g.homeTeam.abbrev).frame(width: clubWidth)
      }.font(.system(size: 11, weight: .semibold)).opacity(0.86)
    }
    .padding(.horizontal, 7).padding(.vertical, 4)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .foregroundStyle(.white).monospacedDigit().lineLimit(1).minimumScaleFactor(0.68)
  }

  private func club(_ side: Side) -> some View {
    WidgetLogo(code: side.abbrev, height: clubWidth)
      .frame(width: clubWidth, height: clubWidth)
  }

  private func goals(_ side: Side) -> some View {
    Text(side.score.map(String.init) ?? "–")
      .font(.system(size: 21, weight: .bold, design: .rounded))
  }
}

private struct IceIndicators: View {
  let situation: IceSituation
  var compact = false

  var body: some View {
    let away = situation.indicators(away: true)
    let home = situation.indicators(away: false)
    let short = compact || away.count + home.count > 1
    HStack(spacing: 3) {
      if !away.isEmpty { Image(systemName: "arrowtriangle.left.fill").imageScale(.small) }
      labels(away, short: short)
      if !away.isEmpty && !home.isEmpty { Text("·") }
      labels(home, short: short)
      if !home.isEmpty { Image(systemName: "arrowtriangle.right.fill").imageScale(.small) }
    }.font(.system(size: 11, weight: .bold))
  }

  private func labels(_ tags: [String], short: Bool) -> some View {
    ForEach(tags, id: \.self) { tag in
      let name = tag == "PP" ? "Power Play" : "Empty Net"
      Text(short ? tag : name).foregroundStyle(tag == "PP" ? ink("80EAFF") : ink("FFD176"))
        .accessibilityLabel(name)
    }
  }
}

private extension Game {
  var activeSituation: IceSituation? {
    guard live, clock?.inIntermission != true, periodDescriptor?.periodType != "SO",
          let situation, !situation.indicators(away: true).isEmpty ||
            !situation.indicators(away: false).isEmpty else { return nil }
    return situation
  }
}

private func scoreboardBackground(_ game: Game) -> some View {
  LinearGradient(colors: [
    ink(colors[game.awayTeam.abbrev] ?? "123973").opacity(0.50),
    ink("10141D"),
    ink(colors[game.homeTeam.abbrev] ?? "123973").opacity(0.50)
  ], startPoint: .leading, endPoint: .trailing)
  .background(Color.black)
  .overlay(LinearGradient(colors: [.white.opacity(0.06), .clear, .black.opacity(0.20)],
                          startPoint: .top, endPoint: .bottom))
}

private struct WinChanceChart: View {
  let game: Game
  let stale: Bool

  // Equal-strength Poisson scoring, three goals per team per 60 minutes.
  // Split ties evenly at the end of regulation.
  private var awayChance: Int? {
    guard game.live, !stale else { return nil }
    if let chance = game.espnAwayPercent { return chance }
    guard let a = game.awayTeam.score, let h = game.homeTeam.score,
          let period = game.periodDescriptor?.number, (1...3).contains(period),
          let clock = game.clock else { return nil }
    var seconds = (3 - period) * 1200
    if clock.inIntermission != true {
      let parts = (clock.timeRemaining ?? "").split(separator: ":")
      guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]),
            (0...20).contains(m), (0...59).contains(s) else { return nil }
      seconds += m * 60 + s
    }
    let mean = Double(seconds) / 1200
    var probabilities = [exp(-mean)]
    for k in 1...24 {
      probabilities.append(probabilities[k - 1] * mean / Double(k))
    }
    var win = 0.0
    for (i, p) in probabilities.enumerated() {
      for (j, q) in probabilities.enumerated() {
        if a + i > h + j { win += p * q }
        else if a + i == h + j { win += p * q / 2 }
      }
    }
    return min(99, max(1, Int((100 * win).rounded())))
  }

  var body: some View {
    if let away = awayChance {
      let source = game.espnAwayPercent == nil ? "NY Leafs" : "ESPN"
      VStack(spacing: 4) {
        HStack {
          Text("\(away)%")
          Spacer(minLength: 4)
          Text("Win chance · \(source)")
            .font(.system(size: 11, weight: .semibold)).opacity(0.9)
            .minimumScaleFactor(0.7)
          Spacer(minLength: 4)
          Text("\(100 - away)%")
        }
        .font(.system(size: 14, weight: .bold, design: .rounded))
        .monospacedDigit().lineLimit(1)
        GeometryReader { geo in
          let gap: CGFloat = (1...99).contains(away) ? 2 : 0
          let width = max(0, geo.size.width - gap)
          let left = width * CGFloat(away) / 100
          HStack(spacing: gap) {
            Capsule().fill(.white).frame(width: left)
            Capsule().fill(.white.opacity(0.5)).frame(width: width - left)
          }
        }.frame(height: 5)
      }
      .foregroundStyle(.white)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Win chance, \(source), \(game.awayTeam.abbrev) \(away) percent, \(game.homeTeam.abbrev) \(100 - away) percent")
    }
  }
}

private struct StandByScoreboard: View {
  let state: Match.ContentState
  let stale: Bool
  private var game: Game { state.game }

  @ViewBuilder private func stat(_ label: String, _ away: Int?, _ home: Int?, suffix: String = "") -> some View {
    if let away, let home {
      HStack {
        Text(String(away) + suffix)
        Spacer()
        Text(String(home) + suffix)
      }
      .font(.system(size: 14, weight: .bold, design: .rounded))
      .overlay {
        Text(label).font(.system(size: 10, weight: .semibold)).tracking(0.8).opacity(0.88)
      }
    }
  }

  private func comparisons(rows: Int) -> some View {
    let a = game.awayStats
    let h = game.homeStats
    return VStack(spacing: 4) {
      stat("SHOTS ON GOAL", game.awayTeam.sog, game.homeTeam.sog)
      if rows >= 2 { stat("HITS", a?.hits, h?.hits) }
      if rows >= 3 { stat("BLOCKED SHOTS", a?.blocks, h?.blocks) }
      if rows >= 4 { stat("FACEOFF WIN %", a?.faceoffs, h?.faceoffs, suffix: "%") }
    }.padding(.horizontal, 28)
  }

  var body: some View {
    VStack(spacing: 10) {
      Banner(state: state, stale: stale, large: true)
      if game.live || game.done {
        ViewThatFits(in: .vertical) {
          comparisons(rows: 4)
          comparisons(rows: 3)
          comparisons(rows: 2)
          comparisons(rows: 1)
        }
      } else {
        Text(fmt(game.startTimeUTC, "EEEE, MMM d")).font(.headline)
        if !game.tv.isEmpty { Text(game.tv).font(.caption.bold()) }
      }
    }
    .lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white)
    .monospacedDigit()
    .padding(.vertical, 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct Banner: View {
  let state: Match.ContentState
  let stale: Bool
  var large = false

  private func team(_ side: Side) -> some View {
    VStack(spacing: 2) {
      WidgetLogo(code: side.abbrev, height: large ? 52 : 32, trimPadding: large)
      Text(side.abbrev).font(.system(size: large ? 15 : 11, weight: .bold)).tracking(0.5)
    }.frame(width: large ? 64 : 52)
  }

  private func score(_ side: Side) -> some View {
    VStack(spacing: 1) {
      Text(side.score.map(String.init) ?? "–")
        .font(.system(size: large ? 46 : 30, weight: .bold, design: .rounded))
      if !large || state.game.awayTeam.sog == nil || state.game.homeTeam.sog == nil {
        Text("SOG " + (side.sog.map(String.init) ?? "–"))
          .font(.system(size: 10, weight: .medium)).opacity(0.78)
      }
    }.frame(width: large ? 60 : 43).minimumScaleFactor(0.7)
  }

  var body: some View {
    VStack(spacing: large ? 8 : 0) {
      scoreboard
      WinChanceChart(game: state.game, stale: stale)
        .padding(.horizontal, large ? 28 : 16)
        .padding(.bottom, large ? 0 : 10)
    }
  }

  @ViewBuilder private var scoreboard: some View {
    let g = state.game
    let playing = g.live || g.done
    HStack(spacing: 0) {
      team(g.awayTeam)
      if playing { score(g.awayTeam) }
      VStack(spacing: 4) {
        if g.id == Match.demoID {
          Text("DEMO").font(.caption2.bold()).foregroundStyle(.secondary)
        } else if let situation = g.activeSituation, !stale {
          IceIndicators(situation: situation)
        } else if !g.live || stale {
          Text(g.live ? "Tap to refresh" : "NHL").font(.caption2.bold()).opacity(0.8)
        }
        Text(g.done ? "Final" : g.live ? g.widgetClock : fmt(g.startTimeUTC, "h:mm a 'ET'"))
          .font(.system(size: large ? 22 : 16, weight: .semibold, design: .rounded))
        if !playing { Text("Tap for live scores").font(.caption2).opacity(0.8) }
      }.frame(maxWidth: .infinity).minimumScaleFactor(0.65)
      if playing { score(g.homeTeam) }
      team(g.homeTeam)
    }
    .foregroundStyle(.white).lineLimit(1).monospacedDigit()
    .padding(.horizontal, 10).padding(.vertical, large ? 0 : 8)
  }
}

private func recordWidgetEvent(_ key: String, _ entry: Entry) {
  let count = entry.s.games.count
  let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
  prefs.set("Build " + build + " · " + fmt(Date(), "MMM d HH:mm:ss") + " ET · " + String(count) + " games", forKey: "widgetTest." + key)
}

// Independent cache-only widget to isolate provider and rendering failures.
private struct LiteProvider: TimelineProvider {
  func placeholder(in context: Context) -> Entry {
    Entry(date: Date(), s: .read())
  }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    let e = Entry(date: Date(), s: .read())
    recordWidgetEvent("Lite preview", e)
    completion(e)
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let e = Entry(date: Date(), s: .read())
    recordWidgetEvent("Lite timeline", e)
    completion(Timeline(entries: [e], policy: .after(e.date.addingTimeInterval(1800))))
  }
}

private struct LiteScores: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HockeyScoresLite", provider: LiteProvider()) { e in
      VStack(spacing: 6) {
        HStack(alignment: .top, spacing: 12) {
          ForEach(e.clubs, id: \.self) { c in
            VStack(alignment: .leading, spacing: 5) {
              Text(c + "   " + (e.s.team(c)?.record ?? "")).font(.headline)
              let games = Array(e.s.list(c, true).prefix(1)) + Array(e.s.list(c).prefix(2))
              if games.isEmpty { Text("Open Games to refresh") }
              ForEach(games, id: \.id) { game in
                HStack {
                  Text((game.homeTeam.abbrev == c ? "vs " : "@ ") + game.other(c).abbrev)
                  Spacer(minLength: 2)
                  if game.done || game.live {
                    Text((game.live ? "Live " : game.result(c) + " ") + String(game.side(c).score ?? 0) + "-" + String(game.other(c).score ?? 0))
                  } else {
                    Text(fmt(game.startTimeUTC, "M/d h:mm a"))
                  }
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        Text(e.s.updated.map { "Saved " + fmt($0, "MMM d h:mm a") + " ET" } ?? "Open Games to refresh").opacity(0.8)
      }.font(.caption).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
        .containerBackground(for: .widget) { Color(red: 0.03, green: 0.16, blue: 0.39) }
    }.configurationDisplayName("Hockey Scores Lite").description("Saved scores and upcoming games in Eastern time.").supportedFamilies([.systemMedium])
  }
}
