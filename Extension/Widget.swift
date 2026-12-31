import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main struct BundleOfScores: WidgetBundle {
  var body: some Widget {
    Scores()
    LiteScores()
    Live()
  }
}
struct Entry: TimelineEntry {
  var date: Date
  var s: Snapshot
  let clubs: [String]
  var cachedFallback = false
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
    var entry = Entry(date: Date(), s: Snapshot(), clubs: ["NYR", "TOR"])
    entry.cachedFallback = true
    return entry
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
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "TwoClubs", provider: Provider()) { e in
      ScoreDisplay(e: e).containerBackground(for: .widget) { back(e.clubs) }
    }.configurationDisplayName("NYR & TOR Games").description("Last result and next two games")
      .supportedFamilies([.systemMedium, .systemLarge]).contentMarginsDisabled()
  }
  @ViewBuilder func back(_ clubs: [String]) -> some View {
    let ends = clubs.map { code in
      ink(code == "NYR" ? "D80D40" : code == "TOR" ? "0858BD" : colors[code] ?? "0038A8")
    }
    LinearGradient(colors: [ends.first ?? .blue, ink("451F60"), ends.last ?? .blue],
                   startPoint: .leading, endPoint: .trailing)
      .overlay(LinearGradient(colors: [.white.opacity(0.045), .clear, ink("050D23").opacity(0.44)],
                              startPoint: .top, endPoint: .bottom))
  }
}
struct ScoreDisplay: View {
  let e: Entry
  var body: some View {
    if e.cachedFallback {
      Text("Loading scores").font(.headline).foregroundStyle(.white).unredacted()
    } else {
      Panels(e: e)
    }
  }
}

// Keep the widget image payload proportional to the displayed logo.
private struct WidgetLogo: View {
  let code: String
  let height: CGFloat
  @Environment(\.displayScale) private var scale

  var body: some View {
    if let logo = thumbnail {
      Image(uiImage: logo).resizable().scaledToFit()
        .frame(height: height).accessibilityLabel(code)
    } else {
      Text(code).font(.headline).frame(height: height)
    }
  }

  private var thumbnail: UIImage? {
    guard let source = UIImage(named: code + (["TOR", "TBL"].contains(code) ? "_dark" : "_light")), source.size.height > 0 else { return nil }
    let size = CGSize(width: height * min(1.5, source.size.width / source.size.height), height: height)
    let format = UIGraphicsImageRendererFormat()
    format.scale = min(scale, 3)
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in
      source.draw(in: CGRect(origin: .zero, size: size))
    }
  }
}
private extension Game {
  var widgetClock: String {
    let label: String
    switch periodDescriptor?.periodType {
    case "SO": return "SO"
    case "OT":
      let count = (periodDescriptor?.number ?? 4) - 3
      label = count > 1 ? "\(count)OT" : "OT"
    default:
      label = periodDescriptor?.number.map(ord) ?? ""
    }
    let remaining = clock?.inIntermission == true ? "INT" : (clock?.timeRemaining ?? "--:--")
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
      .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.68)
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
      Banner(state: context.state).widgetURL(URL(string: "twoclubs://" + context.state.code))
    } dynamicIsland: { ctx in
      let c = ctx.state.code
      let g = ctx.state.game
      return DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) { Banner(state: ctx.state) }
      } compactLeading: {
        WidgetLogo(code: c, height: 15)
      } compactTrailing: {
        if g.live || g.done {
          Text("\(g.side(c).score ?? 0)-\(g.other(c).score ?? 0) \(g.done ? g.result(c) : g.period)")
            .font(.caption2.bold())
        } else {
          Text("vs " + g.other(c).abbrev).font(.caption2.bold())
        }
      } minimal: {
        WidgetLogo(code: c, height: 14).overlay(alignment: .topTrailing) {
          if g.live { Circle().fill(.red).frame(width: 6, height: 6) }
        }
      }
      .widgetURL(URL(string: "twoclubs://" + c))
    }
  }
}
struct Banner: View {
  let state: Match.ContentState
  @Environment(\.colorScheme) var mode
  var body: some View {
    let g = state.game
    let c = state.code
    let o = g.other(c).abbrev
    HStack(spacing: 5) {
      VStack {
        WidgetLogo(code: c, height: 22)
        if g.live { Text("● LIVE").font(.caption2.bold()).foregroundStyle(red(mode == .dark)) }
      }
      if g.live || g.done {
        Strip(g: g, c: c)
      } else {
        VStack(spacing: 3) {
          Text(g.awayTeam.abbrev + " @ " + g.homeTeam.abbrev).font(.headline)
          Text("Scheduled " + fmt(g.startTimeUTC, "h:mm a 'ET'")).font(.caption)
          Text("Open for live scores").font(.caption2).foregroundStyle(.secondary)
        }
      }
      WidgetLogo(code: o, height: 22)
      Text(Snapshot.read().team(o)?.common ?? o).font(.caption.bold()).minimumScaleFactor(0.7)
        .lineLimit(2)
    }.padding(10).frame(maxWidth: .infinity)
  }
}

private func recordWidgetEvent(_ key: String, _ entry: Entry) {
  let count = entry.s.games.count
  prefs.set(fmt(Date(), "MMM d HH:mm:ss") + " ET · " + String(count) + " games", forKey: "widgetTest." + key)
}

// Independent cache-only widget to isolate provider and rendering failures.
private struct LiteProvider: TimelineProvider {
  func placeholder(in context: Context) -> Entry {
    var e = Entry(date: Date(), s: Snapshot(), clubs: ["NYR", "TOR"])
    e.cachedFallback = true
    return e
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
        if e.cachedFallback {
          Text("Opening saved scores").unredacted()
        } else {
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
        }
      }.font(.caption).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
        .containerBackground(for: .widget) { Color(red: 0.03, green: 0.16, blue: 0.39) }
    }.configurationDisplayName("Hockey Scores Lite").description("Saved scores and upcoming games in Eastern time.").supportedFamilies([.systemMedium])
  }
}
