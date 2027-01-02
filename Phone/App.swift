import ActivityKit
import BackgroundTasks
import SwiftUI
import UIKit
import WidgetKit

enum HockeyPage: Hashable {
  case team(String)
  case season(String, results: Bool)

  var club: String {
    switch self {
    case .team(let code), .season(let code, _): return code
    }
  }
}

@MainActor final class Store: ObservableObject {
  @Published var s = Snapshot.read()
  @Published var teams = picks
  @Published var homePath = [HockeyPage]()
  @Published var standingsPath = [HockeyPage]()
  var path: [HockeyPage] {
    get { tab == 0 ? homePath : tab == 1 ? standingsPath : [] }
    set {
      if tab == 0 { homePath = newValue }
      if tab == 1 { standingsPath = newValue }
    }
  }
  @Published var tab = 0
  @Published var league = false
  @Published var slot = 0
  @Published var combined = false
  var visible: [String] {
    if let last = path.last { return [last.club] }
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

  @Published private(set) var restartErrors = [Int: String]()

  func canRestart(_ game: Game) -> Bool {
    game.live && followed.contains(where: { $0 == game.homeTeam.abbrev || $0 == game.awayTeam.abbrev })
      && prefs.bool(forKey: "dismiss\(game.id)")
  }

  func restartActivity(_ id: Int) {
    guard let game = s.games[id], canRestart(game),
          let code = s.activityPlan(followed, now: Date())[id] else { return }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      restartErrors[id] = "Allow Live Activities for NY Leafs in iPhone Settings."
      return
    }
    do {
      if let existing = Activity<Match>.activities.first(where: {
        $0.attributes.id == id && ($0.activityState == .active || $0.activityState == .stale)
      }) {
        watch(existing)
      } else {
        watch(try Activity.request(attributes: Match(id: id), content: content(game, code), pushType: nil))
      }
      prefs.removeObject(forKey: "dismiss\(id)")
      restartErrors[id] = nil
      Task { await load([], false, [id]) }
    } catch {
      restartErrors[id] = error.localizedDescription
    }
  }

  @Published private(set) var demoActivity: Activity<Match>?
  @Published private(set) var demoError: String?

  func restoreDemo() {
    demoActivity = Activity<Match>.activities.first {
      $0.attributes.id == Match.demoID && ($0.activityState == .active || $0.activityState == .stale)
    }
    if let demoActivity { watch(demoActivity) }
  }

  func toggleDemo() async {
    demoError = nil
    if let demoActivity {
      await demoActivity.end(nil, dismissalPolicy: .immediate)
      restoreDemo()
      return
    }
    restoreDemo()
    guard demoActivity == nil else { return }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      demoError = "Allow Live Activities for NY Leafs in iPhone Settings."
      return
    }
    let game = Game(id: Match.demoID, startTimeUTC: Date(),
                    homeTeam: Side(abbrev: teams[1], score: 4, sog: 26),
                    awayTeam: Side(abbrev: teams[0], score: 5, sog: 31),
                    gameState: "LIVE", periodDescriptor: Period(number: 3, periodType: "REG"),
                    clock: Clock(timeRemaining: "11:59", inIntermission: false),
                    awayStats: GameStats(hits: 18, blocks: 12, faceoffs: 54),
                    homeStats: GameStats(hits: 23, blocks: 9, faceoffs: 46))
    let state = Match.ContentState(game: game, code: teams[0], primary: true)
    do {
      let demo = try Activity.request(attributes: Match(id: Match.demoID),
                                      content: ActivityContent(state: state, staleDate: nil), pushType: nil)
      demoActivity = demo
      watch(demo)
    } catch {
      demoError = error.localizedDescription
    }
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
      if id == Match.demoID { continue }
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
        if a.attributes.id == Match.demoID {
          if state == .ended || state == .dismissed {
            if demoActivity?.id == a.id { demoActivity = nil }
            return
          }
          continue
        }
        if state == .ended { return }
        if state == .dismissed && watched.contains(a.id) {
          objectWillChange.send()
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
  let seam: CGRect?

  init(_ geo: GeometryProxy) {
    let size = geo.size
    available = size.width
    if #available(iOS 27.1, *), size.width >= 616,
       let region = geo.reservedRegions(kind: .division).first(where: {
         $0.isActive && $0.frame.height > $0.frame.width &&
           $0.frame.minX > 0 && $0.frame.maxX < size.width
       }) {
      seam = region.frame
      imbalance = 2 * region.frame.midX - size.width
    } else {
      seam = nil
      imbalance = geo.safeAreaInsets.trailing - geo.safeAreaInsets.leading
    }
  }

  var balance: CGFloat { seam != nil || available - abs(imbalance) >= 616 ? imbalance : 0 }
  var width: CGFloat { available - abs(balance) }
  var split: Bool { seam != nil || width >= 616 }
  var gutter: CGFloat {
    guard split else { return 0 }
    let standard: CGFloat = width < 680 ? 12 : 20
    // Keep the system fold center, adding just 4 points per side.
    return standard + 2 * foldInset
  }
  var margin: CGFloat { width < 680 ? 10 : 16 }
  // Borrow the fold clearance from the outer edges to keep card sizing stable.
  var foldInset: CGFloat { seam == nil ? 0 : 4 }
  var columnMargin: CGFloat { margin - foldInset }
  var card: CGFloat { max(1, min(600, (width - 2 * columnMargin - gutter) / (split ? 2 : 1))) }
  var content: CGFloat { split ? card * 2 + gutter : card }
}

private struct WinSettings: View {
  @EnvironmentObject var m: Store
  @AppStorage(WinSource.key, store: prefs) private var source = WinSource.polymarket
  private final class KeyForm: ObservableObject {
    @Published var key = ""
    @Published var saved = OddsKey.read() != nil
    @Published var failed = false
  }
  @StateObject private var form = KeyForm()

