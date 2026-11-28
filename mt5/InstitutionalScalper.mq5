//+------------------------------------------------------------------+
//| InstitutionalScalper.mq5                                          |
//| v1.00 - rule-based "analyst committee" scalper for MT5            |
//|                                                                   |
//| Merges:                                                           |
//|  * OHLCMTF Scalper : HTF high/low breakout momentum (analyst 2)   |
//|  * SniperGold SMC  : sweep -> CHoCH structure sequence (analyst 3)|
//|  * TradingAgents-style architecture, as deterministic rules:      |
//|      4 analysts vote -> bull vs bear score -> risk-gate VETO ->   |
//|      execution -> reflection (per-direction expectancy throttle)  |
//|                                                                   |
//| Design rules (learned from the supplied reports):                 |
//|  * ALWAYS a hard stop (SNIPING EA ran with no SL: 97% wins, but   |
//|    avg win 2.18 vs avg loss 16.05).                               |
//|  * NO martingale (Guardian Plan: PF 0.53, 55% equity DD).         |
//|  * Stop/target derived from structure + ATR, not 1% of price.     |
//|  * Lots from risk %, with a hard cap if min-lot overshoots risk.  |
//|  * Signals use CLOSED bars only (non-repaint), entry on next bar. |
//+------------------------------------------------------------------+
#property copyright "Institutional-Scalper"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

enum ENUM_LOT_MODE { LOT_RISK_PERCENT = 0, LOT_FIXED = 1 };

input group "=== IDENTITY ==="
input long   InpMagic            = 770011;
input string InpComment          = "InstScalper";

input group "=== TOP-DOWN TIMEFRAMES (trigger TF = chart TF, run on M5/M15) ==="
input ENUM_TIMEFRAMES InpTF_Mid  = PERIOD_H1;   // Mid TF: breakout reference + trend
input ENUM_TIMEFRAMES InpTF_Bias = PERIOD_H4;   // Bias TF: master direction
input int    InpEmaFast          = 21;
input int    InpEmaSlow          = 50;
input bool   InpRequireBiasAlign = true;        // veto trades against the Bias TF trend

input group "=== ANALYST WEIGHTS (sum = 100) ==="
input int    InpWTrend           = 30;          // trend: Bias TF 15 + Mid TF 15
input int    InpWBreakout        = 20;          // OHLCMTF: close beyond previous Mid-TF high/low
input int    InpWSweep           = 15;          // SMC: liquidity sweep
input int    InpWChoch           = 20;          // SMC: CHoCH after sweep
input int    InpWFlow            = 15;          // volume-weighted candle-delta proxy
input int    InpMinScore         = 65;          // min winning-side score
input int    InpMinGap           = 30;          // min (winner - loser) score gap
input bool   InpRequireSequence  = true;        // sweep AND CHoCH mandatory

input group "=== STRUCTURE (trigger TF) ==="
input int    InpPivotLen         = 3;           // pivot half-width
input int    InpLookback         = 150;         // bars scanned for resting liquidity
input int    InpSeqWindow        = 30;          // max bars since the sweep
input int    InpChochBars        = 8;           // bars before sweep that define the CHoCH level
input bool   InpUsePremiumDiscount = true;      // buy only in discount, sell only in premium
input int    InpPDBars           = 100;
input double InpPDTolerance      = 0.10;        // fraction of range allowed past midpoint
input int    InpFlowBars         = 10;
input double InpFlowThreshold    = 0.15;        // |delta proxy| needed to count

input group "=== STOP / TARGET ==="
input int    InpATRPeriod        = 14;
input double InpSLBufferATR      = 0.25;        // buffer beyond sweep extreme
input double InpMinSL_ATR        = 0.8;         // floor for stop distance
input double InpMaxSL_ATR        = 3.0;         // skip trade if structural stop is wider (anti-chase)
input double InpTP1_R            = 1.0;         // partial + break-even at this R
input double InpTP2_R            = 2.0;         // final target in R
input double InpPartialPct       = 50.0;        // % closed at TP1 (0 = no partial; 0.01-lot positions cannot be split)
input bool   InpBreakEvenAtTP1   = true;        // move SL to break-even at TP1 (A/B test this: it turned 6 of 18 trades into scratches)
input double InpBEOffsetPoints   = 0;           // extra points beyond entry+spread when moving to BE
input double InpTrailATR         = 0.0;         // ATR trail after TP1 (0 = off)

