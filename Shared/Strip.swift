import SwiftUI

struct Strip: View {
  let g: Game
  let c: String
  var wide = false
  @Environment(\.colorScheme) var mode
  func score(_ a: Side, _ b: Side) -> some View {
    VStack(spacing: 1) {
      Text(String(a.score ?? 0)).font(
        .system(size: wide ? 28 : 22, weight: .bold, design: .rounded))
      Text("SOG: " + (a.sog.map(String.init) ?? "–")).font(.system(size: wide ? 10 : 8))
    }.lineLimit(1).minimumScaleFactor(0.7).frame(width: wide ? 46 : 35).opacity(
      (a.score ?? 0) < (b.score ?? 0) ? 0.52 : 1)
  }
  var body: some View {
    let a = g.side(c)
    let b = g.other(c)
    HStack(spacing: 0) {
      score(a, b)
      Group {
        if g.done {
          let s = g.result(c)
          let color = resultColor(s, mode == .dark)
          Text(s).bold().foregroundStyle(color).padding(.horizontal, 6).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
        } else if g.clock?.inIntermission == true {
          Text("Intermission").font(.system(size: 10))
        } else {
          VStack {
            Text(g.period).bold()
            Text(g.clock?.timeRemaining ?? "--:--").monospacedDigit()
          }
        }
      }.font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.75).frame(width: g.live ? 72 : 46)
      score(b, a)
    }
  }
}
