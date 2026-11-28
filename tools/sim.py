#!/usr/bin/env python3
"""Offline bar-level simulator mirroring mt5/InstitutionalScalper.mq5 (v1.01 logic).

Usage:  python3 -I tools/sim.py path/to/XAUUSD_M5.csv   (MT5 export: time,O,H,L,C,tickvol,spread)

Limits: M5 bars only (no ticks). If SL and TP are both inside one bar, SL is assumed first.
Break-even takes effect from the NEXT bar. Spread is a constant. This is an approximation of the
MT5 tester, good for finding structure/robustness, not for exact P/L.
"""
import io, sys, math
import numpy as np
import pandas as pd


def load(path):
    raw = open(path, 'rb').read()
    txt = raw.decode('utf-16' if raw[:2] in (b'\xff\xfe', b'\xfe\xff') else 'utf-8', 'ignore')
    df = pd.read_csv(io.StringIO(txt), header=None, names=['t', 'o', 'h', 'l', 'c', 'tv', 'sp'])
    df['t'] = pd.to_datetime(df['t'], format='%Y.%m.%d %H:%M')
    return df.reset_index(drop=True)


def load_export(path, point=0.01):
    """MT5 'Export Bars' tab-separated CSV with a SPREAD column (points). Returns df with column sp in USD."""
    d = pd.read_csv(path, sep='\t')
    d['t'] = pd.to_datetime(d['<DATE>'] + ' ' + d['<TIME>'], format='%Y.%m.%d %H:%M:%S')
    out = pd.DataFrame({'t': d['t'], 'o': d['<OPEN>'], 'h': d['<HIGH>'], 'l': d['<LOW>'], 'c': d['<CLOSE>'],
                        'tv': d['<TICKVOL>'], 'sp': d['<SPREAD>'] * point})
    return out.reset_index(drop=True)


def htf_trend(df, rule, ef=21, es=50):
    """Per M5 bar i: (trend dir, last closed HTF bar's high, low) valid at the open of bar i+1."""
    g = df.set_index('t').resample(rule, origin='start_day').agg(
        {'o': 'first', 'h': 'max', 'l': 'min', 'c': 'last'}).dropna()
    g['ef'] = g['c'].ewm(span=ef, adjust=False).mean()
    g['es'] = g['c'].ewm(span=es, adjust=False).mean()
    td = pd.Timedelta(rule)
    g['close_time'] = g.index + td
    tr = np.where((g.ef > g.es) & (g.c > g.es), 1, np.where((g.ef < g.es) & (g.c < g.es), -1, 0))
    # at evaluation time T = t[i+1], use last HTF bar with close_time <= T
    T = df['t'].shift(-1).fillna(df['t'].iloc[-1] + pd.Timedelta('5min'))
    idx = np.searchsorted(g['close_time'].values, T.values, side='right') - 1
    ok = idx >= 0
    idx = np.where(ok, idx, 0)
    return (np.where(ok, tr[idx], 0), np.where(ok, g['h'].values[idx], np.nan),
            np.where(ok, g['l'].values[idx], np.nan))