input group "=== POSITION SIZE ==="
input ENUM_LOT_MODE InpLotMode   = LOT_RISK_PERCENT;
input double InpRiskPercent      = 0.5;         // % of balance risked per trade
input double InpFixedLot         = 0.01;
input double InpHardRiskCapPct   = 2.0;         // if min lot risks more than this %, skip trade
input double InpMaxLots          = 1.0;
input double InpMarginUsePct     = 50.0;        // never use more than this % of free margin

input group "=== RISK GATE (veto, overrides every signal) ==="
input int    InpMaxSpreadPoints  = 0;           // absolute cap, 0 = off
input double InpMaxSpreadToSL    = 0.12;        // spread must be <= this fraction of stop distance
input int    InpStartHour        = 7;           // SERVER time, inclusive (set from your own hour stats!)
input int    InpEndHour          = 20;          // SERVER time, exclusive
input int    InpFridayLastHour   = 18;          // no new trades on Friday after this server hour
input int    InpMaxPositions     = 1;
input int    InpCooldownBars     = 6;           // bars between entries
input double InpDailyLossPct     = 3.0;         // stop trading for the day at -x% of balance
input int    InpMaxConsecLosses  = 3;
input int    InpPauseHours       = 4;           // pause after consecutive losses
input double InpMaxEquityDDPct   = 20.0;        // block entries if equity < peak by this %
input int    InpDDPauseHours     = 72;          // lock duration; peak is re-baselined afterwards

input group "=== REFLECTION (self-throttle) ==="
input bool   InpUseReflection    = true;
input int    InpReflectTrades    = 10;          // last N closed trades per direction
input int    InpReflectPauseHrs  = 6;           // pause that direction if rolling P/L < 0
input int    InpHistoryDays      = 60;

input group "=== MISC ==="
input int    InpDeviationPoints  = 30;
input bool   InpVerbose          = true;
input bool   InpDashboard        = true;

//--- state
CTrade   trade;
int      hEmaF_Bias = INVALID_HANDLE, hEmaS_Bias = INVALID_HANDLE;
int      hEmaF_Mid  = INVALID_HANDLE, hEmaS_Mid  = INVALID_HANDLE;
int      hATR       = INVALID_HANDLE;
datetime g_lastBar = 0;
datetime g_lastSweepTraded = 0;
datetime g_lastEntryBar = 0;
double   g_peakEquity = 0;
datetime g_ddLockUntil = 0;
string   g_status = "init";
//--- signal funnel (printed on deinit) - shows which filter is the bottleneck
int f_bars=0, f_alignBull=0, f_alignBear=0, f_seqBull=0, f_seqBear=0, f_score=0, f_seq=0, f_bias=0, f_pd=0, f_new=0, f_gate=0, f_exec=0;

struct Seq
{
   bool     sweep;
   bool     choch;
   int      sweepBar;
   datetime sweepTime;
   double   extreme;   // lowest low (bull) / highest high (bear) since the sweep
};

struct RecentPos
{
   ulong    id;
   double   pnl;
   datetime closeTime;
   int      dir;       // +1 long, -1 short
};

//+------------------------------------------------------------------+
int OnInit()
{
   if(InpWTrend + InpWBreakout + InpWSweep + InpWChoch + InpWFlow != 100)
      Print("WARNING: analyst weights do not sum to 100; thresholds assume 100.");

   hEmaF_Bias = iMA(_Symbol, InpTF_Bias, InpEmaFast, 0, MODE_EMA, PRICE_CLOSE);
   hEmaS_Bias = iMA(_Symbol, InpTF_Bias, InpEmaSlow, 0, MODE_EMA, PRICE_CLOSE);
   hEmaF_Mid  = iMA(_Symbol, InpTF_Mid,  InpEmaFast, 0, MODE_EMA, PRICE_CLOSE);
   hEmaS_Mid  = iMA(_Symbol, InpTF_Mid,  InpEmaSlow, 0, MODE_EMA, PRICE_CLOSE);
   hATR       = iATR(_Symbol, _Period, InpATRPeriod);
   if(hEmaF_Bias == INVALID_HANDLE || hEmaS_Bias == INVALID_HANDLE ||
      hEmaF_Mid  == INVALID_HANDLE || hEmaS_Mid  == INVALID_HANDLE || hATR == INVALID_HANDLE)
   {
      Print("Indicator handle creation failed");
      return INIT_FAILED;
   }
   if(InpTF_Mid <= _Period || InpTF_Bias <= InpTF_Mid)
      Print("WARNING: expected chart TF < Mid TF < Bias TF (e.g. M5 < H1 < H4).");

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(_Symbol);
   g_peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   IndicatorRelease(hEmaF_Bias); IndicatorRelease(hEmaS_Bias);
   IndicatorRelease(hEmaF_Mid);  IndicatorRelease(hEmaS_Mid);
   IndicatorRelease(hATR);
   Comment("");
   PrintFormat("FUNNEL bars=%d | HTF aligned up/down=%d/%d | sweep+CHoCH bull/bear=%d/%d | score ok=%d -> sequence ok=%d -> bias ok=%d -> P/D ok=%d -> fresh sweep=%d -> gate ok=%d -> executed=%d",
               f_bars, f_alignBull, f_alignBear, f_seqBull, f_seqBear, f_score, f_seq, f_bias, f_pd, f_new, f_gate, f_exec);
}

