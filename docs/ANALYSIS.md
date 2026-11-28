# What your data says, and how the design responds

## Account history (JustMarkets demo 2002197414, 398 positions, net +660.93, PF 1.33)
| Bucket | Trades | Net | Win % | Avg win | Avg loss | Read |
|---|---|---|---|---|---|---|
| XAUUSD manual (SL+TP set) | 203 | +527 | 40% | 29.13 | -15.02 | The only real edge: ~1.9R winners, 40% hit rate. |
| XAUUSD "SNIPING EA" | 75 | +127 | 97% | 2.18 | -16.05 | No stop on 74/75 trades, median hold 1 min. One -32 loss = 15 wins. Negative-skew; looks great until the tail arrives. |
| BTCUSD | 112 | -14 | 16% | 5.33 | -1.17 | Tight SL=TP scalps, 2 min hold: spread eats it. |
| EURUSD | 7 | +21 | 57% | | | Too small to judge. |

SNIPING EA by server hour: 15-16h = +46.6 (36 trades), 17h = -21.4 (10 trades). Small sample, but it shows hour-of-day matters; the EA exposes session hours as inputs.

## Strategy-tester runs
* **Guardian Plan (GBPUSD M5, martingale x2, no SL):** 76% win rate, PF 0.53, -101.55 on 300, equity DD 55.6%, largest loss -125.87 vs average win 0.99. Classic martingale: many tiny wins, one account-threatening loss. **Not carried forward.**
* **OHLCMTF Scalper (charts):** run 1 grows then swings violently; run 2 climbs 300 -> ~355 smoothly then drops to ~223 in the last few trades (the tail event). Both fit a high-win-rate / unbounded-loss profile.

## Bugs found in OHLCMTF_Scalper v8.0 (fixed in the new EA)
1. SL/TP are computed from the *previous bar's low/high* (`signal_price`) but the order is a market order at ask/bid, so the real stop/target distances are wrong (TP closer than intended; SL farther).
2. Stops are 1% of price: on gold ≈ $40 per 0.01 lot, ~13% of a $300 account per loss. Not scaled to volatility.
3. No magic-number/position cap: every new bar can stack another trade; the default H1/H4/D1 pair and the custom pair both fire.
4. Break-even moves SL to exact open with no spread/offset and runs on every tick without a magic filter.
5. No daily loss cap, spread filter, session filter or consecutive-loss stop.

## TradingAgents (TauricResearch)
The current repo README describes a research assistant (equity/macro/quant/risk specialist agents) that **does not place trades**; the bull/bear debate and trader code were not visible in what was readable here (the original design is arXiv 2412.20138, not read). So I borrowed the *architecture pattern*, as deterministic rules, not any code:
analysts vote -> bull vs bear score -> risk-manager veto -> execution -> reflection on past outcomes.

## Mapping
| TradingAgents idea | Implementation |
|---|---|
| Analyst team | Trend (H4/H1 EMA), Breakout (OHLCMTF HTF high/low), Structure (SniperGold sweep->CHoCH), Flow (volume-weighted candle delta) |
| Bull vs bear debate | Two scores 0-100; trade only if winner >= 65 and gap >= 30 |
| Risk manager veto | Session, spread/stop ratio, max positions, cooldown, daily loss %, consecutive-loss pause, equity-DD lock, margin cap |
| Reflection | Rolling P/L of last 10 trades per direction; negative -> that side paused 6h |
| Trader | Structure+ATR stop, 1R partial + BE, 2R target, risk-% sizing |

## Sizing on a small account
Gold, 0.01 lot ≈ $1 per $1 move. With M5 ATR ≈ $2-4 and stop 0.8-3 ATR, one 0.01-lot trade risks about $2-12. On $300 that is 0.7-4%. The EA aims for 0.5% but allows the 0.01 minimum only if it risks <= 2% (`InpHardRiskCapPct`), otherwise it skips. Expect many skips below ~$500; that is intended.

## Test protocol (do in order; do not skip to live)
1. Compile in MetaEditor (I could not compile MQL5 here; expect to fix typos). Pine: paste into the Pine editor.
2. Strategy Tester, XAUUSD, M5, "Every tick based on real ticks", 2026.01.01-now, deposit 300-1000, use the `.set`. Record trades, PF, max DD, % of trades skipped by the gate (Journal).
3. Out-of-sample: optimize ONLY `InpMinScore`, `InpTP2_R`, `InpStartHour/EndHour` on the first 60% of data; then run the untouched last 40%. If PF drops below ~1.1 or DD doubles, it is curve-fit.
4. Compare TradingView vs MT5 trade lists on the same days (they will differ slightly: pivot and data-feed differences).
5. Demo forward test >= 100 trades before any live money. Do not raise risk % until the demo equity curve survives a losing streak of 7 (your own history shows 7 consecutive losses = -282).

## Not done / known limits
* Not compiled or backtested: no MT5/TradingView available here and no tick data. Everything above is design + code, **unverified**.
* SniperGold's order blocks / FVG entry zones and EQH/EQL are *not* ported (entry is at market after CHoCH, with the sweep extreme as stop). Add as a v2 filter only if the v1 backtest supports it.
* No news filter (calendar not available in the tester); avoid high-impact news manually.

