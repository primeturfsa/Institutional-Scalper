#!/usr/bin/env python3
"""Time-based intraday strategy simulator (M5 bars, per-bar spread, hard stops, time exit).

Two families, both "quick in / quick out", one hard stop always:
  orb  : opening-range breakout. Range = [h0, h0+rng_min). First close beyond the range after it forms ->
         enter next bar open; stop = opposite side of the range; target = k * stop distance; flat at exit_h.
  fade : range fade. Inside [s0, s1) buy RSI(14) < thr / sell RSI > 100-thr; stop = sl_atr*ATR, target = tp_atr*ATR,
         flat after max_bars. One position at a time.
All results are in R (profit / initial risk), after spread. Hours are broker server time.
"""
import numpy as np, pandas as pd

HOLD_SL_FIRST = True


def _atr(h, l, c, n=14):
    pc = np.r_[c[0], c[:-1]]
    tr = np.maximum.reduce([h - l, np.abs(h - pc), np.abs(l - pc)])
    return pd.Series(tr).rolling(n).mean().values


def _rsi(c, n=14):
    s = pd.Series(c).diff()
    up = s.clip(lower=0).ewm(alpha=1 / n, adjust=False).mean()
    dn = (-s.clip(upper=0)).ewm(alpha=1 / n, adjust=False).mean()
    return (100 - 100 / (1 + up / dn.replace(0, np.nan))).values


def _walk(o, h, l, c, sp, i0, d, entry, sl, tp, end_i):
    """Walk bars i0..end_i. d=+1 long (exits at bid), d=-1 short (exits at ask = bid+sp). Returns (exit_price, reason, bars)."""
    for k in range(i0, end_i + 1):
        s = sp[k]
        if d > 0:
            if l[k] <= sl: return sl, 'sl', k - i0
            if h[k] >= tp: return tp, 'tp', k - i0
        else:
            if h[k] + s >= sl: return sl, 'sl', k - i0
            if l[k] + s <= tp: return tp, 'tp', k - i0
    k = end_i
    return (c[k] if d > 0 else c[k] + sp[k]), 'time', end_i - i0


def run_orb(df, h0=8, rng_min=30, k=2.0, exit_h=None, hold_h=3.0, min_rng_atr=0.0, max_rng_atr=99.0):
    t = df['t']; o, h, l, c = (df[x].values.astype(float) for x in 'ohlc'); sp = df['sp'].values.astype(float)
    atr = _atr(h, l, c)
    minute = (t.dt.hour * 60 + t.dt.minute).values; day = t.dt.normalize().values
    w0 = h0 * 60; w1 = w0 + rng_min; end_min = w1 + int(hold_h * 60) if exit_h is None else exit_h * 60
    out = []
    # group indices by day
    idx_by_day = pd.Series(np.arange(len(df))).groupby(day).apply(lambda s: s.values)
    for dkey, idx in idx_by_day.items():
        if t.iloc[idx[0]].dayofweek >= 5: continue
        m = minute[idx]
        win = idx[(m >= w0) & (m < w1)]
        if len(win) < max(2, rng_min // 5 - 1): continue
        hi, lo = h[win].max(), l[win].min(); rg = hi - lo
        a = atr[win[-1]]
        if np.isnan(a) or rg <= 0 or rg < min_rng_atr * a or rg > max_rng_atr * a: continue
        after = idx[(m >= w1) & (m < end_min)]
        for j, ib in enumerate(after[:-1]):
            d = 1 if c[ib] > hi else (-1 if c[ib] < lo else 0)
            if d == 0: continue
            e = after[j + 1]
            entry = o[e] + (sp[e] if d > 0 else 0.0)
            sl = lo if d > 0 else hi + 0.0
            dist = abs(entry - sl)
            if dist <= 0 or dist > 4 * rg: break
            tp = entry + d * k * dist
            sl_ = sl if d > 0 else sl            # short: stop is the range high (ask-based check handled in _walk)
            ex, why, nb = _walk(o, h, l, c, sp, e, d, entry, sl_, tp, after[-1])
            out.append((t.iloc[e], d, dist, d * (ex - entry) / dist, why, nb))
            break
    return pd.DataFrame(out, columns=['t', 'dir', 'dist', 'r', 'why', 'bars'])


def run_fade(df, s0=0, s1=8, thr=20, sl_atr=1.5, tp_atr=1.0, max_bars=24):
    t = df['t']; o, h, l, c = (df[x].values.astype(float) for x in 'ohlc'); sp = df['sp'].values.astype(float)
    atr = _atr(h, l, c); rsi = _rsi(c)
    hr = t.dt.hour.values; dow = t.dt.dayofweek.values
    out = []; i = 20; n = len(df); busy_until = -1
    while i < n - 2:
        if i <= busy_until or dow[i] >= 5 or not (s0 <= hr[i] < s1) or np.isnan(atr[i]) or atr[i] <= 0: i += 1; continue
        d = 1 if rsi[i] < thr else (-1 if rsi[i] > 100 - thr else 0)
        if d == 0: i += 1; continue
        e = i + 1; a = atr[i]
        entry = o[e] + (sp[e] if d > 0 else 0.0)
        sl = entry - d * sl_atr * a; tp = entry + d * tp_atr * a; dist = sl_atr * a
        end_i = min(e + max_bars, n - 1)
        ex, why, nb = _walk(o, h, l, c, sp, e, d, entry, sl, tp, end_i)
        out.append((t.iloc[e], d, dist, d * (ex - entry) / dist, why, nb)); busy_until = e + nb; i = busy_until + 1
    return pd.DataFrame(out, columns=['t', 'dir', 'dist', 'r', 'why', 'bars'])


def summarize(tr, cut='2025-07-02'):
    def st(x):
        if len(x) < 5: return len(x), 0.0, 0.0
        gp = x.r[x.r > 0].sum(); gl = -x.r[x.r < 0].sum(); return len(x), gp / max(gl, 1e-9), x.r.mean()
    a = tr[tr.t < cut]; b = tr[tr.t >= cut]
    return st(a), st(b), st(tr), tr.r.sum() if len(tr) else 0.0