//+------------------------------------------------------------------+
void OnTick()
{
   ManagePositions();

   datetime t0 = iTime(_Symbol, _Period, 0);
   if(t0 == 0 || t0 == g_lastBar) return;
   g_lastBar = t0;
   OnNewBar();
}

//+------------------------------------------------------------------+
double Buf(int handle, int shift)
{
   double b[1];
   if(CopyBuffer(handle, 0, shift, 1, b) != 1) return EMPTY_VALUE;
   return b[0];
}

int TrendDir(int hF, int hS, ENUM_TIMEFRAMES tf)
{
   double f = Buf(hF, 1), s = Buf(hS, 1), c = iClose(_Symbol, tf, 1);
   if(f == EMPTY_VALUE || s == EMPTY_VALUE || c == 0) return 0;
   if(f > s && c > s) return 1;
   if(f < s && c < s) return -1;
   return 0;
}

bool IsPivotLow(const MqlRates &r[], int p, int L)
{
   for(int k = 1; k <= L; k++)
      if(r[p-k].low <= r[p].low || r[p+k].low <= r[p].low) return false;
   return true;
}
bool IsPivotHigh(const MqlRates &r[], int p, int L)
{
   for(int k = 1; k <= L; k++)
      if(r[p-k].high >= r[p].high || r[p+k].high >= r[p].high) return false;
   return true;
}

//--- sweep -> CHoCH detector on closed bars (index 1 = last closed). Mirrors the Pine script.
void DetectSeq(const MqlRates &r[], int n, int dir, Seq &o)
{
   o.sweep = false; o.choch = false; o.sweepBar = -1; o.sweepTime = 0; o.extreme = 0;
   int L = InpPivotLen;
   int maxP = MathMin(n - L - 2, InpSeqWindow + InpLookback);
   for(int s = 1; s <= InpSeqWindow; s++)
   {
      for(int p = s + L + 1; p <= maxP; p++)
      {
         if(dir > 0)
         {
            if(!IsPivotLow(r, p, L)) continue;
            double P = r[p].low;
            if(!(r[s].low < P && r[s].close > P)) continue;
            bool clean = true;
            for(int k = s + 1; k < p; k++) if(r[k].low < P) { clean = false; break; }
            if(!clean) continue;
            o.sweep = true; o.sweepBar = s; o.sweepTime = r[s].time;
            double ex = r[s].low;
            for(int k = 1; k < s; k++) ex = MathMin(ex, r[k].low);
            o.extreme = ex;
            double pre = r[s+1].high;
            for(int k = s + 1; k <= s + InpChochBars && k < n; k++) pre = MathMax(pre, r[k].high);
            for(int c = 1; c <= s; c++) if(r[c].close > pre) { o.choch = true; break; }
            return;
         }
         else
         {
            if(!IsPivotHigh(r, p, L)) continue;
            double P = r[p].high;
            if(!(r[s].high > P && r[s].close < P)) continue;
            bool clean = true;
            for(int k = s + 1; k < p; k++) if(r[k].high > P) { clean = false; break; }
            if(!clean) continue;
            o.sweep = true; o.sweepBar = s; o.sweepTime = r[s].time;
            double ex = r[s].high;
            for(int k = 1; k < s; k++) ex = MathMax(ex, r[k].high);
            o.extreme = ex;
            double pre = r[s+1].low;
            for(int k = s + 1; k <= s + InpChochBars && k < n; k++) pre = MathMin(pre, r[k].low);
            for(int c = 1; c <= s; c++) if(r[c].close < pre) { o.choch = true; break; }
            return;
         }
      }
   }
}

