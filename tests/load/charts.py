#!/usr/bin/env python3
"""SVG charts of the load test (task 10.3), without any dependency.

Usage: charts.py results.csv output_dir
Writes debit.svg, latence-p95.svg and cpu.svg: one group of bars per number
of users, "avant" (3 backends) and "après" (4 backends) side by side.
"""
import csv
import sys
from pathlib import Path

COLORS = {"avant": "#8a94a6", "apres": "#2f6fdb"}
LABELS = {"avant": "avant scale-out (3 backends)", "apres": "après scale-out (4 backends)"}
W, H, M = 640, 340, dict(left=64, right=16, top=48, bottom=64)


def nice_max(v):
    if v <= 0:
        return 1
    step = 10 ** (len(str(int(v))) - 1)
    return (int(v / step) + 1) * step


def bars(rows, field, title, unit, path, series=None):
    """series: list of (scenario, field, label) to draw; default: avant/apres of field."""
    series = series or [(s, field, LABELS[s]) for s in ("avant", "apres")]
    users = sorted({int(r["users"]) for r in rows})
    val = {(r["scenario"], int(r["users"])): r for r in rows}
    vmax = nice_max(max(float(val[(s, u)][f]) for s, f, _ in series for u in users if (s, u) in val))
    pw, ph = W - M["left"] - M["right"], H - M["top"] - M["bottom"]
    gw = pw / len(users)
    bw = gw * 0.7 / len(series)
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
           'font-family="Helvetica, Arial, sans-serif" font-size="12">',
           f'<rect width="{W}" height="{H}" fill="#ffffff"/>',
           f'<text x="{M["left"]}" y="22" font-size="15" font-weight="bold" fill="#1f2328">{title}</text>']
    for i in range(6):
        v = vmax * i / 5
        y = M["top"] + ph - ph * i / 5
        out.append(f'<line x1="{M["left"]}" x2="{W - M["right"]}" y1="{y:.1f}" y2="{y:.1f}" stroke="#e5e7eb"/>')
        out.append(f'<text x="{M["left"] - 6}" y="{y + 4:.1f}" text-anchor="end" fill="#57606a">{v:g}</text>')
    out.append(f'<text x="14" y="{M["top"] + ph / 2}" transform="rotate(-90 14 {M["top"] + ph / 2})" '
               f'text-anchor="middle" fill="#57606a">{unit}</text>')
    for gi, u in enumerate(users):
        x0 = M["left"] + gi * gw + gw * 0.15
        for si, (s, f, _) in enumerate(series):
            if (s, u) not in val:
                continue
            v = float(val[(s, u)][f])
            h = ph * v / vmax
            x, y = x0 + si * bw, M["top"] + ph - h
            color = COLORS[s] if len(series) == 2 else ["#8a94a6", "#2f6fdb", "#d97706", "#0f9d58"][si % 4]
            out.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{bw - 2:.1f}" height="{h:.1f}" fill="{color}"/>')
            out.append(f'<text x="{x + (bw - 2) / 2:.1f}" y="{y - 4:.1f}" text-anchor="middle" '
                       f'font-size="10" fill="#1f2328">{v:g}</text>')
        out.append(f'<text x="{M["left"] + gi * gw + gw / 2:.1f}" y="{M["top"] + ph + 18}" '
                   f'text-anchor="middle" fill="#1f2328">{u} utilisateurs</text>')
    lx = M["left"]
    for si, (s, _, label) in enumerate(series):
        color = COLORS[s] if len(series) == 2 else ["#8a94a6", "#2f6fdb", "#d97706", "#0f9d58"][si % 4]
        out.append(f'<rect x="{lx}" y="{H - 22}" width="12" height="12" fill="{color}"/>')
        out.append(f'<text x="{lx + 16}" y="{H - 12}" fill="#1f2328">{label}</text>')
        lx += 16 + 7 * len(label) + 20
    out.append("</svg>")
    Path(path).write_text("\n".join(out) + "\n", encoding="utf-8")


def main():
    rows = list(csv.DictReader(open(sys.argv[1], encoding="utf-8")))
    out = Path(sys.argv[2])
    bars(rows, "rps", "Débit (requêtes par seconde)", "req/s", out / "debit.svg")
    bars(rows, "p95_ms", "Latence p95 vue par le client", "ms", out / "latence-p95.svg")
    bars(rows, "backends_cpu", "CPU consommé par les backends Nginx (somme)", "vCPU", out / "cpu-backends.svg")
    bars(rows, "client_cpu", "CPU consommé par le client siege (test-01, 1 vCPU)", "vCPU", out / "cpu-client.svg")


if __name__ == "__main__":
    main()