def run(df, P):
    n = len(df)
    t = df['t'].values
    o, h, l, c, tv = (df[k].values.astype(float) for k in ['o', 'h', 'l', 'c', 'tv'])
    L = P['pivot_len']
    tr_bias, _, _ = htf_trend(df, P['tf_bias'])
    tr_mid, midH, midL = htf_trend(df, P['tf_mid'])
    prev_c = np.r_[c[0], c[:-1]]
    trng = np.maximum.reduce([h - l, np.abs(h - prev_c), np.abs(l - prev_c)])
    atr = pd.Series(trng).rolling(P['atr_period']).mean().values  # MT5 iATR = SMA of TR

    # pivots and sweep events
    pl = np.zeros(n, bool); ph = np.zeros(n, bool)
    for q in range(L, n - L):
        if all(l[q] < l[q - k] and l[q] < l[q + k] for k in range(1, L + 1)): pl[q] = True
        if all(h[q] > h[q - k] and h[q] > h[q + k] for k in range(1, L + 1)): ph[q] = True
    ev_bull = {}; ev_bear = {}
    for q in np.where(pl)[0]:
        for j in range(q + 1, min(n, q + 200)):
            if l[j] < l[q]:
                if c[j] > l[q]: ev_bull.setdefault(j, []).append(q)
                break
    for q in np.where(ph)[0]:
        for j in range(q + 1, min(n, q + 200)):
            if h[j] > h[q]:
                if c[j] < h[q]: ev_bear.setdefault(j, []).append(q)
                break

    def seq(i, d):
        ev = ev_bull if d > 0 else ev_bear
        for s in range(1, P['seq_window'] + 1):
            j = i + 1 - s
            if j < 0: break
            for q in sorted(ev.get(j, []), reverse=True):
                if i + 1 - q > P['lookback'] + P['seq_window'] - 0: continue
                if d > 0:
                    ex = l[j:i + 1].min()
                    pre = h[max(0, j - P['choch_bars']):j].max()
                    ch = (c[j:i + 1] > pre).any()
                else:
                    ex = h[j:i + 1].max()
                    pre = l[max(0, j - P['choch_bars']):j].min()
                    ch = (c[j:i + 1] < pre).any()
                return True, ch, ex, t[j]
        return False, False, 0.0, None

    SPR = P['spread'] if hasattr(P['spread'], '__len__') else None
    spr = P['spread'] if SPR is None else 0.25
    trades = []
    pos = None
    last_sweep = None; last_entry_i = -10**9
    bal = P['balance']; peak = bal
    closed = []   # (close_time, dir, pnl_usd)
    lock_until = None
    funnel = dict(bars=0, score=0, seq=0, bias=0, pd=0, fresh=0, gate=0, exec=0, skip_sl=0, skip_cap=0, skip_spread=0)
    start = P['warmup']
    for i in range(start, n - 2):
        T = pd.Timestamp(t[i + 1])
        if SPR is not None: spr = float(SPR[i])
        # --- manage open position on bar i (index i is the bar that just closed)
        if pos is not None:
            d = pos['dir']; k = i
            # bar k is after entry bar; entry occurs at open of bar pos['i0'] = entry_i
            hi, lo = h[k], l[k]
            if d > 0: hit_sl = lo <= pos['sl']; hit_tp = hi >= pos['tp']
            else: hit_sl = hi + spr >= pos['sl']; hit_tp = lo + spr <= pos['tp']
            ex = None
            if hit_sl: ex = pos['sl']; why = 'sl' if not pos['be'] else 'be'
            elif hit_tp: ex = pos['tp']; why = 'tp'
            if ex is None and not pos['be'] and P['be_at_tp1']:
                reach = (hi >= pos['entry'] + pos['R'] * P['tp1_r']) if d > 0 else (lo + spr <= pos['entry'] - pos['R'] * P['tp1_r'])
                if reach:
                    pos['be'] = True
                    pos['sl'] = pos['entry'] + spr if d > 0 else pos['entry'] - spr
            if ex is not None:
                diff = (ex - pos['entry']) * d
                if P['sizing'] == 'lots': pnl = diff * pos['lots'] * 100
                else: pnl = (diff / pos['R']) * bal * P['risk_pct'] / 100 if P['risk_pct'] else diff * P['lot'] * 100
                trades.append(dict(t_entry=pos['t0'], t_exit=pd.Timestamp(t[k]), dir=d, entry=pos['entry'], sl0=pos['sl0'],
                                   R=pos['R'], exit=ex, r=diff / pos['R'], usd=pnl, why=why, score=pos['score']))
                closed.append((pd.Timestamp(t[k]), d, pnl)); bal += pnl; peak = max(peak, bal); pos = None
            if pos is not None and i >= pos['i0'] + 1000: pass
        # --- evaluate signals at close of bar i
        if np.isnan(atr[i]) or atr[i] <= 0: continue
        funnel['bars'] += 1
        a = atr[i]
        tb, tm = tr_bias[i], tr_mid[i]
        brk_up = c[i] > midH[i] and h[i] > h[i - 1]
        brk_dn = c[i] < midL[i] and l[i] < l[i - 1]
        sb = seq(i, 1); ss = seq(i, -1)
        rg = h[i - P['flow_bars'] + 1:i + 1] - l[i - P['flow_bars'] + 1:i + 1]
        w = tv[i - P['flow_bars'] + 1:i + 1]
        dl = np.where(rg > P['point'], (c[i - P['flow_bars'] + 1:i + 1] - o[i - P['flow_bars'] + 1:i + 1]) / np.maximum(rg, 1e-9), 0)
        flow = (w * dl).sum() / w.sum() if w.sum() > 0 else 0
        W = P['w']
        bull = bear = 0
        half = W['trend'] // 2
        if tb > 0: bull += half
        elif tb < 0: bear += half
        if tm > 0: bull += W['trend'] - half
        elif tm < 0: bear += W['trend'] - half
        if brk_up: bull += W['brk']
        if brk_dn: bear += W['brk']
        if sb[0]: bull += W['sweep']
        if sb[0] and sb[1]: bull += W['choch']
        if ss[0]: bear += W['sweep']
        if ss[0] and ss[1]: bear += W['choch']
        if flow >= P['flow_thr']: bull += W['flow']
        if flow <= -P['flow_thr']: bear += W['flow']
        hi_ = h[i - P['pd_bars'] + 1:i + 1].max(); lo_ = l[i - P['pd_bars'] + 1:i + 1].min()
        mid = (hi_ + lo_) / 2; rngp = hi_ - lo_
        disc_ok = c[i] <= mid + P['pd_tol'] * rngp
        prem_ok = c[i] >= mid - P['pd_tol'] * rngp
        d = 0
        if bull >= P['min_score'] and bull - bear >= P['min_gap']: d = 1
        elif bear >= P['min_score'] and bear - bull >= P['min_gap']: d = -1
        if d == 0: continue
        q = sb if d > 0 else ss
        funnel['score'] += 1
        if P['require_seq'] and not (q[0] and q[1]): continue
        funnel['seq'] += 1
        if P['require_bias'] and ((d > 0 and tb <= 0) or (d < 0 and tb >= 0)): continue
        funnel['bias'] += 1
        if P['use_pd'] and ((d > 0 and not disc_ok) or (d < 0 and not prem_ok)): continue
        funnel['pd'] += 1
        if q[3] is not None and last_sweep is not None and q[3] == last_sweep: continue
        funnel['fresh'] += 1
        # --- risk gate
        if pos is not None: continue
        if T.hour < P['start_h'] or T.hour >= P['end_h']: continue
        if not P['weekend_ok'] and T.dayofweek == 4 and T.hour >= P['fri_h']: continue
        if not P['weekend_ok'] and T.dayofweek >= 5: continue
        if (i + 1) - last_entry_i < P['cooldown']: continue
        if lock_until is not None:
            if T < lock_until: continue
            peak = bal; lock_until = None          # re-baseline after the pause
        if bal < peak * (1 - P['max_dd'] / 100):
            lock_until = T + pd.Timedelta(hours=P['dd_pause_h']); continue
        day0 = T.normalize()
        day_pnl = sum(p for ct, _, p in closed if ct >= day0)
        if day_pnl <= -bal * P['daily_loss'] / 100: continue
        consec = 0
        for ct, _, p in reversed(closed):
            if p < 0: consec += 1
            else: break
        if P['max_consec'] > 0 and consec >= P['max_consec'] and closed and (T - closed[-1][0]) < pd.Timedelta(hours=P['pause_h']): continue
        if P['reflect']:
            same = [(ct, p) for ct, dd, p in closed if dd == d][-P['reflect_n']:]
            if len(same) >= P['reflect_n'] and sum(p for _, p in same) < 0 and (T - same[-1][0]) < pd.Timedelta(hours=P['reflect_pause']): continue
        funnel['gate'] += 1
        # --- execution at open of bar i+1
        if SPR is not None: spr = float(SPR[i + 1])
        entry = o[i + 1] + (spr if d > 0 else 0.0)
        slp = q[2] - P['sl_buf'] * a if d > 0 else q[2] + P['sl_buf'] * a
        dist = abs(entry - slp)
        if dist < P['min_sl'] * a:
            dist = P['min_sl'] * a; slp = entry - dist if d > 0 else entry + dist
        if dist > P['max_sl'] * a: funnel['skip_sl'] += 1; continue
        if spr > P['spread_to_sl'] * dist: funnel['skip_spread'] += 1; continue
        if P['sizing'] == 'fixed' and P['risk_pct'] is None and P['cap_pct'] is not None and dist * P['lot'] * 100 > bal * P['cap_pct'] / 100: funnel['skip_cap'] += 1; continue
        lots = P['lot']
        if P['sizing'] == 'lots':
            lpl = dist * 100.0                                   # USD risked per 1.0 lot (tick value $1 / 0.01)
            lots = math.floor(bal * P['risk_pct'] / 100 / lpl / 0.01 + 1e-9) * 0.01
            if lots < 0.01:
                if lpl * 0.01 <= bal * P['cap_pct'] / 100: lots = 0.01
                else: funnel['skip_cap'] += 1; continue
            m1 = entry * 100.0 / P['leverage']                   # margin per 1.0 lot
            lots = min(lots, math.floor(bal * P['margin_use'] / 100 / m1 / 0.01 + 1e-9) * 0.01, P['max_lots'])
            if lots < 0.01: funnel['skip_cap'] += 1; continue
            lots = round(lots, 2)
        tp = entry + d * dist * P['tp2_r']
        pos = dict(lots=lots, dir=d, entry=entry, sl=slp, sl0=slp, tp=tp, R=dist, be=False, i0=i + 1, t0=T, score=(bull, bear))
        last_sweep = q[3]; last_entry_i = i + 1; funnel['exec'] += 1
        # the entry bar itself can hit SL/TP: handled on next loop iteration with k=i+1 only after we advance;
        # to include the entry bar's own range, evaluate it now:
    return pd.DataFrame(trades), funnel


