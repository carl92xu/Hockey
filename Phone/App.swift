import ActivityKit
import BackgroundTasks
import SwiftUI
import UIKit
import WidgetKit

@MainActor final class Store: ObservableObject {
  @Published var s = Snapshot.read()
  @Published var teams = picks
  @Published var homePath = [String]()
  @Published var standingsPath = [String]()
  var path: [String] {
    get { tab == 0 ? homePath : tab == 1 ? standingsPath : [] }
    set {
      if tab == 0 { homePath = newValue }
      if tab == 1 { standingsPath = newValue }
    }
  }
  @Published var tab = 0
  @Published var league = false
  @Published var slot = 0
  var visible: [String] {
    if let last = path.last { return [last] }
    return tab == 0 ? teams : []
  }
  var live: [Int] { Set(visible.flatMap { s.list($0).filter(\.live).map(\.id) }).sorted() }
  func select(_ i: Int, _ code: String) {
    if teams.contains(code) { if teams[i] != code { teams.reverse() } } else { teams[i] = code }
    prefs.set(teams, forKey: "teams")
    WidgetCenter.shared.reloadAllTimelines()
    Task { await load([code]) }
  }
  func load(_ clubs: [String], _ table: Bool = false, _ ids: [Int] = []) async {
    s = await Feed.shared.refresh(clubs, table: table, poll: ids)
    WidgetCenter.shared.reloadAllTimelines()
    schedule()
    await activities()
  }
  func schedule() {
    let dates = teams.flatMap { s.list($0) }.filter { !$0.live && $0.startTimeUTC > Date() }.map(
      \.startTimeUTC)
    if let d = dates.min() { submit("match.refresh", d.addingTimeInterval(30)) }
  }
  func submit(_ id: String, _ d: Date) {
    let r = BGAppRefreshTaskRequest(identifier: id)
    r.earliestBeginDate = d
    try? BGTaskScheduler.shared.submit(r)
  }
  var watched = Set<String>()
  func activities() async {
    var games = [Int: String]()
    for c in teams.reversed() { for g in s.list(c) where g.live { games[g.id] = c } }
    for a in Activity<Match>.activities {
      let id = a.attributes.id
      if let code = games.removeValue(forKey: id), let g = s.games[id] {
        await a.update(content(g, code))
        watch(a)
      } else if let g = s.games[id], g.done {
        await a.end(
          content(g, a.content.state.code), dismissalPolicy: .after(Date().addingTimeInterval(1800))
        )
      } else {
        await a.end(nil, dismissalPolicy: .immediate)
      }
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    for (id, c) in games {
      guard let g = s.games[id], !prefs.bool(forKey: "dismiss\(id)") else { continue }
      let value = content(g, c)
      if let a =
        (try? Activity.request(attributes: Match(id: id), content: value, pushType: .token))
        ?? (try? Activity.request(attributes: Match(id: id), content: value, pushType: nil))
      {
        watch(a)
      }
    }
  }
  func content(_ game: Game, _ c: String) -> ActivityContent<Match.ContentState> {
    var g = game
    g.tvBroadcasts = nil
    return ActivityContent(
      state: Match.ContentState(game: g, code: c, primary: c == teams.first),
      staleDate: g.live ? Date().addingTimeInterval(90) : nil)
  }
  func watch(_ a: Activity<Match>) {
    guard watched.insert(a.id).inserted else { return }
    Task {
      for await token in a.pushTokenUpdates { prefs.set(token, forKey: "token\(a.attributes.id)") }
    }
    Task {
      for await state in a.activityStateUpdates {
        if state == .dismissed { prefs.set(true, forKey: "dismiss\(a.attributes.id)") }
      }
    }
  }
  func background(_ full: Bool) async {
    if full { submit("league.refresh", Date().addingTimeInterval(43200)) }
    await load(full ? Array(colors.keys) : teams, true)
    while !Task.isCancelled {
      let ids = Set(teams.flatMap { s.list($0).filter(\.live).map(\.id) })
      if ids.isEmpty { return }
      do { try await Task.sleep(for: .seconds(20)) } catch { return }
      await load([], false, Array(ids))
    }
  }
}
@main struct HockeyApp: App {
  @StateObject var store = Store()
  var body: some Scene {
    WindowGroup { Root().environmentObject(store) }
      .backgroundTask(.appRefresh("league.refresh")) { await store.background(true) }
      .backgroundTask(.appRefresh("match.refresh")) { await store.background(false) }
  }
}
// Balance asymmetric system insets only when two readable columns still fit.
struct ScoreLayout {
  let available: CGFloat
  let imbalance: CGFloat
  var balance: CGFloat { available - abs(imbalance) >= 616 ? imbalance : 0 }
  var width: CGFloat { available - abs(balance) }
  var split: Bool { width >= 616 }
  var gutter: CGFloat { split ? (width < 680 ? 12 : 20) : 0 }
  var margin: CGFloat { width < 680 ? 10 : 16 }
  var card: CGFloat { max(1, min(600, (width - 2 * margin - gutter) / (split ? 2 : 1))) }
  var content: CGFloat { split ? card * 2 + gutter : card }
}

struct Root: View {
  @EnvironmentObject var m: Store
  @Environment(\.scenePhase) var phase
  var body: some View {
    TabView(selection: $m.tab) {
      stack(0, path: $m.homePath).tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
      stack(1, path: $m.standingsPath).tabItem { Label("Standings", systemImage: "list.number") }.tag(1)
      section(2).tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
    }
    .onOpenURL { url in if let c = url.host?.uppercased(), colors[c] != nil { m.tab = 0; m.homePath = [c] } }
    .onAppear {
      if !prefs.bool(forKey: "scheduled") {
        m.submit("league.refresh", Date().addingTimeInterval(43200))
        prefs.set(true, forKey: "scheduled")
      }
    }
    .task(id: "\(phase)-\(m.visible)") {
      guard phase == .active else { return }
      m.s = Snapshot.read()
      let due = m.visible.filter { m.s.due($0) }
      if !due.isEmpty { await m.load(due, m.path.isEmpty) } else { await m.activities() }
      while !Task.isCancelled,
        let next = m.visible.flatMap({ m.s.list($0) }).filter({ !$0.live }).map(\.startTimeUTC)
          .min()
      {
        do { try await Task.sleep(for: .seconds(max(60, next.timeIntervalSinceNow + 1))) } catch {
          return
        }
        let started = m.visible.filter {
          m.s.list($0).contains { !$0.live && $0.startTimeUTC <= Date() }
        }
        if !started.isEmpty { await m.load(started, m.path.isEmpty) }
      }
    }
    .task(id: phase == .active ? m.live : []) {
      while !Task.isCancelled && phase == .active && !m.live.isEmpty {
        do { try await Task.sleep(for: .seconds(20)) } catch { return }
        await m.load([], false, m.live)
      }
    }
  }

