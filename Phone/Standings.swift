import SwiftUI

struct Standings: View {
  let layout: ScoreLayout
  var width: CGFloat { layout.width }
  let league: Bool
  @EnvironmentObject var m: Store
  @Environment(\.colorScheme) var mode
  var book: Bool { league && layout.seam != nil }
  var leagueGap: CGFloat { book ? layout.gutter : 0 }
  var extra: Bool { league && width >= 680 }
  var w: CGFloat {
    league ? max(1, min(extra ? 820 : 600, width - 2 * layout.margin)) : layout.card
  }
  var body: some View {
    VStack {
      if league {
        block("League", m.s.teams.sorted { $0.leagueSequence < $1.leagueSequence }).background(
          .background, in: RoundedRectangle(cornerRadius: 16)
        ).clipShape(RoundedRectangle(cornerRadius: 16))
        .mask {
          HStack(spacing: 0) {
            Rectangle()
            Spacer(minLength: 0).frame(width: leagueGap)
            Rectangle()
          }
        }
      } else {
        let columns =
          layout.split ? AnyLayout(HStackLayout(alignment: .top, spacing: layout.gutter)) : AnyLayout(VStackLayout(spacing: 12))
        columns {
          conference("Eastern", "Atlantic", "Metropolitan")
          conference("Western", "Central", "Pacific")
        }
      }
    }.padding(.horizontal, league ? layout.margin : layout.columnMargin).frame(maxWidth: .infinity)
  }
  func conference(_ title: String, _ a: String, _ b: String) -> some View {
    VStack(spacing: 0) {
      Text(title + " Conference").font(.headline).padding()
      block(a, division(a))
      Color.primary.opacity(0.78).frame(width: w, height: 2)
      block(b, division(b))
    }.background(.background, in: RoundedRectangle(cornerRadius: 16)).clipShape(
      RoundedRectangle(cornerRadius: 16))
  }
  func division(_ name: String) -> [Team] {
    m.s.teams.filter { $0.divisionName == name }.sorted {
      $0.divisionSequence < $1.divisionSequence
    }
  }
  func block(_ name: String, _ teams: [Team]) -> some View {
    VStack(spacing: 0) {
      row(name, nil)
      ForEach(teams) { t in
        let selected = m.teams.contains(t.id)
        let dark = mode == .dark
        let color = t.color(dark)
        let special = ["NYR": "4b2438", "TOR": "1e3d73"]
        Button {
          m.path.append(.team(t.id))
        } label: {
          row(name, t)
        }.buttonStyle(.plain)
          .background {
            if selected {
              if dark, let hex = special[t.id] {
                ink(hex)
              } else {
                color.opacity(dark ? 0.4 : 0.12)
              }
            }
          }
          .overlay(alignment: .leading) { if selected { color.frame(width: 3) } }
          .overlay(alignment: .bottom) {
            if teams.last?.id != t.id {
              let cut = !league && t.divisionSequence == 3
              Color.primary.opacity(cut ? 0.55 : 0.12).frame(height: cut ? 1 : 0.5).padding(
                .horizontal, w * 0.025)
            }
          }
      }
    }
  }
  func row(_ name: String, _ t: Team?) -> some View {
    let unit = w / (extra ? 128 : 100)
    let page = max(1, (w - layout.gutter) / 2)
    // Five standard columns plus two wider columns for Streak and Last 10.
    let statUnit = book ? page / (extra ? 72 : 44) : unit
    let labels = ["GP", "W", "L", "OT", "PTS", "Streak", "Last 10"]
    let values =
      t.map {
        [
          String($0.gamesPlayed), String($0.wins), String($0.losses), String($0.otLosses),
          String($0.points), $0.streak, $0.ten,
        ]
      } ?? labels
    return HStack(spacing: 0) {
      Group {
        if let t {
          HStack(spacing: unit) {
            VStack(spacing: 1) {
              Text(String(league ? t.leagueSequence : t.divisionSequence))
              if !league, let n = t.wildcardSequence, (1...2).contains(n) {
                Text("WC\(n)").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
              }
            }.frame(width: unit * 7)
            Logo(code: t.id, size: unit * 7)
            Name(t: t, wide: w >= 420)
              .font(.footnote)
              .frame(maxWidth: .infinity, alignment: .leading).clipped()
          }
        } else {
          Text(name).bold().frame(maxWidth: .infinity, alignment: .leading)
        }
      }.frame(width: book ? page : unit * 51).clipped()
      Spacer(minLength: 0).frame(width: leagueGap)
      ForEach(0..<(extra ? 7 : 5), id: \.self) { i in
        Text(values[i]).fontWeight(i == 4 ? .bold : .regular).lineLimit(1).minimumScaleFactor(0.6)
          .frame(width: statUnit * (i >= 5 ? 14 : 8.8))
      }
    }.font(.system(size: min(15, unit * 3.7))).foregroundStyle(
      t == nil ? Color.secondary : Color.primary
    ).frame(width: w, height: t == nil ? 34 : 48).contentShape(Rectangle())
  }
}