double FlowProxy(const MqlRates &r[])
{
   double num = 0, den = 0;
   for(int i = 1; i <= InpFlowBars; i++)
   {
      double rg = r[i].high - r[i].low;
      if(rg <= _Point) continue;
      double w = (double)r[i].tick_volume;
      num += w * ((r[i].close - r[i].open) / rg);
      den += w;
   }
   return den > 0 ? num / den : 0;
}

//+------------------------------------------------------------------+
//| Reflection / history helpers                                      |
//+------------------------------------------------------------------+
int LoadRecent(RecentPos &out[], int maxN)
{
   ArrayResize(out, 0);
   if(!HistorySelect(TimeCurrent() - (datetime)InpHistoryDays * 86400, TimeCurrent() + 3600)) return 0;
   int total = HistoryDealsTotal();
   int cnt = 0;
   for(int i = total - 1; i >= 0; i--)
   {
      ulong t = HistoryDealGetTicket(i);
      if(t == 0) continue;
      if(HistoryDealGetInteger(t, DEAL_MAGIC) != InpMagic) continue;
      if(HistoryDealGetString(t, DEAL_SYMBOL) != _Symbol) continue;
      long typ = HistoryDealGetInteger(t, DEAL_TYPE);
      if(typ != DEAL_TYPE_BUY && typ != DEAL_TYPE_SELL) continue;
      long ent = HistoryDealGetInteger(t, DEAL_ENTRY);
      ulong pid = (ulong)HistoryDealGetInteger(t, DEAL_POSITION_ID);
      double pnl = HistoryDealGetDouble(t, DEAL_PROFIT) + HistoryDealGetDouble(t, DEAL_COMMISSION)
                 + HistoryDealGetDouble(t, DEAL_SWAP)   + HistoryDealGetDouble(t, DEAL_FEE);
      int idx = -1;
      for(int k = 0; k < cnt; k++) if(out[k].id == pid) { idx = k; break; }
      if(idx < 0)
      {
         if(ent == DEAL_ENTRY_IN) continue;           // entry deal of an unseen/open position
         if(cnt >= maxN) continue;
         if(PositionSelectByTicket(pid)) continue;    // still open (partial close only)
         ArrayResize(out, cnt + 1);
         idx = cnt; cnt++;
         out[idx].id = pid; out[idx].pnl = 0;
         out[idx].closeTime = (datetime)HistoryDealGetInteger(t, DEAL_TIME);
         out[idx].dir = (typ == DEAL_TYPE_SELL) ? 1 : -1;   // a SELL deal closes a long
      }
      out[idx].pnl += pnl;
   }
   return cnt;
}

//--- returns "" when trading is allowed for this direction, else the veto reason
string RiskGate(int dir)
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(dt.hour < InpStartHour || dt.hour >= InpEndHour) return "session";
   if(dt.day_of_week == 5 && dt.hour >= InpFridayLastHour) return "friday cutoff";
   if(dt.day_of_week == 0 || dt.day_of_week == 6) return "weekend";

   long spr = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(InpMaxSpreadPoints > 0 && spr > InpMaxSpreadPoints) return "spread";

   int open = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol) open++;
   }
   if(open >= InpMaxPositions) return "max positions";

   if(g_lastEntryBar > 0)
   {
      int sh = iBarShift(_Symbol, _Period, g_lastEntryBar, false);
      if(sh >= 0 && sh < InpCooldownBars) return "cooldown";
   }

   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(g_ddLockUntil > 0)
   {
      if(TimeCurrent() < g_ddLockUntil) return "equity DD lock";
      g_peakEquity = eq; g_ddLockUntil = 0;          // re-baseline after the pause
   }
   if(eq > g_peakEquity) g_peakEquity = eq;
   if(g_peakEquity > 0 && eq < g_peakEquity * (1.0 - InpMaxEquityDDPct / 100.0))
   {
      g_ddLockUntil = TimeCurrent() + (datetime)InpDDPauseHours * 3600;
      return "equity DD limit";
   }

   RecentPos rp[];
   int n = LoadRecent(rp, MathMax(InpReflectTrades * 4, 40));
   datetime dayStart = iTime(_Symbol, PERIOD_D1, 0);
   double dayPnL = 0;
   for(int i = 0; i < n; i++) if(rp[i].closeTime >= dayStart) dayPnL += rp[i].pnl;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) == InpMagic && PositionGetString(POSITION_SYMBOL) == _Symbol)
         dayPnL += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(bal > 0 && dayPnL <= -bal * InpDailyLossPct / 100.0) return "daily loss limit";

   int consec = 0;
   for(int i = 0; i < n; i++) { if(rp[i].pnl < 0) consec++; else break; }
   if(InpMaxConsecLosses > 0 && consec >= InpMaxConsecLosses && n > 0 &&
      TimeCurrent() - rp[0].closeTime < (datetime)InpPauseHours * 3600) return "consecutive-loss pause";

   if(InpUseReflection)
   {
      double sum = 0; int c = 0; datetime last = 0;
      for(int i = 0; i < n && c < InpReflectTrades; i++)
      {
         if(rp[i].dir != dir) continue;
         sum += rp[i].pnl; c++;
         if(last == 0) last = rp[i].closeTime;
      }
      if(c >= InpReflectTrades && sum < 0 && TimeCurrent() - last < (datetime)InpReflectPauseHrs * 3600)
         return "reflection: negative expectancy " + (dir > 0 ? "long" : "short");
   }
   return "";
}