  private struct SideSelection<Content: View>: View {
    let second: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private func options(vertical: Bool) -> some View {
      let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
      return stack { content() }
        .buttonStyle(.plain)
        .background(alignment: .topLeading) {
          Capsule()
            .fill(scheme == .dark ? Color.black.opacity(0.58) : Color.black.opacity(0.11))
            .frame(width: 44, height: 44)
            .offset(x: !vertical && second ? 44 : 0, y: vertical && second ? 44 : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.27), value: second)
            .allowsHitTesting(false)
        }
        .padding(2)
        .fixedSize()
    }

    var body: some View {
      if #available(iOS 27.1, *) {
        options(vertical: true)
          .glassEffect(.regular.interactive(), in: Capsule())
      } else if #available(iOS 26.0, *) {
        options(vertical: false)
          .glassEffect(.regular.interactive(), in: Capsule())
      } else {
        options(vertical: false).background(.thinMaterial, in: Capsule())
      }
    }
  }

  private let switchGlyph: CGFloat = 24

  private func standingsButton(_ league: Bool, _ title: String, _ symbol: String) -> some View {
    let selected = m.league == league
    return Button { m.league = league } label: {
      Image(systemName: selected ? symbol + ".fill" : symbol)
        .resizable().scaledToFit()
        .frame(width: switchGlyph, height: switchGlyph)
        .accessibilityLabel(title)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func stack(_ tab: Int, path: Binding<[String]>) -> some View {
    NavigationStack(path: path) {
      section(tab)
      .navigationDestination(for: String.self) { c in
        GeometryReader { geo in
          ScrollView {
            Card(c: c, w: max(1, min(600, geo.size.width - 20))).padding(.vertical).frame(
              maxWidth: .infinity)
          }
        }
        .background(Color(uiColor: .systemGroupedBackground)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if path.wrappedValue.count > 1 {
            Button {
              path.wrappedValue = []
              m.tab = 0
              m.homePath = []
            } label: {
              Label("Home", systemImage: "house").labelStyle(.titleAndIcon)
            }
          }
          Refresh()
        }
      }
    }
  }

  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var scale

  private func toolbarLogo(_ code: String) -> Image {
    let dark = scheme == .dark && ["TOR", "TBL"].contains(code)
    guard let asset = UIImage(named: code + (dark ? "_dark" : "_light")) else {
      return Image(systemName: "shield")
    }
    // Measure visible pixels so transparent SVG margins don't shrink the crest.
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let ratio = 48 / max(asset.size.width, asset.size.height)
    let size = CGSize(width: asset.size.width * ratio, height: asset.size.height * ratio)
    let icon = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      asset.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let cg = icon.cgImage,
          let mask = CGContext(data: nil, width: cg.width, height: cg.height,
                               bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
          let pixels = mask.data?.assumingMemoryBound(to: UInt8.self) else {
      return Image(uiImage: icon).renderingMode(.original)
    }
    mask.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    var bounds = CGRect.null
    for y in 0..<cg.height {
      for x in 0..<cg.width where pixels[y * mask.bytesPerRow + x * 4 + 3] > 0 {
        bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
      }
    }
    guard !bounds.isNull, let cropped = cg.cropping(to: bounds) else {
      return Image(uiImage: icon).renderingMode(.original)
    }
    return Image(uiImage: UIImage(cgImage: cropped, scale: scale, orientation: .up))
      .renderingMode(.original)
  }

  private func teamButton(_ index: Int) -> some View {
    let code = m.teams[index]
    let title = m.s.team(code)?.name ?? code
    return Button { m.slot = index } label: {
      toolbarLogo(code)
        .resizable().scaledToFit().frame(width: switchGlyph, height: switchGlyph)
        .opacity(m.slot == index ? 1 : 0.7)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .accessibilityLabel(title)
    .accessibilityAddTraits(m.slot == index ? .isSelected : [])
  }

  @ToolbarContentBuilder
  private func sideSwitcher<Content: View>(second: Bool, @ViewBuilder content: @escaping () -> Content) -> some ToolbarContent {
    if #available(iOS 27.1, *) {
      ToolbarItem(placement: .topBarTrailing) {
        SideSelection(second: second, content: content)
      }.sharedBackgroundVisibility(.hidden).axisBehavior(.verticalPreferred)
    } else if #available(iOS 26.0, *) {
      ToolbarItem(placement: .topBarTrailing) {
        SideSelection(second: second, content: content)
      }.sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .topBarTrailing) { SideSelection(second: second, content: content) }
    }
  }

  private func section(_ tab: Int) -> some View {
    GeometryReader { geo in
      let layout = ScoreLayout(available: geo.size.width,
                               imbalance: geo.safeAreaInsets.trailing - geo.safeAreaInsets.leading)
      section(tab, layout)
        .frame(width: layout.width)
        .padding(.leading, max(0, layout.balance))
        .padding(.trailing, max(0, -layout.balance))
        .toolbar {
          if tab == 0 {
            if !layout.split {
              sideSwitcher(second: m.slot == 1) {
                teamButton(0)
                teamButton(1)
              }
              if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
              }
            }
            ToolbarItem(placement: .topBarTrailing) {
              Refresh().labelStyle(.iconOnly)
            }
          } else if tab == 1 {
            sideSwitcher(second: m.league) {
              standingsButton(false, "Division", "square.grid.2x2")
              standingsButton(true, "League", "trophy")
            }
          }
        }
    }
  }

  private func section(_ tab: Int, _ layout: ScoreLayout) -> some View {
    ScrollView {
      if tab == 0 {
        VStack(spacing: 12) {
          HStack(alignment: .top, spacing: layout.gutter) {
            ForEach(0..<2, id: \.self) { i in
              if layout.split || m.slot == i {
                Card(c: m.teams[i], w: layout.card).id(m.teams[i])
              }
            }
          }
          Text("Updated " + (m.s.updated.map { fmt($0, "MMM d, h:mm a 'ET'") } ?? "never"))
            .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
        }.padding(.top, 12).frame(width: layout.content).frame(maxWidth: .infinity)
      } else if tab == 1 {
        Standings(layout: layout, league: m.league).id(m.league).padding(.top, 12)
      } else {
        VStack(alignment: .leading, spacing: 16) {
          Text("Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Text("My teams").font(.headline)
          let fields = layout.split
            ? AnyLayout(HStackLayout(spacing: layout.gutter))
            : AnyLayout(VStackLayout(spacing: 12))
          fields {
            ClubMenu(i: 0)
            Button {
              m.select(0, m.teams[1])
            } label: {
              Image(systemName: layout.split ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Swap primary and secondary teams")
            ClubMenu(i: 1)
          }
          Text("Changes save automatically and update Home and your widget. Choosing the other team swaps their positions.")
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Divider()
          DisclosureGroup("Widget diagnostics") {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
              VStack(alignment: .leading, spacing: 6) {
                Text(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) == nil ? "Shared storage unavailable" : "Shared storage available")
                ForEach(["Main preview", "Main started", "Main timeline", "Lite preview", "Lite timeline"], id: \.self) { key in
                  HStack {
                    Text(key)
                    Spacer()
                    Text(prefs.string(forKey: "widgetTest." + key) ?? "No record")
                  }
                }
                Button("Request widget refresh") { WidgetCenter.shared.reloadAllTimelines() }
              }.padding(.vertical, 8)
            }
          }.font(.caption).padding(.vertical)
        }.frame(width: min(820, layout.content), alignment: .leading).padding(.vertical, 20)
      }
    }.frame(maxWidth: .infinity)
      .background(Color(uiColor: .systemGroupedBackground))
  }
}
struct Refresh: View {
  @EnvironmentObject var m: Store
  @StateObject private var flag = Flag()
  var busy: Bool {
    get { flag.on }
    nonmutating set { flag.on = newValue }
  }
  var body: some View {
    Button {
      busy = true
      Task {
        await m.load(m.teams + m.path.suffix(1), true)
        busy = false
      }
    } label: {
      Label("Refresh", systemImage: "arrow.clockwise")
    }.disabled(busy)
  }
}
final class Flag: ObservableObject { @Published var on = false }