## First tester run (XAUUSD M5, 2026.01.01-11.10, $300, default `.set`)
Compiled and ran. Net +12.66 (+4.2%), PF 1.35, max equity DD 5.84%, **18 trades in 10 months**.
* 5 trades hit TP2 (~+9.4 each, +47.0), 6 were break-even scratches (+0.2..0.3), 7 hit SL (-5.15 avg, -36.05).
* **Sample is far too small to judge** (need >=100 trades). Z-score/Sharpe in this report are noise.
* Every winning-side score was exactly 65 = trend 30 + sweep 15 + CHoCH 20. The breakout (20) and flow (15) analysts never added points: a sweep+CHoCH reversal happens inside the H1 range, so it rarely coincides with a close beyond the previous H1 high. In this config the rule is effectively "HTF trend + sweep + CHoCH".
* 0.01 lot cannot be split, so "partial at TP1" did nothing; only the BE move happened, converting 1/3 of trades to scratches.
* Real risk was ~1.7% per loss (min-lot override, cap 2%), not the 0.5% input. On $300 that is the floor.
* Shorts 12 trades/75% win vs longs 6/33%: gold fell ~5200 -> ~4000 in the window; not significant.

v1.01 changes: `InpBreakEvenAtTP1` toggle (A/B), partial/BE acts once per position, and a **signal funnel** printed in the Journal on deinit (bars -> HTF aligned -> sweep+CHoCH -> score -> bias -> P/D -> fresh -> gate -> executed) so the binding filter is measured, not guessed.

## Offline simulation on 17 months of XAUUSD M5 (tools/sim.py, 2025-07-02 -> 2026-11-27)
Simulator reproduces 17/18 of the tester's entries and their outcomes, so structure results transfer. Constant spread 0.25, SL-first inside a bar, risk-% sizing (0.5%) so the 0.01-lot floor does not distort results.

* **Default v1.01 settings: ~190 trades, expectancy ~0R (PF ~1.0), last 40% slightly negative.** The +4% from the 18-trade tester run was noise.
* The 18-trade sample was small because of my own gates: stop > 3 ATR (544 skips) and min-lot risk > 2% of $300 (302 skips), not because signals are rare (sweep+CHoCH present on ~39% of bars).
* Bug fixed: the equity-DD lock never released (peak never reset). Now locks 72h then re-baselines.
* Sweep (48 combos: TP 1/1.5/2/3R x P/D on/off x bias on/off x hours 7-20/7-12/12-17; BE off). Fit on first 60%, checked on last 40%:
  * Best: **TP 3R, hours 12-17 server, P/D on, bias on**: train +0.44R (n=64), test +0.20R (n=40).
  * Least-fitted positive on both halves: TP 3R with default hours 7-20: +0.13R (n=120) / +0.07R (n=71).
  * Higher TP and the 12-17 window help on both halves; shorter TP (1-1.5R) is negative on test.
  * Caveats: 48 combos tested (selection bias), test n=40-71, constant spread, bar data. Treat as a hypothesis for forward testing, not an edge.
* Account size: 0.01 lot risks ~$4-6 per stop on gold; 0.5% risk needs ~$1000. On $300 the 2% cap skips wide-stop setups.

## Candidate run in the MT5 tester (v1.02, TP 3R, hours 12-17, BE off, $300)
5 trades, +32.75, PF 4.95 (3 TP, 2 SL). **The simulator reproduces all 5 entries and the P/L to within $0.02**, so the sim is verified against the tester twice.
* The tester's data ends ~2026-07-21 (40,107 M5 bars) although the CSV runs to 2026-11-27, so the tester never saw Aug-Nov. In the sim, Aug-Nov added 8 trades (2 wins, 6 losses): flat.
* 5 trades prove nothing. Larger picture (sim, full 17 months, 3R / 12-17 / BE off):
  * $1000 account, 0.01 lot floor, 2% cap: 101 trades, +$330, PF(R) 1.59; first 60% +0.48R/trade, last 40% +0.23R/trade.
  * 0.5%-risk model: 104 trades, avgR +0.35 (std. error ~0.19, i.e. ~1.8 sigma BEFORE correcting for the 48-combination search). Quarterly R: +19, +5, -2, +11, -3, +6 (most profit came in the first quarter).
  * Expect ~35% win rate, a 3R winner every ~3 trades, and long losing streaks. Not proven; forward test on demo.

## Why the tester stopped on 2026-07-27 (and the "gaps" in the middle)
* **Stop at the end:** the tester asked for 2026.01.01-2026.11.10 but reported **40,107 bars**. Counting the exported M5 CSV, exactly 40,107 bars lie between 2026-01-01 and 2026-07-27, so the tester's real-tick history ended on 2026-07-27 even though the chart/CSV had bars to 2026-11-27. Nothing in the EA stops trading there. Fix: request ticks/bars for the symbol again (Tools > Symbols > Bars/Ticks > Request), or test with "1 minute OHLC" modelling. After a history refresh the same test covered 2026.01.01-2026.11.27 (64,323 bars, 69.5M ticks).
* **Gaps in the middle (Mar 17 -> Apr 8, Jun 25 -> Jul 13):** replayed in the simulator, no risk gate (cooldown, loss pause, reflection, DD lock, daily loss) blocked anything. There were simply no setups: most bars produced no score, the rest were removed by premium/discount, H4-trend alignment or missing sweep+CHoCH. The EA trades in clusters during trends and idles otherwise (~1 trade/week).