//+------------------------------------------------------------------+
//| Position size                                                     |
//+------------------------------------------------------------------+
double CalcLots(double slDist, int dir, double entry)
{
   double minV = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxV = MathMin(SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX), InpMaxLots);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double bal  = AccountInfoDouble(ACCOUNT_BALANCE);
   double lots;

   if(InpLotMode == LOT_FIXED) lots = InpFixedLot;
   else
   {
      double tv = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double ts = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tv <= 0 || ts <= 0) return 0;
      double lossPerLot = slDist / ts * tv;
      if(lossPerLot <= 0) return 0;
      lots = bal * InpRiskPercent / 100.0 / lossPerLot;
      if(step > 0) lots = MathFloor(lots / step) * step;
      if(lots < minV)
      {
         double riskAtMin = minV * lossPerLot;
         if(riskAtMin <= bal * InpHardRiskCapPct / 100.0) lots = minV;
         else
         {
            if(InpVerbose) PrintFormat("Skip: min lot %.2f risks %.2f (%.2f%%) > cap %.2f%%",
                                       minV, riskAtMin, 100.0 * riskAtMin / bal, InpHardRiskCapPct);
            return 0;
         }
      }
   }

   double mrg = 0;
   if(OrderCalcMargin(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, 1.0, entry, mrg) && mrg > 0)
   {
      double maxByMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE) * InpMarginUsePct / 100.0 / mrg;
      if(lots > maxByMargin) lots = maxByMargin;
   }
   lots = MathMin(lots, maxV);
   if(step > 0) lots = MathFloor(lots / step) * step;
   if(lots < minV) return 0;
   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
bool OpenTrade(int dir, double extreme, double atr, string tag)
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double entry = dir > 0 ? ask : bid;
   double spread = ask - bid;

   double slPrice = dir > 0 ? extreme - InpSLBufferATR * atr : extreme + InpSLBufferATR * atr;
   double slDist = MathAbs(entry - slPrice);
   if(slDist < InpMinSL_ATR * atr)
   {
      slDist = InpMinSL_ATR * atr;
      slPrice = dir > 0 ? entry - slDist : entry + slDist;
   }
   if(slDist > InpMaxSL_ATR * atr)
   {
      if(InpVerbose) PrintFormat("Skip: structural stop %.2f ATR > max %.2f (late entry)", slDist / atr, InpMaxSL_ATR);
      return false;
   }
   if(spread > InpMaxSpreadToSL * slDist)
   {
      if(InpVerbose) PrintFormat("Skip: spread %.5f > %.0f%% of stop %.5f", spread, InpMaxSpreadToSL * 100, slDist);
      return false;
   }
   double stopsLvl = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDist < stopsLvl + spread) { if(InpVerbose) Print("Skip: stop inside broker stop level"); return false; }

   double tpPrice = dir > 0 ? entry + slDist * InpTP2_R : entry - slDist * InpTP2_R;
   slPrice = NormalizeDouble(slPrice, _Digits);
   tpPrice = NormalizeDouble(tpPrice, _Digits);

   double lots = CalcLots(slDist, dir, entry);
   if(lots <= 0) return false;

   bool ok = (dir > 0) ? trade.Buy(lots, _Symbol, 0, slPrice, tpPrice, InpComment + " " + tag)
                       : trade.Sell(lots, _Symbol, 0, slPrice, tpPrice, InpComment + " " + tag);
   if(!ok) PrintFormat("Order failed: %d %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   else    PrintFormat("%s %.2f lots @ %.5f SL %.5f TP %.5f (%s)", dir > 0 ? "BUY" : "SELL", lots, entry, slPrice, tpPrice, tag);
   return ok;
}

