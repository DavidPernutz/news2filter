# Nexus – modularer Container-EA für MT5

Grundgerüst für mehrere unabhängige Strategiemodule auf **einem** Konto, mit
einem gemeinsamen Risiko-Layer darüber.

---

## Warum ein Container und kein Signal-Mixer

Es gibt genau einen guten Grund, mehrere Strategien in einen EA zu packen:
**einzelne EAs wissen nichts voneinander.** Laufen drei EAs getrennt und gehen
gleichzeitig long auf korrelierte Instrumente, sitzt das Konto mit dreifacher
Exposure im Markt und niemand merkt es. Genau das killt kleine Konten.

Der EA hier ist deshalb ein **Gehäuse**, kein Mixer:

* Jedes Modul entscheidet allein und hat eine eigene Magic Number.
* Jedes Modul hat eigenes Risikobudget und eigene Statistik.
* Kein Modul kennt die Signale eines anderen.
* Der Container liefert nur die gemeinsame Bremse.

Die Logik mehrerer Strategien zu *einer* Entscheidung zu verrechnen wäre der
Weg in die Überanpassung: Der Optimizer biegt sich dann die Mischung zurecht,
und hinterher weiß niemand, welcher Teil überhaupt getragen hat.

---

## Aufbau

```
mql5/
├── Experts/Nexus/
│   └── NexusEA.mq5              Container: Inputs, Modul-Aufbau, OnTick
└── Include/Nexus/
    ├── Types.mqh                Enums, Signal-Struct, Zeitfenster-Helfer
    ├── Logger.mqh               Logging mit Detailgrad
    ├── SymbolUtils.mqh          Lot-Berechnung, Stops, Spread, Gruppen
    ├── RiskManager.mqh          globaler Risiko-Layer  ← das Herzstück
    ├── Executor.mqh             Orderausführung, Retries, Filling Mode
    ├── Journal.mqh              CSV je Modul (Basis für Korrelationsanalyse)
    ├── StrategyBase.mqh         Basisklasse: Bars, Session, BE/Trailing
    └── Strategies/
        ├── DonchianBreakout.mqh      Modul A – Krypto (BTC, M15)
        ├── SessionRangeBreakout.mqh  Modul B – FX (EURUSD, M15)
        ├── VwapReversion.mqh         Modul C – Index (US100, M5)
        ├── SweepReversal.mqh         Modul D – Krypto (BTC, M15)
        ├── MomentumPullback.mqh      Modul E – Krypto (BTC, M15)
        ├── QuietRangeFade.mqh        Modul F – FX (EURUSD, M15)
        └── MonthEndFlow.mqh          Modul G – FX (EURUSD, M15) – spekulativ
```

### Zuständigkeiten

| Ebene | Entscheidet über | Entscheidet **nicht** über |
|---|---|---|
| Modul | Richtung, Stop-Loss, Take-Profit | Positionsgröße, ob überhaupt gehandelt wird |
| RiskManager | Freigabe und Losgröße | Wann ein Setup vorliegt |
| Executor | Wie die Order zum Broker kommt | Ob sie sinnvoll ist |

Ein Modul liefert nur ein `SSignal` (Richtung + SL + TP). Die Losgröße bestimmt
grundsätzlich der RiskManager. Dadurch bleibt jedes Modul einzeln testbar und
einzeln abschaltbar.

---

## Der Risiko-Layer

Alle Grenzen greifen über **alle** Module gleichzeitig:

| Input | Bedeutung |
|---|---|
| `InpMaxTotalRiskPct` | Summe aller offenen Stops, in % des Kontos |
| `InpMaxGroupRiskPct` | dasselbe je Korrelationsgruppe (FX / Krypto / Index / Metall / Energie) |
| `InpMaxPositionsTotal` | Deckel auf die Anzahl offener Positionen |
| `InpMaxDailyLossPct` | Tagesverlust-Stop – überlebt Terminal-Neustart |
| `InpMaxTotalDdPct` | Not-Aus bei Gesamt-Drawdown vom Equity-Hoch |

Drei Details, die bewusst so gebaut sind:

