//+------------------------------------------------------------------+
//| EquityGuard.mq5  v1.00                                            |
//| Stand-alone protection EA: run it on ANY chart of the same        |
//| account as the Guardian Plan (or any other EA, or manual trades). |
//|                                                                   |
//| What it adds to a no-stop-loss EA:                                |
//|  1. Per-position loss cap   (the missing stop loss)               |
//|  2. Optional max holding time                                     |
//|  3. Equity drawdown stop    (from the equity high-water mark)     |
//|  4. Daily loss stop and optional daily profit lock                |
//|  On a trigger it closes everything in scope, deletes pending      |
//|  orders and LOCKS: any position the other EA opens during the     |
//|  lock is closed immediately. After the lock the peak is           |
//|  re-baselined to the current equity.                              |
//|                                                                   |
//|  Limits: it cannot switch another EA off, it can only close what  |
//|  that EA opens (spread cost each time). Reaction time is one tick |
//|  or one second, whichever comes first; gaps can slip past a limit.|
//|  Equity includes everything on the account, so for a clean limit  |
//|  use a dedicated account or set InpMagic to the Guardian's magic. |
//+------------------------------------------------------------------+
#property copyright "Institutional-Scalper"
#property version   "1.03"
#property strict

#include <Trade\Trade.mqh>

input group "=== SCOPE ==="
input long   InpMagic            = 0;      // 0 = guard ALL positions; otherwise only this magic number
input string InpSymbol           = "";     // empty = all symbols

input group "=== PER-POSITION PROTECTION ==="
input double InpMaxPosLossPct    = 3.0;    // close a position when its floating loss >= x% of balance (0 = off)
input int    InpMaxHoldHours     = 0;      // close positions older than this many hours (0 = off)

input group "=== ACCOUNT EQUITY STOPS ==="
input double InpMaxDDPct         = 10.0;   // equity below its peak by x%  -> close all + lock (0 = off)
input double InpDailyLossPct     = 5.0;    // equity below day-start equity by x% -> close all + lock (0 = off)
input double InpDailyProfitPct   = 0.0;    // equity above day-start by x% -> close all + lock rest of day (0 = off)
input int    InpLockHours        = 24;     // lock length in hours (0 = until next server midnight)
input bool   InpDeletePending    = true;   // also delete pending orders on a trigger / while locked

input group "=== NEWS LOCK (live/demo only: the tester has no economic calendar) ==="
input bool   InpNewsLock         = false;  // close any in-scope position opened inside a news window (blocks new entries around big events)
input int    InpNewsBeforeMin    = 120;    // window starts this many minutes before the event
input int    InpNewsAfterMin     = 360;    // window ends this many minutes after the event
input string InpNewsKeywords     = "Interest Rate Decision;Nonfarm Payrolls;Powell;Jackson Hole";  // event-name substrings (high importance only)
input string InpNewsCurrencies   = "USD;GBP";

input group "=== TESTER SELF-TEST (only works in the Strategy Tester) ==="
input bool   InpTestMode         = false;  // opens a 0.01-lot BUY with no stop every InpTestEveryMin minutes so you can watch the guard act
input int    InpTestEveryMin     = 60;

input group "=== MISC ==="
input int    InpDeviationPoints  = 50;
input bool   InpAlert            = true;
input bool   InpPush             = false;
input bool   InpDashboard        = true;

CTrade   trade;
string   g_gvPeak, g_gvLock, g_gvDay, g_gvDayKey;
double   g_peak = 0, g_dayStart = 0;
datetime g_lockUntil = 0;
int      g_dayKey = 0;
datetime g_lastTest = 0;
datetime g_news[];
datetime g_newsLoad = 0;
bool     g_inNews = false;
datetime g_lastCheck = 0;
datetime g_lastSave = 0;
string   g_lastReason = "-";

//+------------------------------------------------------------------+
int DayKey(datetime t)
{
   MqlDateTime d; TimeToStruct(t, d);
   return d.year * 10000 + d.mon * 100 + d.day;
}

datetime NextMidnight(datetime t)
{
   MqlDateTime d; TimeToStruct(t, d);
   d.hour = 0; d.min = 0; d.sec = 0;
   return StructToTime(d) + 86400;
}

bool InScope()   // a position is currently selected
{
   if(InpMagic != 0 && PositionGetInteger(POSITION_MAGIC) != InpMagic) return false;
   if(InpSymbol != "" && PositionGetString(POSITION_SYMBOL) != InpSymbol) return false;
   return true;
}