//+------------------------------------------------------------------+
//| Committee evaluation on each new bar                              |
//+------------------------------------------------------------------+
void OnNewBar()
{
   MqlRates r[];
   ArraySetAsSeries(r, true);
   int need = InpLookback + InpSeqWindow + InpPivotLen * 2 + 20;
   int n = CopyRates(_Symbol, _Period, 0, need, r);
   if(n < need - 5) { g_status = "waiting for history"; return; }
   double atr = Buf(hATR, 1);
   if(atr == EMPTY_VALUE || atr <= 0) { g_status = "ATR not ready"; return; }

   //--- Analyst 1: trend (top-down)
   int tBias = TrendDir(hEmaF_Bias, hEmaS_Bias, InpTF_Bias);
   int tMid  = TrendDir(hEmaF_Mid,  hEmaS_Mid,  InpTF_Mid);

   //--- Analyst 2: OHLCMTF breakout of previous Mid-TF high/low (closed trigger bar)
   double midH = iHigh(_Symbol, InpTF_Mid, 1), midL = iLow(_Symbol, InpTF_Mid, 1);
   bool brkUp = (r[1].close > midH && r[1].high > r[2].high);
   bool brkDn = (r[1].close < midL && r[1].low  < r[2].low);

   //--- Analyst 3: SMC sequence
   Seq sb, ss;
   DetectSeq(r, n, +1, sb);
   DetectSeq(r, n, -1, ss);

   //--- Analyst 4: order-flow proxy
   double flow = FlowProxy(r);

   int bull = 0, bear = 0;
   int half = InpWTrend / 2;
   if(tBias > 0) bull += half; else if(tBias < 0) bear += half;
   if(tMid  > 0) bull += InpWTrend - half; else if(tMid < 0) bear += InpWTrend - half;
   if(brkUp) bull += InpWBreakout;
   if(brkDn) bear += InpWBreakout;
   if(sb.sweep) bull += InpWSweep;
   if(sb.sweep && sb.choch) bull += InpWChoch;
   if(ss.sweep) bear += InpWSweep;
   if(ss.sweep && ss.choch) bear += InpWChoch;
   if(flow >=  InpFlowThreshold) bull += InpWFlow;
   if(flow <= -InpFlowThreshold) bear += InpWFlow;

   //--- Premium / discount filter
   double hi = r[1].high, lo = r[1].low;
   for(int i = 1; i <= InpPDBars && i < n; i++) { hi = MathMax(hi, r[i].high); lo = MathMin(lo, r[i].low); }
   double mid = (hi + lo) / 2.0, rng = hi - lo;
   bool discountOK = (r[1].close <= mid + InpPDTolerance * rng);
   bool premiumOK  = (r[1].close >= mid - InpPDTolerance * rng);

   f_bars++;
   if(tBias > 0 && tMid > 0) f_alignBull++;
   if(tBias < 0 && tMid < 0) f_alignBear++;
   if(sb.sweep && sb.choch) f_seqBull++;
   if(ss.sweep && ss.choch) f_seqBear++;

   int dir = 0;
   if(bull >= InpMinScore && bull - bear >= InpMinGap) dir = 1;
   else if(bear >= InpMinScore && bear - bull >= InpMinGap) dir = -1;

   string why = "";
   if(dir == 0) why = "score below threshold/gap";
   else
   {
      Seq q = dir > 0 ? sb : ss;
      f_score++;
      if(InpRequireSequence && !(q.sweep && q.choch)) why = "sweep->CHoCH sequence missing";
      else if((f_seq++) < 0) why = "";
      else if(InpRequireBiasAlign && ((dir > 0 && tBias <= 0) || (dir < 0 && tBias >= 0))) why = "against Bias TF";
      else if((f_bias++) < 0) why = "";
      else if(InpUsePremiumDiscount && dir > 0 && !discountOK) why = "buy in premium";
      else if(InpUsePremiumDiscount && dir < 0 && !premiumOK)  why = "sell in discount";
      else if((f_pd++) < 0) why = "";
      else if(q.sweepTime == g_lastSweepTraded) why = "sweep already traded";
      else if((f_new++) < 0) why = "";
      else
      {
         string gate = RiskGate(dir);
         if(gate != "") why = "RISK GATE: " + gate;
         else
         {
            f_gate++;
            string tag = StringFormat("S%d/%d", bull, bear);
            if(OpenTrade(dir, q.extreme, atr, tag))
            {
               g_lastSweepTraded = q.sweepTime;
               g_lastEntryBar = r[0].time;
               f_exec++;
               why = "ENTERED";
            }
            else why = "execution skipped";
         }
      }
   }

   g_status = StringFormat("BULL %d | BEAR %d | flow %.2f | trend B:%d M:%d | %s", bull, bear, flow, tBias, tMid, why);
   if(InpVerbose && dir != 0) Print(g_status);
   if(InpDashboard)
      Comment("InstitutionalScalper v1.00\n", g_status,
              "\nSweep bull/bear: ", sb.sweep, "/", ss.sweep, "  CHoCH: ", sb.choch, "/", ss.choch,
              "\nBreakout up/down: ", brkUp, "/", brkDn,
              "\nATR: ", DoubleToString(atr, _Digits), "  Spread(pts): ", SymbolInfoInteger(_Symbol, SYMBOL_SPREAD));
}