**Risiko = echter Geldverlust bis zum Stop.** Nicht Lot, nicht Margin. Für jede
offene Position wird `|Entry − SL| × Wert pro Lot × Volumen` gerechnet. Nur so
sind FX, Indizes und Krypto überhaupt vergleichbar.

**Gruppendeckel statt Gesamtdeckel allein.** Der Gesamtdeckel allein würde drei
gleichzeitige Long-Positionen auf korrelierte Indizes zulassen. Der
Gruppendeckel verhindert genau das Stapeln. Die Zuordnung passiert heuristisch
über den Symbolnamen (`CSymbolUtils::GuessGroup`) – bei exotischen
Broker-Bezeichnungen im EA prüfen und ggf. per `SetGroup()` hart setzen.

**Basis ist `min(Balance, Equity)`.** Im Drawdown schrumpft die Positionsgröße
dadurch automatisch mit, statt das Risiko konstant hoch zu halten.

### Positionen ohne Stop-Loss

Findet der RiskManager eine offene Position ohne SL, werden **alle** neuen
Einstiege blockiert und ein Fehler geloggt. Ohne Stop ist das Risiko nach oben
offen und jede Budgetrechnung wertlos.

---

## Installation

Der Ordner `mql5/` spiegelt die Struktur des MT5-Datenordners.

1. In MT5: **Datei → Datenordner öffnen** → `MQL5/`
2. `mql5/Experts/Nexus/` nach `MQL5/Experts/Nexus/` kopieren
3. `mql5/Include/Nexus/` nach `MQL5/Include/Nexus/` kopieren
4. Im MetaEditor `NexusEA.mq5` öffnen und kompilieren (F7)

Unter Linux/macOS statt Kopieren ein Symlink, dann bleibt das Repo die Quelle:

```bash
ln -s "$PWD/mql5/Experts/Nexus"  "<MT5-Datenordner>/MQL5/Experts/Nexus"
ln -s "$PWD/mql5/Include/Nexus"  "<MT5-Datenordner>/MQL5/Include/Nexus"
```

Beim ersten Start sind **alle Module deaktiviert** und der EA bricht mit einer
Meldung ab. Das ist Absicht: Es soll bewusst genau ein Modul eingeschaltet
werden, nicht versehentlich alle.

---

## Arbeitsweise

Die Reihenfolge ist der eigentliche Wert des Aufbaus. Wer sie abkürzt, bekommt
Zahlen, die nichts bedeuten.

**1. Ein Modul, einzeln, im Tester.**
Nur `InpX_Enabled = true`, alle anderen aus. Modell „Every tick based on real
ticks", realistischer Spread, echte Kommission des Brokers.

**2. Out-of-Sample prüfen.**
Parameter auf Zeitraum A optimieren, Ergebnis auf dem *nie gesehenen* Zeitraum
B bewerten. Wer auf demselben Zeitraum optimiert und bewertet, misst nur, wie
gut sich der Optimizer an die Vergangenheit anschmiegt. Bei Walk-Forward
rollt das Fenster mehrfach – erst das zeigt, ob die Parameter stabil sind oder
von Fenster zu Fenster springen.

**3. Einzeln auf Demo.**
Ein paar Wochen live mitlaufen lassen und die Demo-Ergebnisse mit dem Backtest
für denselben Zeitraum vergleichen. Weichen sie deutlich ab, liegt es fast
immer an Spread, Slippage oder Serverzeit – nicht an der Logik.

**4. Erst dann mehrere Module.**
Wenn zwei Module einzeln bestanden haben, gemeinsam einschalten und die
Korrelation ihrer Tagesrenditen aus `<instanz>_daily.csv` berechnen. Sind sie
stark korreliert, bringt das Portfolio keine Glättung, sondern nur mehr
Exposure auf dieselbe Wette.

**Nicht** alle Module gleichzeitig optimieren.

---

## Journal und Korrelationsmessung

Bei `InpJournalEnabled = true` entstehen unter `MQL5/Files/Nexus/`:

