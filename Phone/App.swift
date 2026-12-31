import ActivityKit
import BackgroundTasks
import SwiftUI
import WidgetKit

@MainActor final class Store: ObservableObject {
  @Published var s = Snapshot.read()
  @Published var teams = picks
  @Published var path = [String]()
  @Published var tab = 0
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
struct Root: View {
  @EnvironmentObject var m: Store
  @Environment(\.scenePhase) var phase
  var body: some View {
    NavigationStack(path: $m.path) {
      VStack(spacing: 0) {
        Picker("", selection: $m.tab) {
          Text("Home").tag(0)
          Text("Standings").tag(1)
        }.pickerStyle(.segmented).padding()
        GeometryReader { geo in
          ScrollView {
            if m.tab == 0 {
              VStack {
                HStack {
                  Text("Updated " + (m.s.updated.map { fmt($0, "MMM d, h:mm a 'ET'") } ?? "never"))
                    .foregroundStyle(.secondary)
                  Spacer()
                  Refresh()
                }.font(.caption)
                let wide = geo.size.width >= 740
                let width = max(1, min(540, (geo.size.width - (wide ? 44 : 32)) / (wide ? 2 : 1)))
                HStack {
                  ForEach(0..<2, id: \.self) { i in
                    ClubMenu(i: i).frame(maxWidth: wide ? width : 264)
                  }
                }
                let layout =
                  wide ? AnyLayout(HStackLayout(alignment: .top)) : AnyLayout(VStackLayout())
                layout { ForEach(m.teams, id: \.self) { c in Card(c: c, w: width) } }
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
              }.frame(maxWidth: 1092).padding(.horizontal, 16).frame(maxWidth: .infinity)
            } else {
              Standings(width: geo.size.width)
            }
          }.background(Color(uiColor: .systemGroupedBackground))
        }
      }.navigationDestination(for: String.self) { c in
        GeometryReader { geo in
          ScrollView {
            Card(c: c, w: max(1, min(540, geo.size.width - 32))).padding(.vertical).frame(
              maxWidth: .infinity)
          }
        }
        .background(Color(uiColor: .systemGroupedBackground)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if m.path.count > 1 {
            Button {
              m.path = []
            } label: {
              Label("Home", systemImage: "house").labelStyle(.titleAndIcon)
            }
          }
          Refresh()
        }
      }
    }
    .onOpenURL { url in if let c = url.host?.uppercased(), colors[c] != nil { m.path = [c] } }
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