DEFAULT = dict(
    tf_bias='4h', tf_mid='1h', pivot_len=3, lookback=150, seq_window=30, choch_bars=8, atr_period=14, flow_bars=10,
    flow_thr=0.15, pd_bars=100, pd_tol=0.10, min_score=65, min_gap=30, require_seq=True, require_bias=True, use_pd=True,
    w=dict(trend=30, brk=20, sweep=15, choch=20, flow=15), sl_buf=0.25, min_sl=0.8, max_sl=3.0, tp1_r=1.0, tp2_r=2.0,
    be_at_tp1=True, spread=0.25, spread_to_sl=0.12, start_h=7, end_h=20, fri_h=18, cooldown=6, daily_loss=3.0,
    max_consec=3, pause_h=4, reflect=True, reflect_n=10, reflect_pause=6, max_dd=20.0, balance=300.0, lot=0.01,
    cap_pct=2.0, warmup=400, risk_pct=None, dd_pause_h=72, sizing='fixed', point=0.01, weekend_ok=False, leverage=500.0, margin_use=90.0, max_lots=10.0)


def summarize(tr, label=''):
    if tr.empty: return f'{label}: no trades'
    w = tr[tr.r > 0.05]; ls = tr[tr.r < -0.05]
    gp = tr.usd[tr.usd > 0].sum(); gl = -tr.usd[tr.usd < 0].sum()
    return (f'{label:34s} n={len(tr):4d} netR={tr.r.sum():7.1f} avgR={tr.r.mean():6.3f} win={100*(tr.r>0.05).mean():4.0f}% '
            f'TP={100*(tr.why=="tp").mean():3.0f}% BE={100*(tr.why=="be").mean():3.0f}% SL={100*(tr.why=="sl").mean():3.0f}% '
            f'PF(R)={tr.r[tr.r>0].sum()/max(1e-9,-tr.r[tr.r<0].sum()):5.2f}')


if __name__ == '__main__':
    df = load(sys.argv[1])
    tr, fn = run(df, DEFAULT)
    print(fn); print(summarize(tr, 'default'))
