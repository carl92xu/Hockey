import SwiftUI

struct ClubMenu: View {
  let i: Int
  @EnvironmentObject var m: Store
  var body: some View {
    Menu {
      Picker(i == 0 ? "Primary team" : "Secondary team",
             selection: Binding(get: { m.teams[i] }, set: { m.select(i, $0) })) {
        ForEach(m.s.teams.sorted { $0.name < $1.name }) { t in Text(t.name).tag(t.id) }
      }.pickerStyle(.inline)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(i == 0 ? "Primary team" : "Secondary team").font(.caption).foregroundStyle(.secondary)
        HStack(spacing: 5) {
          if let t = m.s.team(m.teams[i]) {
            Logo(code: t.id, size: 40)
            Text(t.name).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.6)
          }
          Spacer(minLength: 0)
          Image(systemName: "chevron.up.chevron.down").font(.caption)
        }
      }.padding(10).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }.buttonStyle(.plain)
  }
}
struct Name: View {
  let t: Team
  let wide: Bool
  var prefix = ""
  @Environment(\.colorScheme) var mode
  var body: some View {
    VStack(alignment: prefix.isEmpty ? .leading : .trailing, spacing: 1) {
      if !wide {
        Text(t.place).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(
          0.6)
      }
      (Text(prefix).foregroundColor(ink(mode == .dark ? "fbbf24" : "c2410c"))
        + Text(wide ? t.name : t.common)).bold().lineLimit(wide ? 1 : 2).minimumScaleFactor(
          wide ? 0.55 : 0.8
        ).multilineTextAlignment(prefix.isEmpty ? .leading : .trailing)
    }.clipped()
  }
}
struct Card: View {
  let c: String
  let w: CGFloat
  @EnvironmentObject var m: Store
  @Environment(\.colorScheme) var mode
  var body: some View {
    if let t = m.s.team(c) {
      VStack(spacing: 0) {
        t.color(mode == .dark).frame(height: 6)
        VStack(spacing: 12) {
          HStack {
            Logo(code: c, size: w < 350 ? 38 : 48)
            Name(t: t, wide: w >= 420).font(.headline)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
              Text(t.record).font(.subheadline.bold()).monospacedDigit()
              Text("\(t.points) pts").font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.8)
          }
          Grid(alignment: .leading, verticalSpacing: 5) {
            GridRow {
              Text("\(ord(t.divisionSequence)) \(t.divisionName)").frame(
                maxWidth: .infinity, alignment: .leading)
              Text("Streak " + t.streak).gridColumnAlignment(.trailing)
            }
            GridRow {
              Text("\(t.gamesPlayed) games played")
              Text("Last 10: " + t.ten)
            }
          }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
          Games(c: c, w: w, done: false)
          Games(c: c, w: w, done: true)
        }.padding(12)
      }.frame(width: w).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18)).clipShape(
        RoundedRectangle(cornerRadius: 18))
    }
  }
}
struct Games: View {
  let c: String
  let w: CGFloat
  let done: Bool
  @EnvironmentObject var m: Store
  @Environment(\.colorScheme) var mode
  @StateObject private var flag = Flag()
  var more: Bool {
    get { flag.on }
    nonmutating set { flag.on = newValue }
  }
  @Environment(\.openURL) var open
  var body: some View {
    let games = m.s.list(c, done)
    VStack(spacing: 0) {
      Text(done ? "Recent Results" : "Upcoming").font(.headline).frame(
        maxWidth: .infinity, alignment: .leading
      ).padding(.vertical, 8)
      if games.isEmpty {
        Text(m.s.schedules[c] == nil ? "Schedule unavailable" : "No games").font(.caption)
          .foregroundStyle(.secondary)
      }
      ForEach(games.prefix(more ? 10 : 5)) { g in
        Divider()
        HStack(spacing: 3) {
          Button {
            open(g.url)
          } label: {
            let compactScore = w < 390 && (done || g.live)
            let scoreLayout = compactScore
              ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
              : AnyLayout(HStackLayout(spacing: 3))
            scoreLayout {
              VStack(alignment: .leading, spacing: 3) {
                if g.live {
                  Text("● LIVE").foregroundStyle(red(mode == .dark)).bold()
                } else {
                  Text(g.day(Date())).bold()
                  if !done { Text(fmt(g.startTimeUTC, "h:mm a 'ET'")).foregroundStyle(.secondary) }
                }
              }.font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.65).frame(
                width: compactScore ? 116 : w >= 420 ? 84 : 74, alignment: .leading)
              if done || g.live { Strip(g: g, c: c, wide: w >= 420) }
              if !compactScore { Spacer(minLength: 0) }
            }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(Rectangle())
          }.buttonStyle(.plain)
          let o = g.other(c).abbrev
          if let t = m.s.team(o) {
            Button {
              m.path.append(o)
            } label: {
              HStack(spacing: 4) {
                VStack(alignment: .trailing, spacing: 2) {
                  Name(t: t, wide: w >= 420, prefix: g.homeTeam.abbrev == c ? "vs " : "@ ").font(
                    .system(size: w < 350 ? 12 : 14))
                  if !done && !g.live && !g.tv.isEmpty {
                    Text(g.tv).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(
                      .trailing)
                  }
                }
                Logo(code: o, size: w < 350 ? 23 : 30)
              }.frame(maxWidth: done || g.live ? w * 0.39 : w * 0.62,
                      minHeight: 44, alignment: .trailing).contentShape(Rectangle())
            }.buttonStyle(.plain)
          } else {
            Text(o)
          }
        }.frame(minHeight: 52).padding(.vertical, 5)
      }
      if games.count > 5 {
        Button(more ? "Less" : "More") { more.toggle() }.font(.subheadline.bold()).padding(
          .vertical, 8)
      }
    }
  }
}
