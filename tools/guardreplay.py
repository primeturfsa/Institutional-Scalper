#!/usr/bin/env python3
"""Replay the Guardian Plan's actual tester trades against EquityGuard-style limits on M5 bars.
Pairing: each report 'out' deal is matched to its 'in' deal from its price and profit; floating P/L is rebuilt from M5 bars.
Approximations: bar-close equity, intrabar worst price for the per-position cap, guard-closed positions skip their later P/L,
Guardian entries during a lock are skipped, swap pro-rated on forced closes. Not a substitute for a live demo test."""
import pickle, sys, numpy as np, pandas as pd
sys.path.insert(0, '/home/user/Institutional-Scalper/tools')
import sim

def replay(pos, bars, balance=1000.0, cap_pct=None, dd_pct=None, daily_pct=None, lock_h=24, lot_scale=1.0, max_pos=0):
    t = bars.t.values; h = bars.h.values; l = bars.l.values; c = bars.c.values; sp = bars.sp.values
    T = pd.to_datetime(t)
    p = sorted(pos, key=lambda x: x['t0'])
    t0i = np.searchsorted(t, np.array([np.datetime64(x['t0']) for x in p]))
    t1i = np.searchsorted(t, np.array([np.datetime64(x['t1']) for x in p]))
    opens = {}; closes = {}
    for k, (a, b) in enumerate(zip(t0i, t1i)): opens.setdefault(a, []).append(k); closes.setdefault(b, []).append(k)
    bal = balance; peak = bal; dayStart = bal; dayKey = None; lock_until = None
    openp = {}; skipped = set(); forced = set()
    stats = dict(cap=0, eq=0, daily=0, skipped=0); eqs = []
    for j in range(len(t)):
        now = T[j]
        dk = now.date()
        if dk != dayKey:
            dayKey = dk; dayStart = bal + sum(((c[j-1] if j else c[j]) - p[k]['px']) * p[k]['d'] * p[k]['vol'] * 1e5 * lot_scale for k in openp) if openp else bal
        if lock_until is not None and now >= lock_until:
            lock_until = None
            eq0 = bal + sum(((c[j] - p[k]['px']) if p[k]['d'] > 0 else (p[k]['px'] - c[j] - sp[j])) * p[k]['vol'] * 1e5 * lot_scale for k in openp)
            peak = eq0; dayStart = eq0
        for k in opens.get(j, []):   # opens first: a position can open and close inside the same bar
            if (lock_until is not None and now < lock_until) or (max_pos and len(openp) >= max_pos): skipped.add(k); stats['skipped'] += 1
            else: openp[k] = True
        for k in closes.get(j, []):
            if k in openp: bal += (p[k]['pnl'] + p[k]['swap']) * lot_scale; del openp[k]
        # per-position cap (intrabar worst)
        if cap_pct:
            for k in list(openp):
                x = p[k]; u = x['vol'] * 1e5 * lot_scale
                worst = (l[j] - x['px']) * u if x['d'] > 0 else (x['px'] - h[j] - sp[j]) * u
                if worst <= -bal * cap_pct / 100: bal += -bal * cap_pct / 100; del openp[k]; forced.add(k); stats['cap'] += 1
        eq = bal + sum(((c[j] - p[k]['px']) if p[k]['d'] > 0 else (p[k]['px'] - c[j] - sp[j])) * p[k]['vol'] * 1e5 * lot_scale for k in openp)
        eqs.append(eq)
        if lock_until is None:
            peak = max(peak, eq)
            trig = None
            if dd_pct and eq <= peak * (1 - dd_pct / 100): trig = 'eq'
            elif daily_pct and eq <= dayStart * (1 - daily_pct / 100): trig = 'daily'
            if trig:
                bal = eq; openp.clear(); lock_until = now + pd.Timedelta(hours=lock_h); stats[trig] += 1
    eqs = np.array(eqs); pk = np.maximum.accumulate(eqs)
    end_eq = eqs[-1]
    return dict(final=end_eq, ret=100 * (end_eq / balance - 1), maxdd=100 * ((pk - eqs) / pk).max(), **stats)

if __name__ == '__main__':
    pos = pickle.load(open('/tmp/claude-0/-home-user-Institutional-Scalper/10adbfa3-f552-5fe4-a197-76cfde13f24a/scratchpad/guardian_pos.pkl', 'rb'))
    d = sim.load_export('/root/.claude/uploads/10adbfa3-f552-5fe4-a197-76cfde13f24a/b54aa80e-GBPUSD.m_M5_202401020000_202611272355.csv', 0.00001)
    d = d[(d.t >= '2026-01-01') & (d.t <= '2026-11-10 00:00')].reset_index(drop=True)
    print('positions', len(pos), 'bars', len(d))
    def show(label, **kw):
        r = replay(pos, d, **kw)
        print(f"{label:46s} final ${r['final']:8.0f} ({r['ret']:+6.1f}%)  max equity DD {r['maxdd']:5.1f}%  cap-closes {r['cap']:3d}  eq-stops {r['eq']:2d}  daily-stops {r['daily']:2d}  skipped {r['skipped']:3d}")
    if len(sys.argv) > 1 and sys.argv[1] == 'exposure':
        print('--- exposure cap (max simultaneous positions) at $1000, 0.01 lot ---')
        show('no guard', balance=1000.0)
        for n in (20, 10, 6, 4):
            show(f'max {n} positions only', balance=1000.0, max_pos=n)
        for n in (10, 6):
            show(f'max {n} positions + equity stops (8%/3%)', balance=1000.0, max_pos=n, dd_pct=8.0, daily_pct=3.0, lock_h=24)
            show(f'max {n} positions + loose equity stops (25%/10%)', balance=1000.0, max_pos=n, dd_pct=25.0, daily_pct=10.0, lock_h=12)
        show('equity stops only (8%/3%)', balance=1000.0, dd_pct=8.0, daily_pct=3.0, lock_h=24)
        show('equity stops only (25%/10%)', balance=1000.0, dd_pct=25.0, daily_pct=10.0, lock_h=12)
        sys.exit()
    show('NO GUARD  $1000 (report: +23%, eq DD 11.45%)', balance=1000.0)
    show('NO GUARD  $100  lots x2 (report: +461%, DD 67%)', balance=100.0, lot_scale=2.0)
    show('CONSERVATIVE guard @ $2500', balance=2500.0, cap_pct=2.0, dd_pct=8.0, daily_pct=3.0, lock_h=24)
    show('NO GUARD  @ $2500', balance=2500.0)
    show('AGGRESSIVE   guard @ $800', balance=800.0, cap_pct=6.0, dd_pct=40.0, daily_pct=15.0, lock_h=4)
    show('NO GUARD  @ $800', balance=800.0)
    show('AGGRESSIVE guard @ $100 x2 lots', balance=100.0, lot_scale=2.0, cap_pct=6.0, dd_pct=40.0, daily_pct=15.0, lock_h=4)
    show('CONSERVATIVE guard @ $1000 (too-large lots)', balance=1000.0, cap_pct=2.0, dd_pct=8.0, daily_pct=3.0, lock_h=24)