## Full-period tester run (default inputs: TP 2R, hours 7-20, BE off, $1000, 2026-01-01 -> 2026-11-27)
113 trades, **+70.62 (+7%)**, PF 1.08, equity DD 13.96%, 39 wins (34.5%), avg win +24.12 / avg loss -11.76, **longest losing streak 11** (-97.10). Monthly P/L: +53, -57, +80, -30, -57, +87, -5, -58, -33, +53, +41. Jan-Jul 27: 73 trades +78.6; Jul 28-Nov: 40 trades -4.2.
* **The simulator matched this run: 113 trades, +70.5, PF 1.08.** (Third independent match.)
* So the default settings are close to break-even, as predicted. The edge, if any, lives in the candidate settings, which are not yet confirmed on the full period in the tester.
* Simulator prediction for 2026-01-01 -> 2026-11-27, $1000, 0.01 lot, BE off: candidate (TP 3R, hours 12-17) 61 trades, +$226, PF 1.45, 31% win rate; TP 3R only (hours 7-20) 107 trades, +$112, PF 1.12. The candidate uses settings chosen on the same data, so treat these as optimistic.

**Next:** run the candidate `.set` in the tester on the full 2026-01-01 -> 2026-11-27 period; if the report is near 61 trades / +$226 / PF ~1.45, the simulator and EA agree on the candidate too. Then forward-test on demo.

## Candidate settings, full-period tester run (TP 3R, hours 12-17, BE off, $1000, 2026-01-01 -> 2026-11-27)
**61 trades, +199.34 (+19.9%), PF 1.39, equity DD 10.76%**, 19 wins (31%), avg win +37.27 / avg loss -12.11, longest losing streak 8 (-111.81). Jan-Jul 27: 38 trades +177.5; Jul 28-Nov: 23 trades +25.0.
* The simulator predicted 61 trades, +$226, PF 1.45, 19 wins, and +$201 / +$25 for the two sub-periods. EA and simulator agree on both the default and the candidate settings (trade counts identical).
* Monthly P/L: +84, -62, -6, +3, +74, +62, +22, -20, -32, +20, +57. Two months below -30.
* Caveat unchanged: the candidate settings were chosen on this same data (48-combination search), so this is in-sample. Average ~+0.27R/trade with a standard error of ~0.24 (about 1.1 sigma). **Next real test = out-of-sample data**: export XAUUSD.m M5 history from before 2025-07-02 (History Center, Max bars in chart raised to 1,000,000) and run the candidate unchanged; do not re-tune on it.

## Real spreads (MT5 export with SPREAD column, symbol spec XAUUSD.m)
Symbol spec: 0.01 min lot, tick value $1 per 0.01 tick per lot (0.01 lot = $1 per $1 move), no stops/freeze level, floating spread. Exported spread averages 26.7 points ($0.27; median 26, p99 36, max 60), flat across hours except hour 0 (32.6).
* Simulator with the **real per-bar spreads** reproduces the tester within ~3%: default 113 trades / +72.9 / PF 1.08 (tester 113 / +70.62 / 1.08); candidate 61 trades / +202.9 / PF 1.40 (tester 61 / +199.34 / 1.39).
* Cost sensitivity: median candidate stop is ~$11.5, so spread is ~2-3% of risk per trade. Scaling spreads 1.5x-2x left the result essentially unchanged (differences are path noise, +-$15); at 3x (~$0.80) trades fell to 56 and PF to 1.16. The edge, if real, is not a spread artefact at normal costs but gets thin if spreads triple (news/rollover).
* The 2026-01-02 -> 2026-11-27 export contains no pre-2025-07 data: out-of-sample testing is still pending.

## Position-size reality check (candidate settings, 31% win rate, +3R / -1R)
Tester runs on the same 61 trades: $1000 @ 0.5% risk -> +199 (PF 1.39); $1000 @ 25% risk -> -872 (PF 0.81, ended ~$128); $100 @ 21% risk -> +29.57 but 92% equity drawdown. Simulator ($1000, lot-sized): 5% -> $1,532, 10% -> $1,567, 16.5% -> $626, 25% -> $152.
Expected log-growth per trade g(f) = p*ln(1+3f) + (1-p)*ln(1-f), p = 19/61: peaks near f ~ 8% (Kelly = p - q/3 = 0.08), is ~0 at f ~ 16.5%, and **negative above ~17%**. At >= 17% risk per trade the strategy loses money in expectation even if the in-sample edge is real, so high-risk settings are not "more profit with more risk"; they are ruin with a lucky-path exception. Sensible range for this edge, if it is real: 0.5-5% per trade.
* Two exports labelled "older" (`...mM58.csv`, `...mM5.9.csv`) were byte-identical to the original 100,000-bar file (2025-07-02 -> 2026-11-27). Out-of-sample testing is still pending.