* `<instanz>_trades.csv` – jeder Einstieg und jede Ablehnung mit Grund
* `<instanz>_daily.csv` – **eine Zeile je Modul und Tag** mit geschlossener PnL

Die Tagesdatei ist die Rohdatenbasis für die Korrelation zwischen den Modulen:

```python
import pandas as pd
df = pd.read_csv("nexus1_daily.csv", sep=";")
pivot = df.pivot(index="date", columns="module", values="closed_pnl").fillna(0)
print(pivot.corr())
```

Werte nahe 0 bedeuten echte Diversifikation. Werte über etwa 0,6 heißen: die
Module machen im Kern dasselbe, und der erhoffte Glättungseffekt bleibt aus.

Im Tester schreibt jeder Agent in seinen eigenen Ordner; in der Optimierung
ist das Journal automatisch aus.

---

## Die sieben Module

Alle sind **Starthypothesen, keine validierten Edges.** Die Defaults sind
bewusst runde, nicht optimierte Zahlen. Ob sie funktionieren, entscheidet dein
Backtest – nicht die Plausibilität der Idee, und schon gar nicht dieser Text.
Marktdaten stehen in dieser Umgebung nicht zur Verfügung (Netzwerk-Policy
blockt Binance/Coinbase/Kraken), es konnte also **nichts davon empirisch
geprüft werden.** Siehe unten „Was funktioniert – wie du es selbst prüfst".

Jedes Paar A/D und B/F ist bewusst **gegenläufig** konstruiert: gleiche
Grundidee, entgegengesetzte Seite. Wenn beide Seiten für sich einen Edge
haben, sollten ihre Tagesergebnisse gering oder sogar negativ korreliert
sein – das ist der wertvollste Fall für ein Portfolio, weil sich
Verlustphasen dann gegenseitig abfedern statt sich zu addieren.

### Modul A – Donchian-Breakout (BTC, M15)

Ausbruch aus der N-Bar-Range, mit Volatilitäts- und Trendfilter.
Der Filter ist der eigentliche Punkt: Derselbe Ausbruch ist in ruhigen Phasen
reines Rauschen. Ohne `AtrMinFactor` produziert das Modul Gebühren statt Ertrag.

### Modul B – Session-Range-Breakout (EURUSD, M15)

Range der ruhigen Asien-Session, Ausbruch beim Volumen-Anstieg zur
London-Eröffnung. Strukturbedingt höchstens 1–2 Trades pro Tag, an Tagen ohne
sauberen Ausbruch keiner. Zusätzlich ein Filter gegen Hinterherlaufen: Ist der
Ausbruch schon weit gelaufen, ist das Chance/Risiko-Verhältnis verdorben.

### Modul C – VWAP-Reversion (US100, M5)

Session-VWAP wird selbst gerechnet (MT5 hat keinen eingebauten). Einstieg erst,
wenn der Preis das Band verlassen hat **und** wieder hineinschließt – ein
bloßes Berühren reicht nicht. Ziel ist der VWAP.

Entscheidend ist auch hier nicht der VWAP, sondern der ADX-Regimefilter: An
Trendtagen läuft der Preis am Band entlang, statt umzukehren. Ohne den Filter
ist das Modul ein Verlustautomat.

### Modul D – Sweep-Reversal (BTC, M15) – Gegenstück zu A