//+------------------------------------------------------------------+
int OnInit()
{
   string acc = (string)AccountInfoInteger(ACCOUNT_LOGIN);
   g_gvPeak   = "EG_peak_" + acc;
   g_gvLock   = "EG_lock_" + acc;
   g_gvDay    = "EG_daystart_" + acc;
   g_gvDayKey = "EG_daykey_" + acc;

   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   g_peak      = GlobalVariableCheck(g_gvPeak) ? GlobalVariableGet(g_gvPeak) : eq;
   g_lockUntil = GlobalVariableCheck(g_gvLock) ? (datetime)(long)GlobalVariableGet(g_gvLock) : 0;
   g_dayStart  = GlobalVariableCheck(g_gvDay)  ? GlobalVariableGet(g_gvDay) : eq;
   g_dayKey    = GlobalVariableCheck(g_gvDayKey) ? (int)GlobalVariableGet(g_gvDayKey) : 0;
   if(g_peak < eq) g_peak = eq;

   trade.SetDeviationInPoints(InpDeviationPoints);
   EventSetTimer(1);
   trade.SetExpertMagicNumber((ulong)InpMagic);
   Print("EquityGuard started. Peak equity ", DoubleToString(g_peak, 2), "; lock: ", g_lockUntil > 0 ? "until " + TimeToString(g_lockUntil) : "none");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   Comment("");
}

void OnTick()  { Check(); }
void OnTimer() { Check(); }

//+------------------------------------------------------------------+
void Save()
{
   GlobalVariableSet(g_gvPeak, g_peak);
   GlobalVariableSet(g_gvLock, (double)(long)g_lockUntil);
   GlobalVariableSet(g_gvDay, g_dayStart);
   GlobalVariableSet(g_gvDayKey, (double)g_dayKey);
}

void Notify(string msg)
{
   Print("EquityGuard: ", msg);
   if(InpAlert) Alert("EquityGuard: ", msg);
   if(InpPush)  SendNotification("EquityGuard: " + msg);
}

int CloseAllInScope()
{
   int closed = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0 || !InScope()) continue;
      if(trade.PositionClose(tk)) closed++;
      else Print("EquityGuard: close failed #", tk, " ", trade.ResultRetcode(), " ", trade.ResultRetcodeDescription());
   }
   if(InpDeletePending)
   {
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong ot = OrderGetTicket(i);
         if(ot == 0) continue;
         if(InpMagic != 0 && OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
         if(InpSymbol != "" && OrderGetString(ORDER_SYMBOL) != InpSymbol) continue;
         trade.OrderDelete(ot);
      }
   }
   return closed;
}

bool AnyInScope()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk != 0 && InScope()) return true;
   }
   return false;
}

void Trigger(string reason)
{
   int n = CloseAllInScope();
   datetime now = TimeCurrent();
   g_lockUntil = (InpLockHours > 0) ? now + (datetime)InpLockHours * 3600 : NextMidnight(now);
   g_lastReason = reason;
   Save();
   Notify(reason + " - closed " + IntegerToString(n) + " position(s), locked until " + TimeToString(g_lockUntil));
}

//+------------------------------------------------------------------+
bool KeywordMatch(string name)
{
   string lo = name; StringToLower(lo);
   string parts[]; int n = StringSplit(InpNewsKeywords, ';', parts);
   for(int i = 0; i < n; i++)
   {
      string k = parts[i]; StringTrimLeft(k); StringTrimRight(k); StringToLower(k);
      if(k != "" && StringFind(lo, k) >= 0) return true;
   }
   return false;
}

void LoadNews()
{
   datetime now = TimeTradeServer();
   ArrayResize(g_news, 0);
   string cur[]; int nc = StringSplit(InpNewsCurrencies, ';', cur);
   for(int c = 0; c < nc; c++)
   {
      string cc = cur[c]; StringTrimLeft(cc); StringTrimRight(cc);
      if(cc == "") continue;
      MqlCalendarValue vals[];
      if(!CalendarValueHistory(vals, now - 86400, now + 3 * 86400, NULL, cc)) continue;
      for(int i = 0; i < ArraySize(vals); i++)
      {
         MqlCalendarEvent ev;
         if(!CalendarEventById(vals[i].event_id, ev)) continue;
         if(ev.importance != CALENDAR_IMPORTANCE_HIGH) continue;
         if(!KeywordMatch(ev.name)) continue;
         int m = ArraySize(g_news); ArrayResize(g_news, m + 1); g_news[m] = vals[i].time;
      }
   }
   g_newsLoad = now;
}

void NewsLock()
{
   g_inNews = false;
   if(!InpNewsLock || MQLInfoInteger(MQL_TESTER)) return;
   datetime now = TimeTradeServer();
   if(g_newsLoad == 0 || now - g_newsLoad >= 3600) LoadNews();
   datetime ws = 0;
   for(int i = 0; i < ArraySize(g_news); i++)
      if(now >= g_news[i] - (datetime)InpNewsBeforeMin * 60 && now <= g_news[i] + (datetime)InpNewsAfterMin * 60)
      { ws = g_news[i] - (datetime)InpNewsBeforeMin * 60; g_inNews = true; break; }
   if(!g_inNews) return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0 || !InScope()) continue;
      if((datetime)PositionGetInteger(POSITION_TIME) >= ws)
         if(trade.PositionClose(tk)) Print("EquityGuard: news lock closed new position #", tk);
   }
}

