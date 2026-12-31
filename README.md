# NYR & TOR Games

Open Hockey.xcodeproj in Xcode, choose Games and an iOS 17+ iPhone or iPad. There are no package dependencies. The generated project is included. project.yml is only for optional regeneration with XcodeGen.

## Signing
1. Select your Apple Developer team on Games and Scores. Replace com.carlxu.twoclubs with your unique identifier and keep the extension suffix .scores.
2. Set GROUP_ID at project level for both configurations to your registered App Group (default group.com.carlxu.twoclubs). Enable the same group under Signing & Capabilities on both targets. Both entitlements and Info.plists reference this setting. Enable Push Notifications for Games. These capabilities may require paid membership.
3. Run Games, allow Live Activities in Settings and add the medium or large widget after first launch. Tap an opponent to drill down, or the date/score area to visit NHL.com. A second team level exposes Home.

## Data and timing
The app stores a shared atomic snapshot and team choices. Bundled standings provide names and initial data offline. Dates are Eastern. The bundled shots file seeds ten recent games per default club. A dash means no shots data was available. Older finals without cached shots are not backfilled, to respect the restriction on historical landing calls. Only live games and transitions to final request detail. New teams without schedules need an initial scoped fetch. A page with no saved schedule shows an availability message until data arrives. Manual refresh includes the open team. A scheduled start still marked future is rechecked after a minute.

The league task requests a 12-hour interval. iOS chooses actual launch and execution times. A second task requests a wake near puck drop. On iOS 26 and later, opening NY Leafs schedules the next game per enabled team locally with an alert at scheduled puck drop. Both Settings switches default to on and follow the primary and secondary slots. A shared game has one activity. Older systems require opening the app during play. No push server is used. Foreground polling covers visible live games every 20 seconds, with background polling limited to granted execution time. The system can suspend updates at any time.

The widget draws a native team gradient and retains at most six games per entry. The next timeline reload is requested at the earliest start, estimated end (165 minutes after start), or Eastern day change. A reload at puck drop cannot discover live scores until the shared snapshot changes. The extension requests schedules and standings when data is missing, due or overdue. It requests another timeline in one minute during live games, or in 15 minutes for missing schedules or overdue starts. If the shared container is unavailable, team choices may revert to NYR and TOR. Check the signed App Group on both targets. WidgetKit can defer reloads. The optional small size was omitted. Official NHL logos are bundled in both variants, using the NHL standings asset paths where v2 was unavailable. Marks belong to their owners.

## Verification
Unsigned generic iOS device build passed. Live NHL responses were decoded for standings, a season schedule and a game landing. On a signed phone check selection swapping, navigation, widget updates, live intermission and final dismissal. Simulator services were unavailable during development.

