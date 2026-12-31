import SwiftUI

struct Standings: View {
  let width: CGFloat
  @StateObject private var flag = Flag()
  var league: Bool {
    get { flag.on }
    nonmutating set { flag.on = newValue }
  }
  @EnvironmentObject var m: Store
  @Environment(\.colorScheme) var mode
  var extra: Bool { league && width >= 900 }
  var w: CGFloat { max(1, min(extra ? 760 : 540, !league && width >= 740 ? (width - 44) / 2 : width - 32)) }
  var body: some View {
    VStack {
      Picker("", selection: $flag.on) {
        Text("Division").tag(false)
        Text("League").tag(true)
      }.pickerStyle(.segmented).frame(maxWidth: 540).padding(.bottom, 6)
      if league {
        block("League", m.s.teams.sorted { $0.leagueSequence < $1.leagueSequence }).background(
          .background, in: RoundedRectangle(cornerRadius: 16)
        ).clipShape(RoundedRectangle(cornerRadius: 16))
      } else {
        let layout =
          width >= 740 ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
          conference("Eastern", "Atlantic", "Metropolitan")
          conference("Western", "Central", "Pacific")
        }
      }
    }.padding(.horizontal, 16).frame(maxWidth: .infinity)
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
          m.path.append(t.id)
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
            Name(t: t, wide: w >= 420).frame(maxWidth: .infinity, alignment: .leading).clipped()
          }
        } else {
          Text(name).bold().frame(maxWidth: .infinity, alignment: .leading)
        }
      }.frame(width: unit * 51).clipped()
      ForEach(0..<(extra ? 7 : 5), id: \.self) { i in
        Text(values[i]).fontWeight(i == 4 ? .bold : .regular).lineLimit(1).minimumScaleFactor(0.6)
          .frame(width: unit * (i >= 5 ? 14 : 8.8))
      }
    }.font(.system(size: min(15, unit * 3.7))).foregroundStyle(
      t == nil ? Color.secondary : Color.primary
    ).frame(width: w, height: t == nil ? 34 : 48).contentShape(Rectangle())
  }
}