void SelfTest()
{
   if(!InpTestMode || !MQLInfoInteger(MQL_TESTER)) return;
   datetime now = TimeCurrent();
   if(now - g_lastTest < (datetime)InpTestEveryMin * 60) return;
   if(InpSymbol != "" && InpSymbol != _Symbol) return;
   if(AnyInScope() && g_lockUntil == 0) return;       // already holding a test position
   g_lastTest = now;
   if(trade.Buy(0.01, _Symbol)) Print("EquityGuard self-test: opened 0.01 BUY on ", _Symbol);
}

void Check()
{
   datetime now = TimeCurrent();
   if(now == g_lastCheck) return;                     // at most one full check per second (keeps the tester and the terminal fast)
   g_lastCheck = now;
   SelfTest();
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);

   // new server day -> day-start equity
   int dk = DayKey(now);
   if(dk != g_dayKey) { g_dayKey = dk; g_dayStart = eq; Save(); }

   // locked: keep everything flat
   if(g_lockUntil > 0)
   {
      if(now < g_lockUntil)
      {
         if(AnyInScope() || InpDeletePending) CloseAllInScope();
         if(InpDashboard) Dash(eq, true);
         return;
      }
      g_lockUntil = 0; g_peak = eq; g_dayStart = eq; Save();      // lock over: re-baseline
      Notify("lock ended, peak re-baselined to " + DoubleToString(eq, 2));
   }

   if(eq > g_peak) { g_peak = eq; if(now - g_lastSave >= 60) { Save(); g_lastSave = now; } }

   NewsLock();

   // per-position protection
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0 || !InScope()) continue;
      double pl = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(InpMaxPosLossPct > 0 && bal > 0 && pl <= -bal * InpMaxPosLossPct / 100.0)
      {
         if(trade.PositionClose(tk)) Notify("position #" + (string)tk + " closed at loss cap " + DoubleToString(pl, 2));
         continue;
      }
      if(InpMaxHoldHours > 0 && now - (datetime)PositionGetInteger(POSITION_TIME) >= (datetime)InpMaxHoldHours * 3600)
      {
         if(trade.PositionClose(tk)) Notify("position #" + (string)tk + " closed at max hold time");
      }
   }

   // account equity stops
   if(InpMaxDDPct > 0 && g_peak > 0 && eq <= g_peak * (1.0 - InpMaxDDPct / 100.0)) { Trigger("equity drawdown " + DoubleToString(InpMaxDDPct, 1) + "% from peak"); return; }
   if(InpDailyLossPct > 0 && g_dayStart > 0 && eq <= g_dayStart * (1.0 - InpDailyLossPct / 100.0)) { Trigger("daily loss limit " + DoubleToString(InpDailyLossPct, 1) + "%"); return; }
   if(InpDailyProfitPct > 0 && g_dayStart > 0 && eq >= g_dayStart * (1.0 + InpDailyProfitPct / 100.0)) { Trigger("daily profit lock +" + DoubleToString(InpDailyProfitPct, 1) + "%"); return; }

   if(InpDashboard) Dash(eq, false);
}

void Dash(double eq, bool locked)
{
   double dd = (g_peak > 0) ? 100.0 * (g_peak - eq) / g_peak : 0;
   double dpl = (g_dayStart > 0) ? 100.0 * (eq - g_dayStart) / g_dayStart : 0;
   Comment("EquityGuard v1.03   ", locked ? "** LOCKED until " + TimeToString(g_lockUntil) + " **" : "armed",
           "\nScope: magic ", InpMagic == 0 ? "ALL" : (string)InpMagic, "  symbol ", InpSymbol == "" ? "ALL" : InpSymbol,
           "\nEquity ", DoubleToString(eq, 2), "   peak ", DoubleToString(g_peak, 2), "   drawdown ", DoubleToString(dd, 1), "% / limit ", DoubleToString(InpMaxDDPct, 1), "%",
           "\nToday ", DoubleToString(dpl, 2), "% / limit -", DoubleToString(InpDailyLossPct, 1), "%",
           "\nPer-position loss cap ", DoubleToString(InpMaxPosLossPct, 1), "% of balance   max hold ", InpMaxHoldHours, "h",
           "\nNews lock: ", InpNewsLock ? (g_inNews ? "IN WINDOW" : "armed") : "off", "\nLast trigger: ", g_lastReason);
}
//+------------------------------------------------------------------+
