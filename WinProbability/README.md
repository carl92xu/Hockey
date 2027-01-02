# NHLProbability

Foundation-only Swift 5.9 library. Add this directory as a local Swift package and link NHLProbability, or copy both files from Sources/NHLProbability into your target. NY Leafs compiles those files directly in the app and extension. No UI or polling loop is included.

## Usage

Keep one Pregame instance in the host. Call before puck drop with NHL game ID, full English team names and the scheduled UTC Date. The last argument is optional when the partner board supplies the start. Supply it to allow an independent cross-check when that board lacks the game.

```swift
import Foundation
import NHLProbability

let markets = Pregame(Configuration()) // US, no external key, cross-check off

func opening(id: Int, home: String, away: String, start: Date) async -> Double? {
    let p = await markets.anchor(gameId: id, homeTeam: home, awayTeam: away, startTime: start)
    return p?.home
}

func probabilities(data: Data, savedHomeAnchor: Double?) throws -> Chances? {
    let feed = try JSONDecoder().decode(PlayFeed.self, from: data)
    guard let state = feed.state(homeAnchor: savedHomeAnchor) else { return nil }
    let home = liveWinProbability(state)
    return (home, 1 - home)
}
```

Save the opening pair once per game ID. Supply the complete NHL play-by-play response on each live refresh (e.g. every 20 seconds). The module rebuilds cumulative xG from that response so repeat calls cannot double count. While active, the app checks once a minute for followed games entering the pregame window. The app saves a market anchor if refreshed in the last 30 minutes before scheduled start. Otherwise it passes nil for zero logit offset. The new marketHomeAnchor cache key ignores legacy mixed-source anchors. It stores only the anchor and rounded result alongside game data. When feeds disagree on period or score, the app uses landing data with zero xG differential and available PP/empty-net indicators. Without odds the default opening home chance is about 52%. Settings > Win Chance selects Polymarket (default) or NY Leafs (Local). The demo always uses the local model. The optional pregame key is stored in the app’s device-only Keychain and is never needed for Polymarket.

Polymarket mode looks up a live moneyline by away and home abbreviations and Eastern game date through Gamma. Both team nicknames must match. The away probability uses the midpoint of the best CLOB bid and ask, rounded to 1–99%. The home percentage is its complement. Missing matches, unavailable books, quotes older than 90 seconds, and spreads over 10 cents fall back to NY Leafs. Different slug or nickname conventions can prevent a match. The graph uses up to 80 samples of CLOB price history since scheduled start plus the current quote. StandBy shows the source actually used.

## Opening probability

Pregame.pregameWinProbability(gameId:homeTeam:awayTeam:) is market-only and returns nil without usable odds. Pregame.anchor is a market-only alias. Both can take startTime. Neither method should be polled live.