## Out-of-sample test (2024-01-15 -> 2025-07-01, never used for tuning; candidate settings unchanged)
Data: broker M5 export 2024-01-02 -> 2026-11-27 (206,636 bars, overlap with earlier file identical). Pass bar fixed in advance: PF >= 1.2 over >= 60 trades and no quarter worse than -8% of the account.
| Settings | Window | Trades | Win % | avg R | PF (R) | net R | max DD @0.5% |
|---|---|---|---|---|---|---|---|
| Candidate (TP 3R, 12-17, BE off) | **out-of-sample** | 95 | 28% | +0.14 | **1.19** | +13 | 6.4% |
| Candidate | in-sample (2025-07 -> 2026-11) | 106 | 33% | +0.32 | 1.48 | +34 | 5.9% |
| Default (TP 2R, 7-20) | out-of-sample | 175 | 31% | -0.06 | 0.92 | -10 | 11.5% |
| TP 3R, 7-20 | out-of-sample | 166 | 23% | -0.06 | 0.92 | -10 | 12.3% |
* Candidate OOS quarters (% of account at 0.5% risk): +2.0, -3.0, -0.5, +2.5, +5.0, +0.5. No quarter worse than -3% (drawdown criterion met).
* **PF 1.191 misses the 1.2 bar by 0.009: borderline, strictly a fail.** Bootstrap of the OOS trades: PF 5/50/95% = 0.80 / 1.19 / 1.67; P(avg R > 0) = 78%; P(PF >= 1.2) = 44%. Std. error of avg R = 0.19 (0.7 sigma). All 201 trades: avg R +0.23, t = 1.8.
* Edge shrank from +0.32R (in-sample) to +0.14R (OOS) as expected for a tuned setting. Only the 12-17 server-hour window stayed positive OOS; the same 3R target over 7-20 and the default settings were negative OOS, so the hour filter does the work (possible NY-open effect, or luck).
* Money at stake: at 0.5% risk OOS = x1.06 (+6% in 17.5 months), in-sample x1.18; at 2% risk x1.22 / x1.83 with 24% / 22% drawdowns; at 5% risk x1.33 / x3.49 with 53% / 47% drawdowns.
* Verdict: weak, positive but not statistically distinguishable from zero. Estimated chance the edge is real ~45%. Not a basis for live money; demo forward test only.

## Optimisation round (2024-01-15 -> 2026-11-27, 206k M5 bars, split A = before 2025-07-02, B = after; judged on BOTH periods)
**Moving the stop further out does not help.** Grid of stop buffer {0.25, 0.5, 1.0 ATR} x min stop {0.8, 1.2, 1.6} x max stop {3, 5} x target {2R, 3R} (36 runs, hours 12-17):
* Stop buffer 0.25 beats 0.5 and 1.0 (PF A/B: 1.11/1.27 vs 1.09/1.09 vs 0.94/1.24 on grid average). Allowing stops up to 5 ATR gives more trades (276 vs 178) but lower quality on both periods (PF 0.94/1.09 vs 1.15/1.31). 3R beats 2R on both periods.
* **Raising the minimum stop from 0.8 to 1.2 ATR helps** (plateau: 1.2 and 1.6 behave the same): A PF 1.19 -> 1.32, B PF 1.48 -> 1.48, 204 trades. Tight stops were being taken out by noise. This is "v1.1".
**More trades by widening hours does not work.** (min stop 1.2; 12 runs of hours x premium/discount x H4-trend veto):
| Config | n A / PF A | n B / PF B | Total n | Net R |
|---|---|---|---|---|
| 12-17, P/D on, bias on (v1.1) | 98 / 1.32 | 106 / 1.48 | 204 | +56 |
| 12-17, P/D on, bias off | 111 / 1.32 | 118 / 1.32 | 229 | +51 |
| 12-17, P/D off, bias on | 135 / 1.09 | 152 / 1.38 | 287 | +49 |
| 11-18, P/D on, bias on | 128 / 1.00 | 126 / 1.25 | 254 | +22 |
| 10-19, P/D on, bias on | 148 / 1.07 | 147 / 1.08 | 295 | +17 |
Every extra hour dilutes the edge toward zero; the 12-17 window is where it lives. The only "free" extra trades come from dropping the H4-trend veto (+12% trades, same PF both periods, slightly lower avg R): the "balanced" variant. More trades without losing quality needs more markets, not looser filters.
**Risk ladder for v1.1 (all 204 trades, ~6 trades/month)**, if the measured edge is real: 0.5% -> 1.31x / 5.9% DD; 1% -> 1.69x / 11.4%; 2% -> 2.66x / 21.7%; 4% -> 5.43x / 39.3% (bootstrap P(DD >= 50%) 43%); 6% -> 8.65x / 53.4% (P 89%). Kelly ~9%. Caveat: 36+12 further combinations were tried on data that already informed the earlier choices, so treat all of this as optimistic; real expectation is lower.
Set files: `mt5/InstitutionalScalper_v11_{conservative,balanced_moretrades,aggressive}.set`.

## Does the logic transfer? GBPUSD and BTCUSD M5, 2024-01 -> 2026-11 (R-model, 0.5% risk; A = before 2025-07-02, B = after)
v1.1 settings unchanged (sweep->CHoCH, H4/H1 trend, TP 3R, min stop 1.2 ATR, hours 12-17 server) plus three hour windows per symbol (exploratory):
| Symbol | Config | n A / PF A | n B / PF B | Total n | Net R |
|---|---|---|---|---|---|
| GBPUSD | v1.1 (12-17) | 70 / 0.62 | 65 / 1.06 | 135 | -19 |
| GBPUSD | 7-12 | 76 / 0.86 | 54 / 0.86 | 130 | -14 |
| GBPUSD | 17-22 | 41 / 0.97 | 38 / 0.80 | 79 | -7 |
| GBPUSD | 0-24 | 183 / 0.81 | 144 / 0.86 | 327 | -43 |
| BTCUSD | v1.1 (12-17) | 101 / 0.79 | 121 / 0.82 | 222 | -34 |
| BTCUSD | 7-12 | 72 / 0.86 | 100 / 1.17 | 172 | +4 |
| BTCUSD | 17-22 | 103 / 0.86 | 117 / 1.62 | 220 | +36 |
| BTCUSD | 0-24 | 293 / 0.94 | 372 / 1.04 | 665 | -1 |
* **No transfer.** GBPUSD loses in every window. BTCUSD loses unchanged; its 17-22 window is positive only in period B (PF 0.86 then 1.62), i.e. fails the "both halves" test and looks like a regime, not an edge.
* Implication for gold: a structural SMC edge would usually show up at least weakly elsewhere. It does not, so the gold result is either a gold-specific session effect (12-17 server) or partly luck. Chance the gold edge is real revised from ~45% to ~35-40%.
* "More trades from more markets" is closed for these two instruments with this logic. Untested, plausibly closer to gold: XAGUSD, US30/NAS100.