Fehlausbruch über das Vortageshoch/-tief: Das Niveau wird kurz überschritten,
der Preis schließt wieder darunter/darüber. Effekt-Grundlage: Stop-Cluster an
sichtbaren Niveaus (Vortageshoch/-tief) existieren nachweisbar – das ist der
strukturell ehrlichste Teil der „Liquidity"-Erzählung. Alles darüber hinaus
(Zonen, Orderblocks, „Smart Money"-Konzepte) ist Interpretation ohne
belastbare Datengrundlage und bewusst **nicht** nachgebaut.

Die kritische Unterscheidung ist Sweep vs. echter Ausbruch: `MinSweepAtr` und
`MaxSweepAtr` grenzen ein, wie weit die Überschreitung gehen darf, bevor es
kein Fehlausbruch mehr ist, sondern ein echter – und gegen einen echten
Ausbruch zu handeln ist teuer.

### Modul E – Momentum-Pullback (BTC, M15/H4) – anderes Timing als A

Trendrichtung aus einem höheren Timeframe (Standard H4), Einstieg im
Rücksetzer statt am Ausbruch. Zeitreihen-Momentum – dass Renditen über
mittlere Horizonte positiv autokorreliert sind – gehört zu den am breitesten
dokumentierten Marktanomalien und ist in Krypto historisch besonders
ausgeprägt.

Der Vorteil gegenüber dem Ausbruchs-Einstieg (Modul A) ist nicht eine höhere
Trefferquote, sondern ein deutlich engerer Stop, weil der Einstieg nahe am
Referenzpunkt liegt statt am Extrem. Der Preis dafür: Trends, die ohne
Rücksetzer durchlaufen, werden verpasst.

### Modul F – Quiet-Range-Fade (EURUSD, M15) – Gegenstück zu B

Bollinger-Band-Fade in den ruhigen Stunden (Standard: Asien-Session, endet vor
London-Eröffnung). Effekt-Grundlage: Der Intraday-Volatilitätsverlauf von
FX-Majors – ruhig in Asien, Sprung zur London-Eröffnung – ist eine der
stabilsten empirischen Regelmäßigkeiten überhaupt. In der ruhigen Phase fehlt
gerichteter Orderflow, Ausschläge laufen eher zurück als weiter.

Der Trendtag-Filter (`MaxOpenDistAtr`) ist hier wichtiger als die Bänder
selbst: Läuft ausnahmsweise doch ein Trend oder fällt eine Nachricht in die
ruhige Phase, ist Fade genau die falsche Seite.

### Modul G – Month-End-Flow (EURUSD, M15) – spekulativ

Die spekulativste der vier Erweiterungen, deshalb niedrigerer Default-Risiko-
Prozentsatz. Grundidee: Große institutionelle Anleger rebalancen ihre
FX-Absicherungen überwiegend zum Monatsende, dokumentiert vor allem für das
WM/Reuters-Fixing (16:00 UK-Zeit) an den letzten 1–2 Handelstagen des Monats.
Als einziges Modul hier kommt die Ursache aus einem Kalendertermin, nicht aus
einem Chartmuster – entsprechend kein tägliches Setup, sondern gezielt wenige
Tage im Monat.

Der Effekt ist akademisch für institutionelle Fixing-Fenster belegt; ob er bei
Retail-Spread und -Latenz nach Kosten übrig bleibt, ist offen. Vor jedem
Live-Einsatz zuerst separat prüfen, ob die historischen Monatsend-Tage im
Backtest überhaupt eine erkennbare Drift zeigen – sonst nicht aktivieren.

---

## Was funktioniert – wie du es selbst prüfst

Diese Session hatte keinen Zugriff auf Kursdaten (die Netzwerk-Policy blockt
Binance-, Coinbase- und Kraken-APIs) und keinen MT5 Strategy Tester. Jede
Aussage „Modul X funktioniert" wäre deshalb erfunden. Was stattdessen zählt:

1. **Jedes Modul einzeln** im Strategy Tester auf seinem Ziel-Symbol/TF,
   mind. 2–3 Jahre Historie, „Every tick based on real ticks", realer Spread
   und Kommission des eigenen Brokers.
2. **Walk-Forward statt Ein-Fenster-Optimierung**: Parameter auf Zeitraum A
   optimieren, Ergebnis auf dem *nie gesehenen* Zeitraum B bewerten. Springen
   die optimalen Parameter von Fenster zu Fenster stark, ist es kein Edge,
   sondern Rauschen, das an die Vergangenheit angepasst wurde.
3. **Kennzahlen, die zählen**: Profit Factor, Anzahl Trades (zu wenige ⇒
   Zufall nicht ausschließbar), Max Drawdown, und ob das Ergebnis von wenigen
   Ausreißer-Trades getragen wird oder von der Masse der Trades.
4. Erst was das übersteht, kommt einzeln auf Demo (siehe „Arbeitsweise" oben).

Ein Modul, das in diesem Prozess durchfällt, ist keine verschwendete Arbeit –
es ist das Ergebnis. Die Mehrzahl der sieben wird das wahrscheinlich tun; das
ist normal und kein Zeichen für einen Fehler im Framework.

---

## Die Prüfung automatisieren statt jedes Mal von Hand

Von Hand heißt hier konkret: nach jedem Optimierungslauf jeden einzelnen
Report öffnen, oder nach ein paar Demo-Wochen den Journal-CSV manuell
durchscrollen. Beides lässt sich durch feste, einmal programmierte
Mindestkriterien ersetzen – **ersetzt nicht** die Entscheidung, ein Modul auf
Demo/Live zu schalten, filtert aber die offensichtlichen Fehlschläge heraus,
bevor überhaupt ein Mensch draufschaut.

### Beim Optimieren: `OnTester()`

`NexusEA.mq5` implementiert `OnTester()`, das nach jedem einzelnen
Optimierungsdurchlauf `CStats::RobustnessScore()` (`Include/Nexus/Stats.mqh`)
berechnet – Punktzahl 0, sobald eine der drei Schwellen reißt:

| Input | Prüft |
|---|---|
| `InpOptMinTrades` (Default 30) | zu wenige Trades ⇒ Zufall nicht ausschließbar |
| `InpOptMinProfitFactor` (Default 1.2) | Profit Factor unter der Schwelle |
| `InpOptMaxDdPct` (Default 20 %) | Drawdown über der Schwelle |

Damit das greift, im Tester unter **Einstellungen → Optimierung** auf
**„Custom max"** stellen. Der MT5-Optimizer sortiert dann nicht mehr nach
rohem Nettogewinn – wo die überangepassten Ausreißer mit wenigen Trades und
großem Drawdown ganz oben landen – sondern nach diesem Score. Alles mit
Score 0 ist automatisch aussortiert; ein Blick lohnt sich nur noch für den
Rest.

Bewusst **ohne** `TesterStatistics()`: Die genaue Schreibweise der
`ENUM_STATISTICS`-Konstanten lässt sich hier ohne Compiler nicht verifizieren
– ein Tippfehler darin wäre ein Kompilierfehler, der erst beim Nutzer
auffällt. Die Kennzahlen werden deshalb direkt aus dem Deal-Verlauf
rekonstruiert.

### Auf Demo/Live: `scripts/analyze_journal.py`

Dieselbe Prüfschwelle, angewendet auf `<instanz>_daily.csv` aus dem
Journal – damit „läuft es gerade sinnvoll" eine automatische Ja/Nein-Antwort
ist statt eines Gefühls:

```bash
python3 scripts/analyze_journal.py nexus1_daily.csv --min-trades 30 --min-pf 1.2 --max-dd 20
```

Ausgabe: eine Scorecard je Modul (Trades, Netto-PnL, Profit Factor, Max
Drawdown, PASS/FAIL mit Begründung) und die Korrelationsmatrix zwischen den
Modulen – die Kennzahl, die entscheidet, ob ein Portfolio aus mehreren
Modulen den Drawdown wirklich glättet oder nur dieselbe Wette verdoppelt.
Exit-Code 1, sobald mindestens ein Modul durchfällt – einbaubar in einen
Cron-Job, der nur bei einem echten Problem eine Nachricht schickt, statt dass
man die Datei jeden Tag von Hand öffnet.

Die Datei liegt im MT5-Datenordner unter `MQL5/Files/Nexus/`; sie einmal
täglich (oder vor jeder Prüfung) an einen Ort kopieren/syncen, von dem aus
das Skript ohne MT5-Zugriff laufen kann – das Skript selbst braucht weder
Netzwerk noch MetaTrader.

### Was das nicht ersetzt

Beide Automatisierungen sind Fleißarbeit-Filter, kein Ersatz für die
Entscheidung selbst. Sie beantworten „ist das offensichtlich noch nicht
reif" – nicht „ist das ein echter Edge, der auch in fünf Jahren noch trägt".
Walk-Forward-Stabilität (springen die optimalen Parameter von Fenster zu
Fenster?) und der Vergleich Backtest-Zahlen gegen echte Demo-Erfahrung
bleiben etwas, das ein Mensch beurteilt.

---

## Fallstricke

**Serverzeit ≠ deine Ortszeit.** Alle Session-Fenster laufen in Broker-
Serverzeit. Das ist der häufigste Fehler bei Session-Strategien: Der Backtest
sieht brauchbar aus, handelt aber das falsche Zeitfenster. Serverzeit einmal
im Market Watch prüfen und die Stunden-Inputs anpassen. Broker mit GMT+2/+3
verschieben sich zusätzlich mit der Sommerzeit.

**Mindestlot bei kleinem Konto.** Bei 1.000 € Kapital und 0,5 % Risiko stehen
5 € pro Trade zur Verfügung. Auf manchen Index-CFDs riskiert schon das
Broker-Mindestlot ein Vielfaches davon. Der EA handelt dann bewusst **nicht**
und loggt:

```
WARN Risk | US100: Mindestlot 0.10 riskiert 18.40, erlaubt sind 5.00 -> kein Trade
```

Das ist kein Bug. Wer diese Meldung ständig sieht, hat drei ehrliche Optionen:
ein Instrument mit kleinerem Kontraktwert wählen, einen Broker mit
Micro-Kontrakten nehmen, oder das Konto vergrößern. Das Risiko hochzudrehen,
bis das Mindestlot passt, ist keine Lösung – dann bestimmt der Broker die
Positionsgröße und nicht das Risikomodell.

**Bar 0 nie benutzen.** Module lesen grundsätzlich Bar-Index 1, die letzte
abgeschlossene Bar. Index 0 läuft noch und erzeugt Lookahead-Bias – der
häufigste Grund für Backtests, die glänzen und live zusammenbrechen.

**Multi-Symbol im Tester.** MT5 generiert Ticks nur für das Chart-Symbol
sauber; andere Symbole werden aus deren Historie synchronisiert. Für belastbare
Zahlen jedes Modul einzeln auf seinem eigenen Symbol testen.

**Magic Numbers nie ändern, solange Positionen offen sind.** Der EA verliert
sonst die Zuordnung und fasst seine eigenen Positionen nicht mehr an.

---

## Neues Modul hinzufügen

1. Datei unter `Include/Nexus/Strategies/` anlegen, von `CStrategyBase` ableiten
2. `OnInitModule()` – Indikator-Handles anlegen
3. `OnDeinitModule()` – Handles per `IndicatorRelease` freigeben
4. `CheckSignal(SSignal&)` – Signallogik, **nur Bar-Index ≥ 1 lesen**
5. `OnEntryFilled(const SSignal&)` – modulinterne Sperren (Cooldown, „einmal
   pro Tag"). Bewusst hier und nicht in `CheckSignal`: Ein vom RiskManager
   abgelehntes Signal darf das Modul nicht für den Rest des Tages blockieren.
6. Im EA einen neuen `MAGIC_OFFSET_*` vergeben und in `BuildModules()` einhängen

Was die Basisklasse bereits erledigt: Neue-Bar-Erkennung, Session-Fenster,
Trades-pro-Tag-Zähler, Spread-Prüfung, Break-Even und Trailing in R-Vielfachen,
Positions-Rekonstruktion nach Terminal-Neustart.

---

## Erwartungshaltung

Das Framework ist Infrastruktur, kein Edge. Es sorgt dafür, dass eine Strategie
sauber testbar ist und ein Fehlschlag das Konto nicht zerlegt – es macht keine
Strategie profitabel.

Für ein wirklich robustes System ist eine einstellige Monatsrendite im
Durchschnitt, mit Verlustmonaten dazwischen, ein realistisches Ziel. Zeigt ein
Backtest deutlich mehr, ist die erste Frage nicht „wie skaliere ich das", sondern
„wo ist der Fehler im Test" – Lookahead, zu optimistischer Spread, oder
Überanpassung an den Zeitraum.