* [NHL API](https://api-web.nhle.com/v1/partner-game/US/now) provides the two-way MONEY_LINE_2_WAY market. Try /partner-game/{country}/{gameId}/now then /partner-game/{country}/now filtered by gameId. The first route returned 404 during verification. Regional availability varies. Three-way and tie-no-bet prices are excluded.
* [The Odds API](https://the-odds-api.com/liveapi/guides/v4/) is optional. Use Configuration(apiKey: runtimeKey, country: "US", crossCheck: true). Only the host should own this request. A scheduled start or board time within the next 30 minutes is required. Make the call from a confirmed pregame state. A shared actor reserves the game ID in standard UserDefaults before sending, even on failure. This persists across launches within one app installation. Do not enable it separately in extensions or multiple processes. No key is stored by the module. Request /v4/sports/icehockey_nhl/odds with regions=us, markets=h2h, oddsFormat=american. Match both full names ignoring accents, punctuation and case, and require start times within one hour. Alternate names can fail to match.
* American lines use abs(L)/(abs(L)+100) for negative and 100/(100+L) for positive. Divide home implied probability by the sum of both. Average normalized bookmakers within the optional source, then give each available source equal weight. Away always gets the complement.

## Live model and provenance

GameState uses actual home/away scores and pulled flags. For an away evaluation set isHome false, supply the away anchor, and express manpower (skaters for minus against) and xG from the away perspective. The pure function converts to home coordinates and returns the requested side. Use the complement for the other team.

Let t be seconds left in regulation divided by 3600, d home goals minus away goals, m home skaters minus away skaters, and x cumulative home xG minus away xG. The home logit before anchoring is

```
0.016029 + 0.064732 sqrt(t)
+ d (-0.038417 + 0.717356 / sqrt(t + 120/3600))
+ 0.063117 m + 0.033968 homePull - 0.094155 awayPull + 0.06 x
```

The first constant is the home intercept. Both pull features are zero except for a trailing team with an empty net in the last 120 seconds of regulation. Use the current situation when supplied, otherwise the latest four-digit situationCode in the period (away goalie, away skaters, home skaters, home goalie). The latest event may lag a substitution. Intermissions count only remaining periods.

The home intercept, square-root clock, goal margin, goal/time interaction, skater and both pulled-goalie coefficients and 120-second regularizer are rounded from SportsDataverse's [released NHL model](https://github.com/sportsdataverse/sportsdataverse-py/blob/main/sportsdataverse/nhl/models/nhl_in_game_wp.json) and [fastRhockey feature definitions](https://github.com/sportsdataverse/fastRhockey/blob/main/R/hockey_game_story.R). See also [CMU's score/time analysis](https://www.stat.cmu.edu/cmsac/sure/2026/showcase/hockey_penguins/report.html) and [Asness and Brown on pulling the goalie](https://jfeiwell.com/assets/pdfs/hockey.pdf). The xG weight is an original heuristic, about one skater coefficient per expected goal. The two-minute gate, OT clock and constant offset differ from the released fit. These remain approximate. A historical refit underperformed on the following season. Supply a modified Coefficients value to replace them.

Only when odds are available, add logit(home anchor) minus (home intercept + square-root clock coefficient) to every logit, then apply sigmoid. This reproduces the opening anchor within the live 1% to 99% clamp. The constant home term cancels under anchoring. No pregame time weighting is used. OT uses its own remaining seconds divided by 3600 (five minutes regular season, 20 minutes per playoff OT). An OT lead is terminal. Regular season period 5 uses only the offset on a zero logit, ignoring attempts. Set playoffs true for continuous OT. A final winner gets 1 and loser 0. An inconsistent tied final returns 0.5.

## Shot table

Count goals, saved shots and missed shots once each, excluding shootouts, blocks and missing coordinates. Use distance in feet to the attacking goal (±89, 0), and absolute angle off the center line from that goal. Infer direction from homeTeamDefendingSide, falling back to the closest net.

| Feet | ≤30° | >30° to 60° | >60° |
|---|---:|---:|---:|
| <10 | .25 | .15 | .06 |
| 10 to <20 | .14 | .08 | .03 |
| 20 to <40 | .06 | .035 | .015 |
| ≥40 | .02 | .012 | .005 |

These are heuristic buckets inspired by fastRhockey's 20-foot, 30-degree danger area. They omit rebounds, rushes, shot type and goalie skill.

## Validation and replay

Run from this directory with Swift 5.9 or later.

```sh
swift test
swift run -c release Backtest < /tmp/nhl-plays.ndjson
```

Use [SportsDataverse fastRhockey](https://fastrhockey.sportsdataverse.org/reference/nhl_pbp_game_story.html) historical data ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). Credit SportsDataverse for the data and model. The following optional R preparation is outside the Swift package. Supply /tmp/anchors.csv with game_id,home_anchor from archived pregame lines known before each game. Use completed games with official results including shootouts. Anchor values are fractions, not percentages.

```r
library(fastRhockey)
p <- load_nhl_pbp_full(2025)
s <- load_nhl_schedules(2025)
s <- subset(s, !is.na(home_score) & !is.na(away_score) & home_score != away_score)
s$home_won <- as.integer(s$home_score > s$away_score)
d <- merge(p, unique(s[c("game_id","home_won")]), by="game_id")
d <- merge(d, read.csv("/tmp/anchors.csv"), by="game_id")
d <- d[order(d$game_id,d$event_idx),]
cols <- c("game_id","event_idx","period","period_time","home_score","away_score",
          "home_skaters","away_skaters","home_goalie_in","away_goalie_in",
          "event_type","event_team_type","x_fixed","y","home_won","home_anchor")
for (k in c("home_goalie_in","away_goalie_in")) d[[k]] <- as.integer(d[[k]])
out <- file("/tmp/nhl-plays.ndjson","w")
jsonlite::stream_out(d[cols],out,verbose=FALSE,digits=NA)
close(out)
```

Use one JSON object per play in increasing event_idx order per game, elapsed period_time as MM:SS, integer scores after the play, home_won as 0 or 1. Skaters, goalie-in flags and shot fields are optional. Missing strengths default to five each. Historical coordinates use the nearest net. Example input line

```json
{"game_id":2024020001,"event_idx":1,"period":1,"period_time":"00:00","home_score":0,"away_score":0,"home_won":1,"home_anchor":0.56}
```

The harness reports play-weighted mean natural-log loss and Brier score against actual outcomes. It ignores published probability labels to avoid scoring against another prediction. It skips explicit game endings and decisive OT goals. Unanchored passes nil for zero offset. Lower scores are better. Use held-out seasons and the same plays for both models. No historical accuracy or calibration improvement is claimed.

## Historical comparison

The app uses the published-model adaptation by default. A play-weighted binomial logistic regression fit all eight coefficients above against actual home wins on 444,928 states from 1,398 games in 2024–25. The 120-second regularizer and shot table stayed fixed. Use `coefficients: .refit2025` or pass `--refit-2025` to Backtest for this experimental fit.

Results on 436,120 states from 1,394 games in 2025–26, held out from fitting. Both seasons include playoffs. The replay excluded line changes, period endings, completed games, decisive overtime goals and shootout attempts. Calibration error is the play-weighted absolute gap between predictions and observed wins in ten equal-width bins. Plays within games are correlated.

| Model | Brier | Log loss | Calibration error |
| --- | ---: | ---: | ---: |
| Default without odds | 0.17655 | 0.51752 | 1.35% |
| Refit without odds | 0.17711 | 0.51837 | 2.80% |
| Former standings fallback | 0.19485 | 0.57819 | 6.50% |

A separate 200-game sample from 2024–25 used archived ESPN BET closing prices as a proxy for partner odds. Default Brier was 0.15831 with those odds and 0.16274 without. The game-bootstrap 95% interval for the difference included zero. Market improvement remains uncertain.
