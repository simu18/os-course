#!/usr/bin/env python3
import argparse
import math

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from scipy import stats

ap = argparse.ArgumentParser()
ap.add_argument("csv", nargs="+", help="raw CSV files produced by collect.sh")
ap.add_argument("--warmup", type=int, default=0,
                help="K: number of first runs of EACH series to discard (fixed in advance)")
ap.add_argument("--outliers", choices=["none", "iqr", "3sigma"], default="none",
                help="formal outlier criterion (fixed in advance): 1.5*IQR or 3 std from the mean")
ap.add_argument("--conf", type=float, default=0.95, help="confidence level")
ap.add_argument("--rel-err", type=float, default=0.05,
                help="wanted CI half-width E as a fraction of the mean (used to estimate N)")
ap.add_argument("--metric", default="wall_s", help="column to analyse")
ap.add_argument("--pilot", action="store_true", help="only print the N estimate")
ap.add_argument("--prefix", default="lab1", help="prefix for output files")
args = ap.parse_args()

df = pd.concat([pd.read_csv(f) for f in args.csv], ignore_index=True)
KEY = ["traverser", "graph", "mode", "flags"]
df["flags"] = df["flags"].fillna("")
df["series"] = df[KEY].astype(str).agg(" | ".join, axis=1)


def n_needed(s, mean, conf, rel_err):
    """N ~ (t*s/E)^2, refined iteratively because t depends on N (statistics.md, section 5)."""
    e = rel_err * mean
    n = 10
    for _ in range(20):
        t = stats.t.ppf((1 + conf) / 2, max(n - 1, 1))
        n_new = math.ceil((t * s / e) ** 2)
        if n_new == n:
            break
        n = max(n_new, 2)
    return n


kept, rows = {}, []
for name, g in df.groupby("series", sort=False):
    g = g.sort_values("run_id")
    # 1) warm-up: drop the first K runs of this series
    warm = g[g["run_id"] <= args.warmup]
    for _, r in warm.iterrows():
        print(f"[warm-up] {name}: run {int(r.run_id)} = {r[args.metric]:.4f} s discarded (K={args.warmup})")
    g = g[g["run_id"] > args.warmup]
    x = g[args.metric]
    # 2) outliers by a formal criterion
    if args.outliers == "iqr":
        q1, q3 = x.quantile(.25), x.quantile(.75)
        lo, hi = q1 - 1.5 * (q3 - q1), q3 + 1.5 * (q3 - q1)
        bad = g[(x < lo) | (x > hi)]
        why = f"outside [{lo:.4f}, {hi:.4f}] = 1.5*IQR rule"
    elif args.outliers == "3sigma":
        m, sd = x.mean(), x.std(ddof=1)
        bad = g[(x - m).abs() > 3 * sd]
        why = f"|x - mean| > 3*std (mean={m:.4f}, std={sd:.4f})"
    else:
        bad = g.iloc[0:0]
        why = ""
    for _, r in bad.iterrows():
        print(f"[outlier] {name}: run {int(r.run_id)} = {r[args.metric]:.4f} s excluded, {why}")
    g = g.drop(bad.index)
    x = g[args.metric].to_numpy()
    kept[name] = x

    n = len(x)
    mean, s = x.mean(), x.std(ddof=1)            # ddof=1 -> denominator N-1 (unbiased)
    se = s / math.sqrt(n)                        # standard error of the mean
    t = stats.t.ppf((1 + args.conf) / 2, n - 1)  # Student quantile, N-1 degrees of freedom
    half = t * se
    rows.append(dict(series=name, N=n, mean=mean, std=s, ci_low=mean - half, ci_high=mean + half,
                     half_width=half, rel_half=half / mean, median=np.median(x),
                     iqr=np.subtract(*np.percentile(x, [75, 25])),
                     N_for_target=n_needed(s, mean, args.conf, args.rel_err)))

res = pd.DataFrame(rows)
pd.set_option("display.width", 250, "display.max_columns", 30, "display.float_format", "{:.4f}".format)
print("\n=== per-series statistics (%s, %.0f%% CI, target E = %.0f%% of mean) ===" %
      (args.metric, args.conf * 100, args.rel_err * 100))
print(res.to_string(index=False))
if args.pilot:
    raise SystemExit(0)
res.to_csv(f"{args.prefix}_summary.csv", index=False)

#pairwise comparison: do the CIs overlap? Welch t-test as a stricter check
print("\n=== pairwise comparison ===")
names = list(kept)
for i in range(len(names)):
    for j in range(i + 1, len(names)):
        a, b = res.iloc[i], res.iloc[j]
        overlap = not (a.ci_high < b.ci_low or b.ci_high < a.ci_low)
        p = stats.ttest_ind(kept[names[i]], kept[names[j]], equal_var=False).pvalue
        print(f"{names[i]}  vs  {names[j]}\n    ratio of means = {a['mean'] / b['mean']:.3f}, "
              f"CIs overlap: {overlap}, Welch p = {p:.3g}")

#bar chart with CI whiskers
fig, ax = plt.subplots(figsize=(max(6, 1.8 * len(res)), 4.5))
ax.bar(range(len(res)), res["mean"], yerr=res["half_width"], capsize=6, color="#7aa6d8")
ax.set_xticks(range(len(res)))
ax.set_xticklabels([s.replace(" | ", "\n") for s in res["series"]], fontsize=7)
ax.set_ylabel(f"{args.metric} (mean, {args.conf * 100:.0f}% CI whiskers)")
ax.set_title("Mean traversal time per configuration")
fig.tight_layout()
fig.savefig(f"{args.prefix}_bars.png", dpi=160)

#distributions (histogram + KDE)
fig, ax = plt.subplots(figsize=(7, 4))
for name, x in kept.items():
    ax.hist(x, bins=12, alpha=.35, density=True)
    if len(x) > 2 and np.std(x) > 0:
        xs = np.linspace(x.min(), x.max(), 200)
        ax.plot(xs, stats.gaussian_kde(x)(xs), label=name.replace(" | ", " "))
ax.set_xlabel(args.metric)
ax.set_ylabel("density")
ax.legend(fontsize=6)
fig.tight_layout()
fig.savefig(f"{args.prefix}_dist.png", dpi=160)
print(f"\nWrote {args.prefix}_summary.csv, {args.prefix}_bars.png, {args.prefix}_dist.png")
