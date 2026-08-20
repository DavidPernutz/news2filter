#!/usr/bin/env python3
"""
Automatische Auswertung der Nexus-Journal-CSVs.

Ersetzt das manuelle Draufschauen in der Demo-/Live-Phase: dieselben
Mindestkriterien wie im MT5-Optimizer (CStats::RobustnessScore in
Include/Nexus/Stats.mqh) werden hier auf die "<instanz>_daily.csv"
angewendet, damit "funktioniert es ueberhaupt" eine automatische
Ja/Nein-Antwort statt einer Bauchentscheidung ist.

Erwartetes Format von <instanz>_daily.csv (siehe Journal.mqh):
    date;module;magic;closed_pnl;trades;equity_end

Nutzung:
    python3 scripts/analyze_journal.py nexus1_daily.csv
    python3 scripts/analyze_journal.py nexus1_daily.csv --min-trades 20 --min-pf 1.2 --max-dd 20

Holt sich die Datei direkt aus dem MT5-Datenordner (Files/Nexus/), z.B.
per Sync/Kopie vor jedem Lauf - dieses Skript selbst braucht keine
Netzwerkverbindung und keinen MT5-Zugriff.
"""
import argparse
import sys
from pathlib import Path

import numpy as np
import pandas as pd


def load_daily(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path, sep=";")
    required = {"date", "module", "closed_pnl", "trades"}
    missing = required - set(df.columns)
    if missing:
        sys.exit(f"Fehlende Spalten in {path}: {missing} (Format pruefen)")
    df["date"] = pd.to_datetime(df["date"])
    return df


def max_drawdown_pct(cum_pnl: pd.Series, base_capital: float) -> float:
    """Max Drawdown relativ zu (Startkapital + laufender Peak) -
    dieselbe Definition wie CStats::Compute() in Stats.mqh, damit
    Backtest-Score und Live-Auswertung vergleichbar bleiben."""
    equity = base_capital + cum_pnl
    peak = equity.cummax()
    dd = peak - equity
    dd_pct = dd / peak.replace(0, np.nan) * 100.0
    return float(dd_pct.max(skipna=True) or 0.0)


def profit_factor(pnl: pd.Series) -> float:
    gross_profit = pnl[pnl > 0].sum()
    gross_loss = -pnl[pnl < 0].sum()
    if gross_loss <= 0:
        return float("inf") if gross_profit > 0 else 0.0
    return gross_profit / gross_loss


def scorecard(df: pd.DataFrame, min_trades: int, min_pf: float, max_dd: float,
              base_capital: float) -> pd.DataFrame:
    rows = []
    for module, g in df.groupby("module"):
        g = g.sort_values("date")
        trades = int(g["trades"].sum())
        net_pnl = float(g["closed_pnl"].sum())
        pf = profit_factor(g["closed_pnl"])
        dd = max_drawdown_pct(g["closed_pnl"].cumsum(), base_capital)

        fails = []
        if trades < min_trades:
            fails.append(f"trades {trades}<{min_trades}")
        if net_pnl <= 0:
            fails.append("netto <= 0")
        if pf and pf < min_pf:
            fails.append(f"PF {pf:.2f}<{min_pf}")
        if dd > max_dd:
            fails.append(f"DD {dd:.1f}%>{max_dd}%")

        rows.append({
            "module": module,
            "days_mit_trade": int((g["trades"] > 0).sum()),
            "trades": trades,
            "net_pnl": round(net_pnl, 2),
            "profit_factor": round(pf, 2) if np.isfinite(pf) else float("inf"),
            "max_dd_pct": round(dd, 2),
            "status": "PASS" if not fails else "FAIL: " + ", ".join(fails),
        })

    return pd.DataFrame(rows).sort_values("module").reset_index(drop=True)


def correlation_matrix(df: pd.DataFrame) -> pd.DataFrame:
    pivot = df.pivot_table(index="date", columns="module", values="closed_pnl",
                           aggfunc="sum").fillna(0.0)
    if pivot.shape[1] < 2:
        return pd.DataFrame()
    return pivot.corr().round(2)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("daily_csv", type=Path, help="Pfad zu <instanz>_daily.csv")
    ap.add_argument("--min-trades", type=int, default=30,
                    help="wie InpOptMinTrades im EA (Default 30)")
    ap.add_argument("--min-pf", type=float, default=1.2,
                    help="wie InpOptMinProfitFactor im EA (Default 1.2)")
    ap.add_argument("--max-dd", type=float, default=20.0,
                    help="wie InpOptMaxDdPct im EA, in Prozent (Default 20)")
    ap.add_argument("--capital", type=float, default=1000.0,
                    help="Referenzkapital fuer die Drawdown-Prozentrechnung (Default 1000)")
    args = ap.parse_args()

    if not args.daily_csv.exists():
        sys.exit(f"Datei nicht gefunden: {args.daily_csv}")

    df = load_daily(args.daily_csv)

    print(f"=== Scorecard ({df['date'].min().date()} .. {df['date'].max().date()}) ===")
    card = scorecard(df, args.min_trades, args.min_pf, args.max_dd, args.capital)
    print(card.to_string(index=False))

    corr = correlation_matrix(df)
    if not corr.empty:
        print("\n=== Korrelation der Tages-PnL zwischen Modulen ===")
        print(corr.to_string())
        print("\nNahe 0 = echte Diversifikation. Ueber ~0.6 = Module machen im Kern")
        print("dasselbe, der Glaettungseffekt eines gemeinsamen Portfolios bleibt aus.")
    else:
        print("\n(Nur ein Modul in der Datei - keine Korrelation zu berechnen.)")

    if (card["status"] != "PASS").any():
        sys.exit(1)  # fuer den Einsatz in Skripten/CI: fehlgeschlagene Module -> Exit-Code 1


if __name__ == "__main__":
    main()
