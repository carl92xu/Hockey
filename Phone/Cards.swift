import SwiftUI

struct ClubMenu: View {
  let i: Int
  let width: CGFloat
  @EnvironmentObject var m: Store
  var body: some View {
    let compact = width < 235
    let role = i == 0 ? "Primary" : "Secondary"
    Menu {
      Picker(i == 0 ? "Primary team" : "Secondary team",
             selection: Binding(get: { m.teams[i] }, set: { m.select(i, $0) })) {
        ForEach(m.s.teams.sorted { $0.name < $1.name }) { t in Text(t.name).tag(t.id) }
      }.pickerStyle(.inline)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 2) {
          Text(compact ? role : role + " team").lineLimit(1).minimumScaleFactor(0.7)
          Spacer(minLength: 0)
          Image(systemName: "chevron.up.chevron.down").imageScale(.small)
        }.font(.caption).foregroundStyle(.secondary)
        HStack(spacing: compact ? 3 : 5) {
          Logo(code: m.teams[i], size: compact ? 30 : 40)
          if let team = m.s.team(m.teams[i]) {
            ViewThatFits(in: .horizontal) {
              Text(team.name).font(.subheadline.bold()).fixedSize()
              VStack(alignment: .leading, spacing: 1) {
                Text(team.place).font(.caption2).foregroundStyle(.secondary)
                Text(team.common).font(.system(size: 14, weight: .bold))
              }.lineLimit(1).minimumScaleFactor(0.65)
            }
          } else {
            Text(m.teams[i]).font(.subheadline.bold())
          }
        }.frame(minHeight: 40)
      }
      .padding(compact ? 8 : 10)
      .frame(width: width, alignment: .leading)
      .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }.buttonStyle(.plain)
      .accessibilityLabel(role + " team")
      .accessibilityValue(m.s.team(m.teams[i])?.name ?? m.teams[i])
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
  var fullSeason = false
  var subset: [Game]? = nil
  var showTeamLogo = false
  var showDividers = true
  var showFirstDivider = true
  @EnvironmentObject var m: Store
  @Environment(\.colorScheme) var mode
  @StateObject private var flag = Flag()
  var more: Bool {
    get { flag.on }
    nonmutating set { flag.on = newValue }
  }
  @Environment(\.openURL) var open
  var body: some View {
    let games = subset ?? m.s.list(c, done)
    VStack(spacing: 0) {
      if !fullSeason {
        NavigationLink(value: HockeyPage.season(c, results: done)) {
          HStack(spacing: 6) {
            Text(done ? "Recent Results" : "Upcoming").font(.headline)
            Image(systemName: "chevron.forward").font(.subheadline.bold())
              .foregroundStyle(.secondary).accessibilityHidden(true)
          }
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(done ? "Show all results this season" : "Show all upcoming games this season")
      }
      if games.isEmpty {
        Text(m.s.schedules[c] == nil ? "Schedule unavailable" : "No games").font(.caption)
          .foregroundStyle(.secondary)
      }
      ForEach(games.prefix(fullSeason ? games.count : (more ? 10 : 5))) { g in
        if showDividers && (showFirstDivider || g.id != games.first?.id) { Divider() }
        HStack(spacing: 3) {
          if showTeamLogo {
            NavigationLink(value: HockeyPage.team(c)) {
              Logo(code: c, size: 36).frame(width: 40, height: 44)
            }.buttonStyle(.plain).accessibilityLabel(m.s.team(c)?.name ?? c)
          }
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
                  let day = g.day(Date())
                  if day == "Tomorrow" {
                    ViewThatFits(in: .horizontal) {
                      Text(day).bold().fixedSize()
                      Text("TMR").bold()
                    }
                  } else {
                    Text(day).bold()
                  }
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
              m.path.append(.team(o))
            } label: {
              HStack(spacing: 4) {
                VStack(alignment: .trailing, spacing: 2) {
                  Name(t: t, wide: w >= 420, prefix: g.homeTeam.abbrev == c ? "vs " : "@ ").font(
                    .system(size: w < 350 ? 12 : 14))
                  if !done && !g.live {
                    Text(t.record).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                      .accessibilityLabel("\(t.wins) wins, \(t.losses) losses, \(t.otLosses) overtime losses")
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
        if m.canRestart(g) {
          Button {
            m.restartActivity(g.id)
          } label: {
            Label("Restart Live Activity", systemImage: "arrow.clockwise")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
          }
          if let error = m.restartErrors[g.id] {
            Text(error).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
          }
        }
      }
      if !fullSeason && games.count > 5 {
        Button(more ? "Less" : "More") { more.toggle() }.font(.subheadline.bold()).padding(
          .vertical, 8)
      }
    }
  }
}

private final class SeasonDisplay: ObservableObject {
  @Published var calendar = false
  @Published var selected: Date?
}

struct PageTitle: View {
  let title: String

  var body: some View {
    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
      .lineLimit(2).minimumScaleFactor(0.8)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct SeasonPage: View {
  let c: String
  let w: CGFloat
  let done: Bool
  @EnvironmentObject var m: Store
  @StateObject private var display = SeasonDisplay()
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let games = m.s.list(c, done)
    VStack(spacing: 4) {
      if display.calendar, let first = games.first {
        let byDay = Dictionary(grouping: games) { east.startOfDay(for: $0.startTimeUTC) }
        let selected = display.selected.flatMap { byDay[$0] == nil ? nil : $0 }
          ?? east.startOfDay(for: first.startTimeUTC)
        calendarMonths(byDay, selected: selected)
        Games(c: c, w: w, done: done, fullSeason: true, subset: byDay[selected], showDividers: false)
          .padding(.horizontal, 12).frame(width: w)
          .background(Color(uiColor: .secondarySystemGroupedBackground),
                      in: RoundedRectangle(cornerRadius: 16))
      } else {
        ScrollView {
          VStack(spacing: 16) {
            Section {
              Games(c: c, w: w, done: done, fullSeason: true, showFirstDivider: false)
                .padding(.horizontal, 12).padding(.vertical, games.isEmpty ? 16 : 4)
                .frame(width: w)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18))
            } header: {
              scheduleHeader
            }
          }.padding(.top, 20)
        }
      }
    }.frame(width: w)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          display.calendar.toggle()
        } label: {
          Label(display.calendar ? "Show list" : "Show calendar",
                systemImage: display.calendar ? "list.bullet" : "calendar")
            .labelStyle(.iconOnly)
            .foregroundStyle(Color.primary)
        }
        .tint(.primary)
        .disabled(games.isEmpty && !display.calendar)
      }
      if #available(iOS 26.0, *) {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
      }
      ToolbarItem(placement: .topBarTrailing) {
        Refresh().labelStyle(.iconOnly)
      }
    }
  }

  private var scheduleHeader: some View {
    PageTitle(title: c + (done ? " Results" : " Upcoming"))
  }

  private func calendarMonths(_ byDay: [Date: [Game]], selected: Date) -> some View {
    let cal = east
    let start = cal.dateInterval(of: .month, for: byDay.keys.min() ?? selected)!.start
    let end = cal.dateInterval(of: .month, for: byDay.keys.max() ?? selected)!.start
    let span = cal.dateComponents([.month], from: start, to: end).month ?? 0
    let months = (0...span).compactMap { cal.date(byAdding: .month, value: $0, to: start) }
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 16) {
          Section {
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
              Section {
                ForEach(months, id: \.self) { month in
                  monthGrid(month, byDay: byDay, selected: selected).id(month)
                  if month != months.last { Divider().padding(.horizontal, 8) }
                }
              } header: {
                VStack(spacing: 0) {
                  HStack(spacing: 0) {
                    ForEach(["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"], id: \.self) {
                      Text($0).font(.caption.bold()).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                  }.padding(.vertical, 6)
                  Divider()
                }.background(Color(uiColor: .secondarySystemGroupedBackground))
              }
            }
            .padding(.horizontal, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18))
          } header: {
            scheduleHeader
          }
        }.padding(.top, 20)
      }
      .onAppear {
        if let month = cal.dateInterval(of: .month, for: selected)?.start, month != start {
          proxy.scrollTo(month, anchor: .bottom)
        }
      }
    }
  }

  private func monthGrid(_ month: Date, byDay: [Date: [Game]], selected: Date) -> some View {
    let cal = east
    let offset = cal.component(.weekday, from: month) - 1
    let count = cal.range(of: .day, in: .month, for: month)!.count
    return VStack(spacing: 4) {
      Text(fmt(month, "MMMM yyyy")).font(.headline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).accessibilityAddTraits(.isHeader)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 3) {
        ForEach(0..<(offset + count), id: \.self) { index in
          if index < offset {
            Color.clear.frame(height: 44)
          } else {
            let date = cal.date(byAdding: .day, value: index - offset, to: month)!
            dayCell(date, game: byDay[date]?.first, active: cal.isDate(date, inSameDayAs: selected))
          }
        }
      }.padding(.bottom, 8)
    }
  }

  private func dayCell(_ date: Date, game: Game?, active: Bool) -> some View {
    Button { display.selected = date } label: {
      VStack(spacing: 1) {
        Text(String(east.component(.day, from: date))).font(.caption.weight(.medium))
          .foregroundStyle(game == nil ? Color.secondary : Color.primary)
        if let game {
          HStack(spacing: 0) {
            Text(game.homeTeam.abbrev == c ? "vs" : "@")
              .font(.system(size: 10, weight: .bold)).foregroundStyle(.orange)
              .lineLimit(1).minimumScaleFactor(0.8)
            Logo(code: game.other(c).abbrev, size: min(25, (w - 12) / 7 - 13))
          }.frame(height: 25)
        } else {
          Color.clear.frame(height: 25)
        }
        if done {
          Group {
            if let game, let own = game.side(c).score, let opponent = game.other(c).score {
              let result = game.result(c)
              HStack(spacing: 2) {
                Text(String(own))
                Text(result).bold().foregroundStyle(resultColor(result, scheme == .dark))
                Text(String(opponent))
              }
              .font(.system(size: 11, weight: .semibold, design: .rounded))
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            } else {
              Color.clear
            }
          }.frame(height: 14)
        }
      }
      .padding(.vertical, done ? 3 : 0)
      .frame(maxWidth: .infinity, minHeight: 44)
      .background(Color.accentColor.opacity(active ? 0.22 : 0), in: RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).disabled(game == nil)
    .accessibilityHidden(game == nil)
    .accessibilityLabel(fmt(date, "MMMM d") + (game?.homeTeam.abbrev == c ? ", home versus " : ", away at ") + (game?.other(c).abbrev ?? ""))
    .accessibilityValue(resultDescription(game))
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private func resultDescription(_ game: Game?) -> String {
    guard let game, game.done, let own = game.side(c).score,
          let opponent = game.other(c).score else { return "" }
    return "\(own) \(game.result(c)) \(opponent)"
  }
}

struct CombinedSchedule: View {
  let width: CGFloat
  @EnvironmentObject var m: Store

  private struct Matchup: Identifiable {
    let game: Game
    let club: String
    let slot: Int
    var id: Int { game.id }
  }

  private var schedule: [Matchup] {
    // A head-to-head game appears once, from the primary team's perspective.
    var seen = Set<Int>()
    var rows = [Matchup]()
    for (slot, club) in m.teams.enumerated() {
      for game in m.s.list(club) where seen.insert(game.id).inserted {
        rows.append(Matchup(game: game, club: club, slot: slot))
      }
    }
    return rows.sorted {
      if $0.game.startTimeUTC == $1.game.startTimeUTC { return $0.slot < $1.slot }
      return $0.game.startTimeUTC < $1.game.startTimeUTC
    }
  }

  var body: some View {
    let rows = schedule
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(m.teams.filter { m.s.schedules[$0] == nil }, id: \.self) { code in
        Text("\(code) schedule unavailable").font(.caption).foregroundStyle(.secondary)
      }
      if rows.isEmpty && m.teams.allSatisfy({ m.s.schedules[$0] != nil }) {
        Text("No upcoming games").foregroundStyle(.secondary)
      }
      ForEach(rows) { row in
        Games(c: row.club, w: width - 67, done: false, fullSeason: true,
              subset: [row.game], showTeamLogo: true, showFirstDivider: row.id != rows.first?.id)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, rows.isEmpty ? 16 : 4).frame(width: width)
    .background(Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18))
  }
}
