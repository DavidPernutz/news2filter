# news2filter

MetaTrader-5-Projekte rund um automatisierte Signalverarbeitung.

## Inhalt

### Nexus – modularer Container-EA
Grundgerüst für mehrere unabhängige Strategiemodule auf einem Konto, mit
gemeinsamem Risiko-Layer (Risiko je Trade, je Korrelationsgruppe, gesamt,
Tagesverlust-Stop, Not-Aus bei Drawdown).

Enthält sieben Start-Module (Krypto: Donchian-Breakout, Sweep-Reversal,
Momentum-Pullback · FX: Session-Range-Breakout, Quiet-Range-Fade,
Month-End-Flow · Index: VWAP-Reversion) – jeweils als Starthypothese, nicht
als validierter Edge.

→ **[Dokumentation](docs/nexus-framework.md)** · Code unter [`mql5/`](mql5/)

### news2filter
News-RSS-Feed zu Signalen in MetaTrader 5.
