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
  @Published var enabledSlots = prefs.array(forKey: "liveSlots") as? [Bool] ?? [true, true]
  @Published var activityMessage: String?
  var followed: [String] { teams.indices.compactMap { enabledSlots[$0] ? teams[$0] : nil } }
  var monitored: [String] { Array(Set(visible + followed)).sorted() }
  var live: [Int] { Set(monitored.flatMap { s.list($0).filter(\.live).map(\.id) }).sorted() }
  func select(_ i: Int, _ code: String) {
    if teams.contains(code) { if teams[i] != code { teams.reverse() } } else { teams[i] = code }
    prefs.set(teams, forKey: "teams")
    WidgetCenter.shared.reloadAllTimelines()
    Task { await activities(); await load([code]) }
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
  func setActivity(_ slot: Int, _ enabled: Bool) {
    enabledSlots[slot] = enabled
    prefs.set(enabledSlots, forKey: "liveSlots")
    Task { await activities() }
  }

  private var syncing = false
  private var needsSync = false
  func activities() async {
    needsSync = true
    guard !syncing else { return }
    syncing = true
    defer { syncing = false }
    repeat {
      needsSync = false
      await reconcile()
    } while needsSync
  }

  private func reconcile() async {
    let now = Date()
    let plan = s.activityPlan(followed, now: now)
    var retained = Set<Int>()
    activityMessage = nil
    for a in Activity<Match>.activities {
      let id = a.attributes.id
      guard a.activityState != .ended && a.activityState != .dismissed else { continue }
      let old = a.content.state
      if let g = s.games[id], g.done, followed.contains(old.code) {
        await a.end(content(g, old.code), dismissalPolicy: .after(now.addingTimeInterval(1800)))
        continue
      }
      guard let code = plan[id], let g = s.games[id], !retained.contains(id) else {
        await cancelActivity(a)
        continue
      }
      if #available(iOS 26, *), a.activityState == .pending {
        if !g.live && old.game.startTimeUTC == g.startTimeUTC && old.code == code
            && old.primary == (code == teams.first) {
          retained.insert(id)
          watch(a)
          continue
        }
        // A pending request's start date and alert are fixed at creation.
        if UIApplication.shared.applicationState != .active && g.live {
          await a.update(content(g, code))
          continue
        }
        await cancelActivity(a)
        continue
      }
      if !g.live && g.startTimeUTC > now {
        await cancelActivity(a)
        continue
      }
      retained.insert(id)
      watch(a)
      await a.update(content(g, code))
    }
    guard !needsSync, !followed.isEmpty, UIApplication.shared.applicationState == .active else { return }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      activityMessage = "Allow Live Activities for NY Leafs in iPhone Settings."
      return
    }
    let missing = plan.keys.compactMap { s.games[$0] }.sorted {
      if $0.live != $1.live { return $0.live }
      return $0.startTimeUTC < $1.startTimeUTC
    }
    for g in missing {
      guard let code = plan[g.id], !retained.contains(g.id),
            !prefs.bool(forKey: "dismiss\(g.id)") else { continue }
      let value = content(g, code)
      do {
        if g.live {
          watch(try Activity.request(attributes: Match(id: g.id), content: value, pushType: nil))
        } else if #available(iOS 26, *), g.startTimeUTC > Date() {
          let matchup = g.awayTeam.abbrev + " at " + g.homeTeam.abbrev
          let alert = AlertConfiguration(title: "\(matchup)", body: "Scheduled puck drop is now.", sound: .default)
          let activity = try Activity.request(attributes: Match(id: g.id), content: value,
            pushType: nil, style: .standard, alertConfiguration: alert, start: g.startTimeUTC)
          watch(activity)
        }
      } catch {
        activityMessage = "Couldn’t start or schedule \(code). \(error.localizedDescription)"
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
  private func cancelActivity(_ a: Activity<Match>) async {
    watched.remove(a.id)
    await a.end(nil, dismissalPolicy: .immediate)
  }
  private var watched = Set<String>()
  private func watch(_ a: Activity<Match>) {
    guard watched.insert(a.id).inserted else { return }
    Task {
      defer { watched.remove(a.id) }
      for await state in a.activityStateUpdates {
        if state == .ended { return }
        if state == .dismissed && watched.contains(a.id) {
          prefs.set(true, forKey: "dismiss\(a.attributes.id)")
          return
        }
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
    .task(id: "\(phase)-\(m.monitored)") {
      guard phase == .active else { return }
      m.s = Snapshot.read()
      m.schedule()
      await m.activities()
      let due = m.monitored.filter { m.s.due($0) }
      if !due.isEmpty { await m.load(due, m.path.isEmpty) }
      while !Task.isCancelled,
        let next = m.monitored.flatMap({ m.s.list($0) }).filter({ !$0.live }).map(\.startTimeUTC)
          .min()
      {
        do { try await Task.sleep(for: .seconds(max(60, next.timeIntervalSinceNow + 1))) } catch {
          return
        }
        let started = m.monitored.filter {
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
          Text("Live Activities").font(.headline)
          VStack(spacing: 10) {
            ForEach(0..<2, id: \.self) { i in
              if i == 1 { Divider() }
              Toggle(isOn: Binding(get: { m.enabledSlots[i] }, set: { m.setActivity(i, $0) })) {
                HStack {
                  Logo(code: m.teams[i], size: 36)
                  VStack(alignment: .leading) {
                    Text(i == 0 ? "Primary team" : "Secondary team").font(.caption).foregroundStyle(.secondary)
                    Text(m.s.team(m.teams[i])?.name ?? m.teams[i]).font(.subheadline.bold())
                  }
                }
              }
            }
          }.padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
          if #available(iOS 26, *) {
            Text("Opening NY Leafs schedules the next game for each enabled team. Your iPhone alerts you at scheduled puck drop. Open the app for fresh scores.")
              .font(.footnote).foregroundStyle(.secondary)
          } else {
            Text("Open NY Leafs during a game to start its Live Activity.").font(.footnote)
          }
          if let message = m.activityMessage { Text(message).font(.footnote).foregroundStyle(.orange) }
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