  var body: some View {
    Text("Win Chance").font(.headline)
    Picker("Live source", selection: $source) {
      Text("Polymarket").tag(WinSource.polymarket)
      Text("NY Leafs (Local)").tag(WinSource.local)
    }
    .pickerStyle(.segmented)
    .onChange(of: source) { _, _ in
      if !m.live.isEmpty { Task { await m.load([], false, m.live) } }
    }
    Text(source == .polymarket
         ? "Uses live market prices when available. NY Leafs takes over if prices are stale or unreliable. The demo always uses NY Leafs."
         : "NY Leafs calculates live chances from NHL game data.")
      .font(.footnote).foregroundStyle(.secondary)
    DisclosureGroup("Pregame odds") {
      VStack(alignment: .leading, spacing: 10) {
        Text("NHL partner odds are used when available. Add a key for The Odds API to cross-check once per game within 30 minutes of puck drop. Applies to both live sources.")
          .font(.footnote).foregroundStyle(.secondary)
        SecureField(form.saved ? "Replace saved API key" : "Optional API key", text: $form.key)
          .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
        HStack {
          Button("Save Key") { update(form.key.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .disabled(form.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          if form.saved {
            Spacer()
            Button("Remove Key", role: .destructive) { update("") }
          }
        }
        if form.failed { Text("Couldn’t update Keychain.").font(.footnote).foregroundStyle(.red) }
      }.padding(.top, 8)
    }
  }
  private func update(_ value: String) {
    form.failed = !OddsKey.save(value)
    if !form.failed {
      form.saved = !value.isEmpty
      form.key = ""
      Task { await m.load(m.teams) }
    }
  }
}

struct Root: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @EnvironmentObject var m: Store
  @Environment(\.scenePhase) var phase
  var body: some View {
    TabView(selection: $m.tab) {
      stack(0, path: $m.homePath).tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
      stack(1, path: $m.standingsPath).tabItem { Label("Standings", systemImage: "list.number") }.tag(1)
      section(2).tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
    }
    .onOpenURL { url in if let c = url.host?.uppercased(), colors[c] != nil { m.tab = 0; m.homePath = [.team(c)] } }
    .onAppear {
      if !prefs.bool(forKey: "scheduled") {
        m.submit("league.refresh", Date().addingTimeInterval(43200))
        prefs.set(true, forKey: "scheduled")
      }
    }
    .task(id: "\(phase)-\(m.monitored)") {
      guard phase == .active else { return }
      let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
      if let build, prefs.string(forKey: "widgetReloadBuild") != build {
        WidgetCenter.shared.reloadAllTimelines()
        prefs.set(build, forKey: "widgetReloadBuild")
      }
      m.restoreDemo()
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
    .task(id: "\(phase)-pregame-\(m.teams)") {
      guard phase == .active else { return }
      while !Task.isCancelled {
        let due = m.teams.filter { club in
          m.s.list(club).contains { !$0.live && $0.marketHomeAnchor == nil &&
            (0...1800).contains($0.startTimeUTC.timeIntervalSinceNow) }
        }
        if !due.isEmpty { await m.load(due) }
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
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
    let selection: Int
    var vertical = false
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
            .offset(x: vertical ? 0 : CGFloat(selection) * 44, y: vertical ? CGFloat(selection) * 44 : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.27), value: selection)
            .allowsHitTesting(false)
        }
        .padding(2)
        .fixedSize()
    }

    var body: some View {
      if #available(iOS 26.0, *) {
        options(vertical: vertical)
          .glassEffect(.regular.interactive(), in: Capsule())
      } else {
        options(vertical: false).background(.thinMaterial, in: Capsule())
      }
    }
  }

  private let switchGlyph: CGFloat = 24

  private func standingsButton(_ league: Bool, _ title: String, _ symbol: String) -> some View {
    let selected = m.league == league
    return Toggle(isOn: Binding(
      get: { m.league == league },
      set: { if $0 { m.league = league } }
    )) {
      Label(title, systemImage: selected ? symbol + ".fill" : symbol)
    }
    .toggleStyle(.button)
    .labelStyle(.iconOnly)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func stack(_ tab: Int, path: Binding<[HockeyPage]>) -> some View {
    NavigationStack(path: path) {
      section(tab)
      .navigationDestination(for: HockeyPage.self) { page in
        GeometryReader { geo in
          let width = max(1, min(600, geo.size.width - 20))
          switch page {
          case .team(let code):
            ScrollView {
              Card(c: code, w: width).padding(.vertical).frame(maxWidth: .infinity)
            }
          case .season(let code, let results):
            SeasonPage(c: code, w: width, done: results).frame(maxWidth: .infinity)
          }
        }
        .background(Color(uiColor: .systemGroupedBackground)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if path.wrappedValue.count > 1 {
            ToolbarItem(placement: .topBarTrailing) {
              Button {
                path.wrappedValue = []
                m.tab = 0
                m.homePath = []
              } label: {
                Label("Home", systemImage: "house").labelStyle(.titleAndIcon)
              }
            }
          }
          if case .team = page {
            if #available(iOS 26.0, *), path.wrappedValue.count > 1 {
              ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) { Refresh() }
          }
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
    let selected = !m.combined && m.slot == index
    return Button { m.combined = false; m.slot = index } label: {
      toolbarLogo(code)
        .resizable().scaledToFit().frame(width: switchGlyph, height: switchGlyph)
        .opacity(selected ? 1 : 0.7)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var standingsSwitcher: some ToolbarContent {
    ToolbarItemGroup(placement: .topBarTrailing) {
      standingsButton(false, "Division", "square.grid.2x2")
      standingsButton(true, "League", "trophy")
    }
  }

  @ToolbarContentBuilder
  private func sideSwitcher<Content: View>(selection: Int, split: Bool, @ViewBuilder content: @escaping () -> Content) -> some ToolbarContent {
    if #available(iOS 27.1, *), !split {
      ToolbarItem(placement: .topBarTrailing) {
        SideSelection(selection: selection, vertical: true, content: content)
      }.sharedBackgroundVisibility(.hidden).axisBehavior(.verticalPreferred)
    } else if #available(iOS 26.0, *) {
      ToolbarItem(placement: .topBarTrailing) {
        SideSelection(selection: selection, content: content)
      }.sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .topBarTrailing) { SideSelection(selection: selection, content: content) }
    }
  }

  private func section(_ tab: Int) -> some View {
    GeometryReader { geo in
      let layout = ScoreLayout(geo)
      section(tab, layout)
        .frame(width: layout.width)
        .padding(.leading, max(0, layout.balance))
        .padding(.trailing, max(0, -layout.balance))
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: layout.foldInset)
        .toolbar {
          if tab == 0 {
            if layout.split {
              ToolbarItem(placement: .topBarTrailing) {
                Button {
                  m.combined.toggle()
                } label: {
                  Label(m.combined ? "Team cards" : "Combined schedule",
                        systemImage: m.combined ? "rectangle.split.2x1" : "calendar")
                }
              }
            } else {
              sideSwitcher(selection: m.combined ? 0 : m.slot + 1, split: layout.split) {
                Button { m.combined = true } label: {
                  Image(systemName: "calendar")
                    .resizable().scaledToFit().frame(width: switchGlyph, height: switchGlyph)
                    .foregroundStyle(m.combined ? Color.accentColor : Color.primary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Combined schedule")
                .accessibilityAddTraits(m.combined ? .isSelected : [])
                teamButton(0)
                teamButton(1)
              }
            }
            if #available(iOS 26.0, *) {
              ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
              Refresh().labelStyle(.iconOnly)
            }
          } else if tab == 1 {
            if #available(iOS 27.1, *) {
              let vertical = !layout.split || geo.size.width > geo.size.height
              standingsSwitcher.axisBehavior(vertical ? .verticalPreferred : .horizontalOnly)
            } else {
              standingsSwitcher
            }
          }
        }
    }
  }

  private func section(_ tab: Int, _ layout: ScoreLayout) -> some View {
    ScrollView {
      if tab == 0 {
        VStack(spacing: 12) {
          if m.combined {
            VStack(spacing: 16) {
              Section {
                CombinedSchedule(width: min(layout.content, 600))
              } header: {
                PageTitle(title: "Combined Schedule")
              }
            }.frame(width: min(layout.content, 600)).padding(.top, 20)
          } else {
            HStack(alignment: .top, spacing: layout.gutter) {
              ForEach(0..<2, id: \.self) { i in
                if layout.split || m.slot == i {
                  Card(c: m.teams[i], w: layout.card).id(m.teams[i])
                }
              }
            }
          }
          Text("Updated " + (m.s.updated.map { fmt($0, "MMM d, h:mm a 'ET'") } ?? "never"))
            .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
            .frame(width: layout.card)
            .frame(maxWidth: .infinity, alignment: layout.split && !m.combined ? .leading : .center)
        }.padding(.top, m.combined ? 0 : 12).frame(width: layout.content).frame(maxWidth: .infinity)
      } else if tab == 1 {
        Standings(layout: layout, league: m.league).id(m.league).padding(.top, 12)
      } else {
        VStack(alignment: .leading, spacing: 16) {
          PageTitle(title: "Settings")
          Text("My teams").font(.headline)
          let gap: CGFloat = layout.content < 480 ? 6 : 12
          let fieldWidth = (min(820, layout.content) - 44) / 2 - gap
          HStack(spacing: gap) {
            ClubMenu(i: 0, width: fieldWidth)
            Button {
              m.select(0, m.teams[1])
            } label: {
              Image(systemName: "arrow.left.arrow.right")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Swap primary and secondary teams")
            ClubMenu(i: 1, width: fieldWidth)
          }
          Text("Changes save automatically and update Home and your widget. Choosing the other team swaps their positions.")
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Divider()
          WinSettings()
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
          Button {
            Task { await m.toggleDemo() }
          } label: {
            Label(m.demoActivity == nil ? "Start Demo Live Activity" : "End Demo Live Activity",
                  systemImage: m.demoActivity == nil ? "play.circle" : "stop.circle")
              .frame(maxWidth: .infinity, minHeight: 32)
          }
          .buttonStyle(.bordered)
          Text("Preview a sample score with your two teams. The demo clock stays at 11:59.")
            .font(.footnote).foregroundStyle(.secondary)
          if let error = m.demoError { Text(error).font(.footnote).foregroundStyle(.orange) }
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
        await m.load(m.teams + m.path.suffix(1).map(\.club), true)
        busy = false
      }
    } label: {
      Label("Refresh", systemImage: "arrow.clockwise")
    }.disabled(busy)
  }
}
final class Flag: ObservableObject { @Published var on = false }