## More markets: silver, US100, US30 and a synthetic control (v1.1 unchanged, plus 3 hour windows; A = before 2025-07-02, B = after)
| Symbol | Config | n A / PF A | n B / PF B | Total n | Net R |
|---|---|---|---|---|---|
| XAGUSD | v1.1 (12-17) | 4 / 0.00 | 67 / 1.37 | 71 | +17 |
| XAGUSD | 0-24 | 7 / 0.50 | 146 / 0.98 | 153 | -5 |
| US100 | v1.1 (12-17) | 97 / 1.28 | 93 / 0.72 | 190 | -2 |
| US100 | 0-24 | 222 / 0.89 | 231 / 0.79 | 453 | -57 |
| US30 | v1.1 (12-17) | 77 / 1.28 | 100 / 1.05 | 177 | +19 |
| US30 | 7-12 | 47 / 0.92 | 79 / 1.23 | 126 | +10 |
| US30 | 0-24 | 188 / 1.24 | 220 / 1.00 | 408 | +32 |
| Volatility 100 (random control) | v1.1 (12-17) | 44 / 0.67 | 90 / 1.09 | 134 | -6 |
| Volatility 100 | 0-24 | 129 / 0.76 | 332 / 0.97 | 461 | -33 |
* **Silver:** only 4 trades in period A because spread was >12% of the (small) stop in 2024; positive only in B. Not testable across both periods.
* **US100:** profitable in A, loses in B: no edge. **US30:** the only instrument positive in both halves, but weak (12-17: avg R +0.11, PF ~1.15 over 177 trades, std. error ~0.14) and it fails the PF > 1.15 in both halves bar.
* **Control:** on a synthetic random series the same logic gives PF 0.65-1.09 per half at 40-100 trades, so PF swings of +-0.3 are pure luck at these sample sizes. Gold's out-of-sample 1.19 is inside that noise band; its in-sample 1.48 is above the control's best.
* Across all non-gold markets tested (GBPUSD, BTCUSD, XAGUSD, US100, US30, control), v1.1 12-17 nets roughly -25R in total. No portfolio of markets is supported by this data. Chance the gold edge is real stays at ~35%.

## "Guardian without martingale" and a time-based quick-in/out search
**Guardian Plan, GBPUSD M1, $1000, 2026-01-01 -> 2026-11-10, martingale off (RSI 197, TP 191 pts, StopLoss=0):** 344 trades, +230 (+23%), 80% wins, PF 2.71, balance DD 2.7% but equity DD 11.5%. Average hold 25 h; 42 trades held > 1 day; longest ~weeks. The sharp drop at the end of the curve is two open trades force-closed at the test end (-17) after ~8 weeks with nothing closing. It is a no-stop fade: losers are held, not cut.
**Mechanism test (GBPUSD M5, RSI(14)<25/>75 fade, TP 19.1 pips, spread included, one position at a time, 2024-01 -> 2026-11):**
| Stop | Trades | Win % | Avg loss | Net pips | PF | Worst adverse excursion | Longest hold |
|---|---|---|---|---|---|---|---|
| none (20-day cap) | 258 | 93% | -230 pips | +442 | 1.11 | 631 pips | 20 d |
| 150 pips | 525 | 88% | -148 | -694 | 0.93 | 206 | 15 d |
| 80 pips | 829 | 80% | -80 | -329 | 0.97 | 140 | 7 d |
| 40 pips | 1201 | 66% | -40 | -1009 | 0.94 | 112 | 3 d |
| 20 pips | 1630 | 49% | -20 | -1398 | 0.92 | 112 | 1.7 d |
A 93% win rate and a smooth curve come from refusing to realise losses; any hard stop turns the same entries negative. The "edge" is short-volatility exposure with an unbounded tail, not an edge.
**Time-based search (`tools/timesim.py`, 126 configs):** opening-range breakout (6 start hours x 2 targets) and RSI range-fade (3 sessions x 2 thresholds), hard stop on every trade, spread included, on XAUUSD, XAGUSD, GBPUSD, US30, US100, BTCUSD and a synthetic random control (Volatility 100), split before/after 2025-07-02. **0 of 126 pass PF > 1.15 in both halves with >= 40 trades each.** Mean PF: ORB 0.83 / 0.90, FADE 0.66 / 0.76 (A / B). The random control produced PF 0.63-1.33 per half, the same range as the best "real" configs, so the top results are noise. Conclusion: no daily time-based edge in this data; gold v1.1 remains the only (weak, unproven) candidate.