ulong g_partialDone[];
bool PartialDone(ulong tk) { for(int i = 0; i < ArraySize(g_partialDone); i++) if(g_partialDone[i] == tk) return true; return false; }
void MarkPartialDone(ulong tk)
{
   int n = ArraySize(g_partialDone);
   if(n >= 200) { ArrayRemove(g_partialDone, 0, 100); n = ArraySize(g_partialDone); }
   ArrayResize(g_partialDone, n + 1); g_partialDone[n] = tk;
}

//+------------------------------------------------------------------+
//| TP1 partial + break-even, optional ATR trail                      |
//+------------------------------------------------------------------+
void ManagePositions()
{
   double minV = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double stopsLvl = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic || PositionGetString(POSITION_SYMBOL) != _Symbol) continue;

      bool   buy  = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   = PositionGetDouble(POSITION_SL);
      double tp   = PositionGetDouble(POSITION_TP);
      double vol  = PositionGetDouble(POSITION_VOLUME);
      double bid  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask  = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double px   = buy ? bid : ask;
      if(tp <= 0 || InpTP2_R <= 0) continue;
      double R = MathAbs(tp - open) / InpTP2_R;           // original 1R, robust after SL moves
      bool atBE = (sl > 0) && (buy ? sl >= open - _Point : sl <= open + _Point);
      double moved = buy ? px - open : open - px;

      if(!atBE && moved >= R * InpTP1_R && !PartialDone(tk))
      {
         MarkPartialDone(tk);   // act once per position even when break-even is disabled
         if(InpPartialPct > 0)
         {
            double pv = vol * InpPartialPct / 100.0;
            if(step > 0) pv = MathFloor(pv / step) * step;
            if(pv >= minV && vol - pv >= minV) trade.PositionClosePartial(tk, pv);
         }
         if(InpBreakEvenAtTP1)
         {
            double off = (ask - bid) + InpBEOffsetPoints * _Point;
            double ns = NormalizeDouble(buy ? open + off : open - off, _Digits);
            bool valid = buy ? (ns < bid - stopsLvl) : (ns > ask + stopsLvl);
            if(valid) trade.PositionModify(tk, ns, tp);
         }
         continue;
      }
      if(atBE && InpTrailATR > 0)
      {
         double atr = Buf(hATR, 1);
         if(atr == EMPTY_VALUE || atr <= 0) continue;
         double ns = NormalizeDouble(buy ? px - InpTrailATR * atr : px + InpTrailATR * atr, _Digits);
         bool better = buy ? (ns > sl + _Point && ns < bid - stopsLvl) : (ns < sl - _Point && ns > ask + stopsLvl);
         if(better) trade.PositionModify(tk, ns, tp);
      }
   }
}
//+------------------------------------------------------------------+
