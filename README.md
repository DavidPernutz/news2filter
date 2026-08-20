# news2filter

MetaTrader-5-Projekte rund um automatisierte Signalverarbeitung.

## Inhalt

### Nexus – modularer Container-EA
Grundgerüst für mehrere unabhängige Strategiemodule auf einem Konto, mit
gemeinsamem Risiko-Layer (Risiko je Trade, je Korrelationsgruppe, gesamt,
Tagesverlust-Stop, Not-Aus bei Drawdown).

Enthält drei Start-Module: Donchian-Breakout (Krypto), Session-Range-Breakout
(FX) und VWAP-Reversion (Index).

→ **[Dokumentation](docs/nexus-framework.md)** · Code unter [`mql5/`](mql5/)

### news2filter
News-RSS-Feed zu Signalen in MetaTrader 5.