## EquityGuard (`mt5/EquityGuard.mq5`) - protection layer for the Guardian Plan
The Guardian source is not in the repo, so the protection is a separate EA that runs on any chart of the same account: per-position loss cap (default 3% of balance, i.e. the missing stop loss), optional max hold time, equity drawdown stop from the high-water mark (10%), daily loss stop (5%) and optional daily profit lock; on a trigger it closes everything in scope, deletes pending orders and locks for 24 h (any position the Guardian opens during the lock is closed immediately), then re-baselines the peak. State survives restarts via global variables.
Emulation on GBPUSD (RSI fade, TP 19.1 pips, 2024-01 -> 2026-11, spread included): no guard 258 trades, +442 pips, worst trade -621 pips; **loss cap 300 pips, 20-day hold: +701 pips, PF 1.13, worst trade -300**; loss cap 500 pips: +601 pips, worst -500; loss cap 300 pips with a 72 h time stop: -623 pips (time stops cut winners that need days to revert); loss cap 150-200 pips: 0 to -779 pips. Takeaway: a generous loss cap (about 3% of balance at 0.01 lot) bounds the tail at little cost; tight stops or short time stops destroy the strategy, so `InpMaxHoldHours` defaults to off.
Not compiled or tested here (no MT5). Test: run the Guardian in the tester together with a live-chart EquityGuard is not possible (one EA per tester), so verify on a demo account by lowering the limits (e.g. loss cap 0.2%) and watching it close and lock.

## Guardian Plan parameter file (saved 2026.11.28)
MagicNumber 58175, InitialLot 0.01, MaxSpread 46, MaxSlippage 12, RSI_Period 197, BarsForCondition 26, TakeProfit 191, **StopLoss 0 (not optimised, but the EA has a StopLoss input)**, Upheaval false / MartingaleMultiplier 0, StartTime 4, EndTime 227, SecondsBeforeAfterCandleClose 291, avoid hours 12, 13, 15, 16. About 9 parameters were flagged for optimisation and several have implausible values (RSI period 197, EndTime 227 on a 0-23 clock, 291 s around candle close), the signature of a fit to one year (2026). Only the compiled `.ex5` is available, which cannot be edited or independently simulated; the EquityGuard layer is therefore the safe way to add limits, and the Guardian should be re-tested on 2024-2025 (data it was not fitted on) before any live use.

## EquityGuard tester check
Compiled and started correctly in the MT5 tester (`EquityGuard.ex5`, 38,673 bytes; "EquityGuard started. Peak equity 10000.00"). Alone it has nothing to guard, so v1.01 adds `InpTestMode` (tester only): it opens a 0.01 BUY with no stop every `InpTestEveryMin` minutes. Suggested check: GBPUSD, 2026-01-01 to 2026-02-01, deposit 1000, `InpTestMode=true`, `InpMaxPosLossPct=0.2`, `InpMaxDDPct=1`, `InpLockHours=24`; the Journal should show positions closed at the loss cap, then "equity drawdown ... closed ... locked until ...", then new test trades closed immediately during the lock. Note: the tester's GBPUSD.m M1 history begins 2025-01-02, so a Guardian out-of-sample test on M1 can only cover 2025 (not 2024).

## Guardian work plan (compiled `.ex5` only)
The Guardian cannot be edited or independently simulated (no source), and I will not decompile it. Work is therefore done through the tester: (1) out-of-sample 2025 run (tester M1 history begins 2025-01-02) vs the fitted 2026 run; (2) an optimisation over its own `StopLoss` input (0-10 in its .set, units unknown: read the S/L column of the Orders table for StopLoss=1 to infer them); (3) EquityGuard on top for the account-level limits. `mt5/EquityGuard_selftest.set` enables the self-test so the guard's closing and locking can be checked first.

## EquityGuard self-test result and v1.02
Self-test passed in the MT5 tester (v1.01): a 0.01 BUY opened on 2026-01-01 was closed by the guard at the loss cap ("position #2 closed at loss cap -20.00" = 0.2% of the 10,000 deposit used) and the self-test then reopened a new one. It looked slow only because the deposit was 10,000 (a 0.2% cap = 200 pips took two months of price to hit); with deposit 1000 and 0.05% the loss cap is 5 pips. v1.02 throttles the full check to once per second and saves global variables at most once a minute. New sets: `EquityGuard_selftest.set` (fast), `EquityGuard_conservative.set` and `EquityGuard_aggressive.set` (superseded by the replay section below: the first version had a per-position cap and wrong lot guidance).

## Replay of the Guardian's real trades against EquityGuard limits (`tools/guardreplay.py`)
All 344 positions of the 2026 GBPUSD tester run (report with $1000, 0.01 lot) were paired exactly (price and profit identify each close's open) and replayed on M5 bars with bar-close equity and intrabar worst price. Without a guard the replay gives +20.7% (report +23.0%; the 73.67 negative swap is included) and a 21.3% max equity drawdown (the report's 11.45% understates it: the tester samples equity coarsely). **The Guardian stacks positions: up to 31 open at once (late March) with 913 equity vs 1,142 balance.**
| Variant ($1000, 0.01 lot) | Final | Max equity DD |
|---|---|---|
| No guard | +20.7% | 21.3% |
| Cap on open positions: 20 / 10 / 6 / 4 | +9.3% / +2.8% / +1.0% / +0.3% | 9.4% / 2.2% / 2.2% / 13.1% |
| Per-position loss cap 2% + equity 8%, daily 3% | +14.3% | 6.0% (26 cap closes) |
| **Equity stops only: 8% drawdown, 3% daily, lock 24 h** | **+18.7%** | **6.4%** (2 daily stops) |
| Equity stops only, loose (25% / 10%) | +20.7% | 21.3% (never fires) |
* The profit depends on the stacking, so exposure caps and per-position caps remove most of it; the account-level equity stops keep almost all of it and cut the drawdown by two thirds. Profiles updated accordingly (per-position cap off).
* $300 account (same lots, ~3.3x the lot per dollar): unguarded +69% / 54.7% DD; aggressive profile (30% drawdown, 10% daily, 8 h lock, no position cap) +54.5% / 23.0%. $100 with 0.02 lot: the guard fires constantly and ends -15% (unguarded blows through zero in the replay).
* Caveats: one year, effectively one big stacking event, 2 stop triggers; after a lock the real Guardian would behave differently from the replay; bar-based. The Guardian is also 2026-fitted (see work plan). Validate on a demo account.

## Guardian rebuild attempt (from outputs only; no source) and the user's archive
* **The pasted MQL4 "source" is not the Guardian.** It is MQL4 (TimeHour, MarketInfo, 11-argument OrderSend) and cannot compile in MT5, where the Guardian runs. It allows one open position per magic, whereas the real EA held up to 31 at once. It ignores `BarsForCondition` and `SecondsBeforeAfterCandleClose`, uses different input names (`AvoidHourNN` vs `Hour_NN`) and enters at RSI < 30 / > 70, while the real entries sit at RSI(7) ~40 (buys) / ~58 (sells) on M5 and only 1% of bars ever reach RSI(28) < 30. It looks like a reconstruction from the parameter names.
* **What the 852 observed entries show (344 in the 2026 run, 508 in a 2025 run, GBPUSD, M5 bars):** short-term mean reversion without RSI extremes. Buys sit near the low of the last 6-26 M5 bars (position in range 0.23 for buys vs 0.76 for sells; AUC 0.17 in the 2026 run, 0.30 in the 2025 run), z-score(20) about -0.8 at buys and +0.6 at sells. No minimum gap between entries (gap 0 min), 45-47% of entries exactly on :00 seconds, and about 18-19% of entries use double the initial lot (0.01 -> 0.02, 0.04 -> 0.08) although `Upheaval=false`.
* **Parameters differ wildly between the user's runs** (RSI 197 / BarsForCondition 26 / TP 191 for 2026; RSI 154 / 7 / 209 / martingale multiplier 3.8 for 2025), each run optimised on its own period: curve-fitting signature.
* **2025 run (GBPUSD, $200, 0.04 lot, 2025-01-01 -> 2025-10-30):** 508 trades, +1,678.97, PF 3.18, **equity drawdown 55.7%, margin level 85.5%, largest loss -178.57 (89% of the deposit)**. The tail is the risk.
* **ToTheMoon 3.6** (compiled only) is a grid/recovery robot from the "UpHill" family (grid step, recovery mode, break-even, ATR, optional news filter; presets for AUDCAD on M5 with the author's own "20-45% projected drawdown"). Same caveats as any grid: stack-and-hold exposure with a fat left tail. No source in the archive.
* **To rebuild the Guardian properly** the tester's M1 data is needed (it trades on M1 with RSI(197)-scale lookbacks): GBPUSD.m M1 2025-01-01 -> 2026-11-10 export (~660k bars; raise Max bars in chart first). Estimated chance of matching > 80% of entries: ~35%.

## Guardian with default (unfitted) inputs, GBPUSD, 2024-01-01 -> 2026-11-27 (tester history effectively to 2026-07-27), $1000, 0.01 lot
Inputs: magic 12345, RSI 21, BarsForCondition 10, TP 96, SL 0, no martingale. **752 trades, net -492.10 (-49%), PF 0.53, 74% wins (avg win ~1.0 vs avg loss ~-5.6), equity DD 56.65%, largest loss -177.65, average hold 28 h, longest hold 144 days.** Losses cluster in 2024-07, 2024-11, 2025-02, 2025-07 (each -50 to -140 when a trend ran through the open stack). Together with the fitted runs (2025: +840% on $200 with 55.7% equity DD; 2026: +23% on $1000) this shows the Guardian's edge is specific to the parameter set fitted to a period; unfitted over 2.6 years it loses half the account. Chance the 2026-fitted set holds up forward: ~20%.

## CORRECTION (replay bug) and Guardian optimisation attempt (report .30: fitted .set on 2024-01-01 -> 2026-07-27)
**Bug found in `tools/guardreplay.py`:** a position that opened and closed inside the same M5 bar was never closed in the replay (closes were processed before opens), so it stayed open forever and its floating P/L drifted with the market. Fixed (opens first). With the fix the replay reproduces the tester: 2026 trades +23.0% (report +23.0%), 2024-2026 trades -14.0% (report -140.09). **These earlier statements in this file are VOID:** "the Guardian stacks up to 31 positions at once" (real maximum: **3**), the exposure-cap table, the claims that the conservative/aggressive equity-stop profiles kept ~90% of the profit (corrected below), and the per-position-cap profile numbers.
**Corrected EquityGuard results** (real trades, $1000, 0.01 lot): 2026 set unguarded +23.0% / 10.6% DD; 8%/3% stops +8.8% / 7.5%; 25%/10% never fire (+23.0%). 2024-2026 set unguarded -14.0% / 41.8% DD; 8%/3% -32.6% / 38.6%; 15%/5% -46.8% / 51.8%; 30%/10% -19.1% / 41.0%; 20% drawdown stop with 72 h lock -8.2% / 30.9% (one trigger); 40% stop -29.7% / 50.9%. Equity stops mostly **hurt** because they realise drawdowns that mean-revert; only a loose stop that fires once helped. Profiles revised accordingly (conservative = 20% drawdown / 72 h lock; aggressive = 50% hard floor).
**Where the Guardian loses (report .30, 334 trades, net -140.09):** three positions held 80-180 days against a trend explain everything (-147.3, -104.9, -52.8; net of the other 331 positions +165). **Swap is -214.7: without swap the 2.6 years would be +74.6.** By year: 2024 -199.8, 2025 -37.7, 2026 (fitted) +97.4.
**News check (calendar via Bigdata, UTC):** the worst position (short opened 2024-05-15 07:55 server) was opened ~7 h before US CPI (12:30 UTC, soft: 0.3 vs 0.4, retail sales 0.0 vs 0.4) and reached its worst point at Powell's Jackson Hole speech (2024-08-23 14:00 UTC); the second (longs opened 2024-10-04 20:39 server) were opened 5 h after the NFP beat (254K vs 140K). The third (2025-12-02 short) had no major release. Other worst-excursion points coincided with NFP (2024-03-08, 2025-01-10) and the Fed decision (2025-09-17).
**Rules tested on the real trades** (net incl. swap; A = 2024-25 entries, B = 2026): baseline -140.1 (A -237.4, B +97.3, DD 49.5%); no entries from 2 h before to 6 h after Fed/BoE decisions, NFP and Powell: **-23.8 (A -123.4, B +99.6, DD 26.0%)**, 34 of 334 entries removed, but the +116 improvement is almost entirely the two 2024-10-04 positions (-133 together, one event), so evidence is weak; 60 min / 120 min windows -155.2; flatten 30 min before events -399.6; hard stop per position 60-1200 pips -189 to -436 (worse at every level); time stops 1-30 days -183 to -314 (worse). Entry-hour and weekday tables are dominated by the same three positions (hour 7 and hour 20 losses), so no robust time-of-day filter exists beyond the Guardian's own avoided hours (12, 13, 15, 16). Daily data slots (08:55-09:45, 15:25-16:15) as an entry blackout changed nothing (-146.8).
EquityGuard v1.03 adds an experimental news lock (MT5 calendar, live/demo only, default off).

## Guardian, fitted .set on an M5 chart, 2026-01-01 -> 2026-11-26 (report .22; tester history now reaches November)
Inputs as the fitted 2026 set except EndTime 277 and magic 12345; **chart/tester period M5 (the earlier fitted runs were M1, so RSI 197 / 26 bars mean different things)**. $1000, 0.01 lot: 231 trades, **net +36.10 (+3.6%)**, PF 1.15, 82-83% wins, equity DD 11.04%, longest hold 67 days. Monthly closed P/L: Jan +7, Feb +6, Apr +15, May -9, Jun +58, Jul +31, Aug +34, Sep-Oct no closes, **Nov -107** (positions still open at the end were force-closed on 2026-11-26 at -106.8). So +143 realised Jan-Aug is mostly offset by ~-107 floating loss accumulated Sep-Nov: the strategy has gone ~3 months without realising profit. Compare the M1 run (+23% Jan-Jul 27): timeframe matters; run the Guardian on the chart timeframe it was fitted on.

## Guardian, fitted .set on M1, $100, 0.02 lot, 2026-01-01 -> 2026-11-26 (report .32)
344 trades, net **+257.31 (+257%)** (it was +461% on 2026-11-10: report .116), PF 1.55, equity DD 53% (67% relative), balance DD 43%. The -204 swing in 16 days is two LONG positions (0.04 and 0.02 lot at ~1.3499, opened 2026-09-14 23:01) that stayed underwater for 72 days and were force-closed at the end of the test (-178.6 and -89.6 incl. swap). Replay with EquityGuard rules on the same $100 / 0.02-lot trades: no guard +257% (max DD 62.6%); conservative profile (20% / 10% daily / 72 h) +102% (13 daily stops); 50% floor +78%; 30%/10%/8 h +84%; 40% stop +44%. At 20x the lot-per-dollar of $1000 / 0.01 lot the daily noise exceeds any sensible daily stop, so the profiles (designed for ~$1000 at 0.01 lot) are not usable on $100 at 0.02 lot.

## TradingView dashboard (`tradingview/InstitutionalScalper_Dashboard.pine`)
Pine v5 indicator that mirrors the EA v1.1 rules (4-analyst committee, premium/discount, sweep->CHoCH, session window in broker-server time via the Athens time zone, 1.2-3 ATR stop, 3R target) with: a status badge, bull/bear score bars with the 65-point / 30-point lead rule, a vote and plain-English meaning for every analyst, a risk-gate checklist, a "why no trade" line, the trade plan (entry, STOP LOSS, TP1, TP2, risk-to-reward, suggested lots and $ risk from your balance), entry/SL/TP lines and red/green risk-reward zones on the chart, a rule-stats panel in R, a how-to-read legend, tooltips on every row, and BUY/SELL/closed alerts. Profiles: Conservative (0.5%), Balanced (1%, H4 veto off), Aggressive (4%), Custom. Not compiled in TradingView from here; paste it into the Pine editor and report any error line. The stats panel excludes spread and slippage and uses the stop-first convention inside a bar.
