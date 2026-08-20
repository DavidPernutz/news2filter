//+------------------------------------------------------------------+
//|                                                       NexusEA.mq5|
//|          Container-EA mit gemeinsamem Risiko-Layer                |
//+------------------------------------------------------------------+
//  Dieser EA ist ein GEHAEUSE, kein Signal-Mixer. Jedes Modul trifft
//  seine Entscheidung allein und hat eine eigene Magic Number, eigenes
//  Risikobudget und eigene Statistik. Der EA liefert nur das, was
//  einzelne EAs nicht koennen: eine gemeinsame Risikobremse ueber alle
//  Module hinweg.
//
//  ARBEITSWEISE (wichtig, sonst ist das Ergebnis wertlos):
//    1. Immer nur EIN Modul aktivieren und einzeln backtesten.
//    2. Out-of-Sample pruefen (Walk-Forward), nicht auf demselben
//       Zeitraum optimieren, auf dem man auch bewertet.
//    3. Was den Test besteht, kommt einzeln auf Demo.
//    4. Erst danach mehrere Module gemeinsam laufen lassen.
//  Alle Module gleichzeitig zu optimieren ueberanpasst die Mischung -
//  dann weiss man nachher nicht, welcher Teil ueberhaupt getragen hat.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#property version   "1.00"
#property description "Nexus - modularer Container-EA mit globalem Risikomanagement"

#include <Nexus/Types.mqh>
#include <Nexus/Logger.mqh>
#include <Nexus/RiskManager.mqh>
#include <Nexus/Executor.mqh>
#include <Nexus/Journal.mqh>
#include <Nexus/Stats.mqh>
#include <Nexus/StrategyBase.mqh>
#include <Nexus/Strategies/DonchianBreakout.mqh>
#include <Nexus/Strategies/SessionRangeBreakout.mqh>
#include <Nexus/Strategies/VwapReversion.mqh>
#include <Nexus/Strategies/SweepReversal.mqh>
#include <Nexus/Strategies/MomentumPullback.mqh>
#include <Nexus/Strategies/QuietRangeFade.mqh>
#include <Nexus/Strategies/MonthEndFlow.mqh>

//+------------------------------------------------------------------+
//| Eingaben                                                          |
//+------------------------------------------------------------------+
input group "=== Allgemein ==="
input string          InpInstanceId        = "nexus1";   // Instanz-ID (trennt Zustand/Journal)
input ulong           InpMagicBase         = 770000;     // Basis-Magic (Modul = Basis + Offset)
input ENUM_LOG_LEVEL  InpLogLevel          = LOG_LEVEL_INFO; // Log-Detailgrad
input bool            InpJournalEnabled    = true;       // CSV-Journal schreiben
input bool            InpShowPanel         = true;       // Status im Chart anzeigen

input group "=== Globales Risiko (gilt fuer ALLE Module) ==="
input double          InpMaxTotalRiskPct   = 2.0;        // max. offenes Risiko gesamt (% )
input double          InpMaxGroupRiskPct   = 1.0;        // max. offenes Risiko je Korrelationsgruppe (%)
input int             InpMaxPositionsTotal = 3;          // max. offene Positionen gesamt
input double          InpMaxDailyLossPct   = 3.0;        // Tagesverlust-Stop (%)
input double          InpMaxTotalDdPct     = 15.0;       // Not-Aus bei Gesamt-Drawdown (%)
input double          InpMarginBuffer      = 3.0;        // geforderte Margin-Reserve (Faktor)
input bool            InpAllowMultiPerSym  = false;      // mehrere Positionen je Symbol zulassen

input group "=== Ausfuehrung ==="
input int             InpMaxRetries        = 3;          // Order-Wiederholungen
input int             InpSlippagePoints    = 20;         // erlaubte Abweichung (Points)

input group "=== Optimierungs-Kriterium (nur bei Optimize-Lauf mit 'Custom max') ==="
input int             InpOptMinTrades      = 30;         // unter dieser Trade-Anzahl: Score = 0
input double          InpOptMinProfitFactor = 1.2;       // unter diesem PF: Score = 0
input double          InpOptMaxDdPct       = 20.0;       // ueber diesem Drawdown: Score = 0

input group "=== Modul A: Donchian-Breakout (Krypto) ==="
input bool            InpA_Enabled         = false;      // Modul A aktiv
input string          InpA_Symbol          = "BTCUSD";   // Symbol
input ENUM_TIMEFRAMES InpA_TF              = PERIOD_M15; // Timeframe
input double          InpA_RiskPct         = 0.5;        // Risiko je Trade (%)
input int             InpA_MaxTradesDay    = 3;          // max. Trades pro Tag
input int             InpA_ChannelPeriod   = 20;         // Kanal-Laenge
input int             InpA_AtrPeriod       = 14;         // ATR-Periode
input int             InpA_AtrAvgPeriod    = 50;         // ATR-Referenzperiode
input double          InpA_AtrMinFactor    = 1.0;        // Mindest-Volatilitaet (x ATR-Mittel)
input int             InpA_TrendPeriod     = 200;        // EMA-Trendfilter (0 = aus)
input double          InpA_SlAtrMult       = 1.5;        // Stop = x ATR
input double          InpA_RR              = 2.0;        // Take-Profit = x Risiko
input int             InpA_CooldownBars    = 8;          // Sperre nach Trade (Bars)
input bool            InpA_UseTrail        = true;       // Trailing aktiv
input double          InpA_TrailStartR     = 1.5;        // Trailing ab x R
input double          InpA_TrailDistR      = 1.0;        // Trailing-Abstand in R

input group "=== Modul B: Session-Range-Breakout (FX) ==="
input bool            InpB_Enabled         = false;      // Modul B aktiv
input string          InpB_Symbol          = "EURUSD";   // Symbol
input ENUM_TIMEFRAMES InpB_TF              = PERIOD_M15; // Timeframe
input double          InpB_RiskPct         = 0.5;        // Risiko je Trade (%)
input int             InpB_RangeFromHour   = 0;          // Range-Beginn (Serverzeit, Stunde)
input int             InpB_RangeToHour     = 7;          // Range-Ende (Serverzeit, Stunde)
input int             InpB_TradeFromHour   = 7;          // Handel ab (Serverzeit, Stunde)
input int             InpB_TradeToHour     = 16;         // Handel bis (Serverzeit, Stunde)
input double          InpB_MinRangeAtr     = 1.0;        // Range mind. x ATR
input double          InpB_MaxRangeAtr     = 6.0;        // Range hoechstens x ATR
input double          InpB_SlRangeFraction = 1.0;        // Stop = Anteil der Rangebreite
input double          InpB_MaxExtensionAtr = 0.5;        // max. bereits gelaufene Strecke (x ATR)
input double          InpB_RR              = 2.0;        // Take-Profit = x Risiko
input bool            InpB_OneDirOnly      = true;       // nach 1. Trade Tag beenden

input group "=== Modul C: VWAP-Reversion (Index) ==="
input bool            InpC_Enabled         = false;      // Modul C aktiv
input string          InpC_Symbol          = "US100";    // Symbol
input ENUM_TIMEFRAMES InpC_TF              = PERIOD_M5;  // Timeframe
input double          InpC_RiskPct         = 0.5;        // Risiko je Trade (%)
input int             InpC_MaxTradesDay    = 2;          // max. Trades pro Tag
input int             InpC_TradeFromMin    = 945;        // Handel ab (Minuten ab 00:00 Serverzeit)
input int             InpC_TradeToMin      = 1260;       // Handel bis (Minuten ab 00:00 Serverzeit)
input double          InpC_BandMult        = 2.0;        // Bandabstand (Std.-Abw.)
input double          InpC_AdxMax          = 25.0;       // ueber diesem ADX kein Trade
input double          InpC_SlAtrBuffer     = 0.5;        // Stop-Puffer hinter Extrem (x ATR)
input double          InpC_MinTargetAtr    = 1.0;        // Mindestabstand zum VWAP (x ATR)
input bool            InpC_CloseAtEnd      = true;       // bei Session-Ende schliessen

input group "=== Modul D: Sweep-Reversal (Krypto) ==="
input bool            InpD_Enabled         = false;      // Modul D aktiv
input string          InpD_Symbol          = "BTCUSD";   // Symbol
input ENUM_TIMEFRAMES InpD_TF              = PERIOD_M15; // Timeframe
input double          InpD_RiskPct         = 0.5;        // Risiko je Trade (%)
input double          InpD_MinSweepAtr     = 0.10;       // Mindest-Ueberschreitung (x ATR)
input double          InpD_MaxSweepAtr     = 1.00;       // max. Ueberschreitung, sonst Ausbruch (x ATR)
input double          InpD_SlBufferAtr     = 0.30;       // Stop-Puffer hinter Sweep-Extrem (x ATR)
input double          InpD_RR              = 2.0;        // Take-Profit = x Risiko
input double          InpD_AdxMax          = 30.0;       // ueber diesem ADX kein Trade (0 = aus)
input bool            InpD_RequireCloseBack = true;       // Schlusskurs muss zurueck unter/ueber Niveau

input group "=== Modul E: Momentum-Pullback (Krypto) ==="
input bool            InpE_Enabled         = false;      // Modul E aktiv
input string          InpE_Symbol          = "BTCUSD";   // Symbol
input ENUM_TIMEFRAMES InpE_TF              = PERIOD_M15; // Einstiegs-Timeframe
input ENUM_TIMEFRAMES InpE_HTF             = PERIOD_H4;  // Trend-Timeframe (muss groesser sein)
input double          InpE_RiskPct         = 0.5;        // Risiko je Trade (%)
input int             InpE_HtfEmaPeriod    = 50;         // EMA-Periode auf dem Trend-TF
input int             InpE_PullbackEma     = 20;         // EMA-Periode auf dem Einstiegs-TF
input double          InpE_SlBufferAtr     = 0.5;        // Stop-Puffer (x ATR)
input double          InpE_RR              = 2.5;        // Take-Profit = x Risiko
input double          InpE_MinTrendSlopeAtr = 0.5;       // Mindest-EMA-Steigung (x ATR, 0 = aus)

input group "=== Modul F: Quiet-Range-Fade (FX) ==="
input bool            InpF_Enabled         = false;      // Modul F aktiv
input string          InpF_Symbol          = "EURUSD";   // Symbol
input ENUM_TIMEFRAMES InpF_TF              = PERIOD_M15; // Timeframe
input double          InpF_RiskPct         = 0.5;        // Risiko je Trade (%)
input int             InpF_QuietFromHour   = 1;          // ruhiges Fenster ab (Serverzeit, Stunde)
input int             InpF_QuietToHour     = 7;          // ruhiges Fenster bis (Serverzeit, Stunde)
input double          InpF_BbDeviation     = 2.0;        // Bollinger-Band-Abweichung
input double          InpF_MaxOpenDistAtr  = 0.5;        // Trendtag-Filter: Abstand zur Tageseroeffnung
input double          InpF_MaxAtrRatio     = 1.5;        // Volatilitaetsschub-Filter
input bool            InpF_TargetMiddle    = true;       // Ziel = Mittelband statt Rendite-Vielfaches

input group "=== Modul G: Month-End-Flow (FX) - spekulativ ==="
input bool            InpG_Enabled         = false;      // Modul G aktiv
input string          InpG_Symbol          = "EURUSD";   // Symbol
input ENUM_TIMEFRAMES InpG_TF              = PERIOD_M15; // Timeframe
input double          InpG_RiskPct         = 0.3;        // Risiko je Trade (%), niedriger wg. Unsicherheit
input int             InpG_DaysBeforeEnd   = 2;          // aktive Handelstage vor Monatsende
input int             InpG_EntryHour       = 15;          // Einstiegsfenster ab (Serverzeit, Stunde)
input int             InpG_LookbackDays    = 10;         // Trendrichtung ueber wie viele Tage
input double          InpG_SlAtrMult       = 1.5;        // Stop = x ATR
input double          InpG_RR              = 2.0;        // Take-Profit = x Risiko
input bool            InpG_FadeExtremeMonth = false;     // sehr starke Monate gegenlaeufig handeln

//+------------------------------------------------------------------+
//| Globale Objekte                                                   |
//+------------------------------------------------------------------+
CRiskManager    g_risk;
CExecutor       g_exec;
CJournal        g_journal;
CStrategyBase  *g_modules[];
datetime        g_start_time = 0;

//--- Magic-Offsets: pro Modul fest, damit Positionen eindeutig
//--- zuordenbar bleiben. Niemals nachtraeglich aendern, solange
//--- Positionen offen sind.
#define MAGIC_OFFSET_A 1
#define MAGIC_OFFSET_B 2
#define MAGIC_OFFSET_C 3
#define MAGIC_OFFSET_D 4
#define MAGIC_OFFSET_E 5
#define MAGIC_OFFSET_F 6
#define MAGIC_OFFSET_G 7

//+------------------------------------------------------------------+
void AddModule(CStrategyBase *m)
  {
   int n = ArraySize(g_modules);
   ArrayResize(g_modules, n + 1);
   g_modules[n] = m;
  }

//+------------------------------------------------------------------+
bool BuildModules()
  {
   //--- Modul A: Donchian-Breakout
   if(InpA_Enabled)
     {
      CDonchianBreakout *a = new CDonchianBreakout(InpMagicBase + MAGIC_OFFSET_A,
                                                   InpA_Symbol, InpA_TF);
      a.SetParams(InpA_ChannelPeriod, InpA_AtrPeriod, InpA_AtrAvgPeriod,
                  InpA_AtrMinFactor, InpA_TrendPeriod, InpA_SlAtrMult,
                  InpA_RR, InpA_CooldownBars);
      a.SetRiskPct(InpA_RiskPct);
      a.SetMaxTradesPerDay(InpA_MaxTradesDay);
      a.SetGroup(CSymbolUtils::GuessGroup(InpA_Symbol));
      a.SetTrailing(InpA_UseTrail, InpA_TrailStartR, InpA_TrailDistR);
      AddModule(a);
     }

   //--- Modul B: Session-Range-Breakout
   if(InpB_Enabled)
     {
      CSessionRangeBreakout *b = new CSessionRangeBreakout(InpMagicBase + MAGIC_OFFSET_B,
                                                           InpB_Symbol, InpB_TF);
      b.SetRangeWindow(InpB_RangeFromHour * 60, InpB_RangeToHour * 60);
      b.SetParams(14, InpB_MinRangeAtr, InpB_MaxRangeAtr, InpB_SlRangeFraction,
                  0.8, 3.0, InpB_MaxExtensionAtr, InpB_RR, InpB_OneDirOnly);
      b.SetRiskPct(InpB_RiskPct);
      b.SetSession(InpB_TradeFromHour * 60, InpB_TradeToHour * 60, false);
      b.SetGroup(CSymbolUtils::GuessGroup(InpB_Symbol));
      AddModule(b);
     }

   //--- Modul C: VWAP-Reversion
   if(InpC_Enabled)
     {
      CVwapReversion *c = new CVwapReversion(InpMagicBase + MAGIC_OFFSET_C,
                                             InpC_Symbol, InpC_TF);
      c.SetParams(InpC_BandMult, 14, 14, InpC_AdxMax, InpC_SlAtrBuffer, 20,
                  InpC_MinTargetAtr, 3.0);
      c.SetRiskPct(InpC_RiskPct);
      c.SetMaxTradesPerDay(InpC_MaxTradesDay);
      c.SetSession(InpC_TradeFromMin, InpC_TradeToMin, InpC_CloseAtEnd);
      c.SetGroup(CSymbolUtils::GuessGroup(InpC_Symbol));
      AddModule(c);
     }

   //--- Modul D: Sweep-Reversal
   if(InpD_Enabled)
     {
      CSweepReversal *d = new CSweepReversal(InpMagicBase + MAGIC_OFFSET_D,
                                             InpD_Symbol, InpD_TF);
      d.SetParams(14, InpD_MinSweepAtr, InpD_MaxSweepAtr, InpD_SlBufferAtr,
                  InpD_RR, InpD_AdxMax, 14, InpD_RequireCloseBack);
      d.SetRiskPct(InpD_RiskPct);
      d.SetGroup(CSymbolUtils::GuessGroup(InpD_Symbol));
      AddModule(d);
     }

   //--- Modul E: Momentum-Pullback
   if(InpE_Enabled)
     {
      CMomentumPullback *e = new CMomentumPullback(InpMagicBase + MAGIC_OFFSET_E,
                                                    InpE_Symbol, InpE_TF);
      e.SetParams(InpE_HTF, InpE_HtfEmaPeriod, InpE_PullbackEma, 14, 45.0, 55.0,
                  14, InpE_SlBufferAtr, InpE_RR, 6, InpE_MinTrendSlopeAtr);
      e.SetRiskPct(InpE_RiskPct);
      e.SetGroup(CSymbolUtils::GuessGroup(InpE_Symbol));
      AddModule(e);
     }

   //--- Modul F: Quiet-Range-Fade
   if(InpF_Enabled)
     {
      CQuietRangeFade *f = new CQuietRangeFade(InpMagicBase + MAGIC_OFFSET_F,
                                               InpF_Symbol, InpF_TF);
      f.SetParams(20, InpF_BbDeviation, 14, 0.5, InpF_MaxOpenDistAtr,
                  InpF_MaxAtrRatio, 50, 0.6, 2.5, InpF_TargetMiddle, 1.5);
      f.SetRiskPct(InpF_RiskPct);
      f.SetSession(InpF_QuietFromHour * 60, InpF_QuietToHour * 60, true);
      f.SetGroup(CSymbolUtils::GuessGroup(InpF_Symbol));
      AddModule(f);
     }

   //--- Modul G: Month-End-Flow (spekulativ)
   if(InpG_Enabled)
     {
      CMonthEndFlow *g = new CMonthEndFlow(InpMagicBase + MAGIC_OFFSET_G,
                                           InpG_Symbol, InpG_TF);
      g.SetParams(InpG_DaysBeforeEnd, InpG_EntryHour, 0, InpG_LookbackDays,
                  14, InpG_SlAtrMult, InpG_RR, InpG_FadeExtremeMonth, 2.0);
      g.SetRiskPct(InpG_RiskPct);
      g.SetGroup(CSymbolUtils::GuessGroup(InpG_Symbol));
      AddModule(g);
     }

   return(ArraySize(g_modules) > 0);
  }

//+------------------------------------------------------------------+
void UpdatePanel()
  {
   if(!InpShowPanel || MQLInfoInteger(MQL_OPTIMIZATION))
      return;

   string txt = "Nexus [" + InpInstanceId + "]\n";
   txt += "-------------------------------------------\n";
   txt += g_risk.StatusLine() + "\n";
   txt += StringFormat("Tagesstart-Equity: %.2f | aktuell: %.2f\n",
                       g_risk.DayStartEquity(), AccountInfoDouble(ACCOUNT_EQUITY));
   txt += "-------------------------------------------\n";

   for(int i = 0; i < ArraySize(g_modules); i++)
     {
      CStrategyBase *m = g_modules[i];
      txt += StringFormat("%-14s %-10s %-6s magic=%I64u\n",
                          m.Name(), m.SymbolName(),
                          m.Enabled() ? "aktiv" : "AUS",
                          m.Magic());
     }

   Comment(txt);
  }

//+------------------------------------------------------------------+
int OnInit()
  {
   CLogger::SetLevel(InpLogLevel);
   g_start_time = TimeCurrent();

   CLogger::Info("Nexus", "=== Start ===");

   if(!BuildModules())
     {
      CLogger::Error("Nexus", "Kein Modul aktiviert - im EA mindestens eines einschalten.");
      return(INIT_FAILED);
     }

   g_risk.Configure(InpMaxTotalRiskPct, InpMaxGroupRiskPct, InpMaxPositionsTotal,
                    InpMaxDailyLossPct, InpMaxTotalDdPct, InpMarginBuffer,
                    InpAllowMultiPerSym);

   if(!g_risk.Init(InpInstanceId))
      return(INIT_FAILED);

   g_exec.Configure(InpMaxRetries, InpSlippagePoints);
   g_journal.Init(InpInstanceId, InpJournalEnabled);

   //--- Doppelte Magic Numbers wuerden die Zuordnung von Positionen zu
   //--- Modulen zerstoeren - dann greift Trade-Management auf fremde
   //--- Positionen zu. Deshalb vor allem anderen pruefen.
   for(int i = 0; i < ArraySize(g_modules); i++)
      for(int k = i + 1; k < ArraySize(g_modules); k++)
         if(g_modules[i].Magic() == g_modules[k].Magic())
           {
            CLogger::Error("Nexus",
                           StringFormat("Magic %I64u doppelt vergeben (%s / %s)",
                                        g_modules[i].Magic(),
                                        g_modules[i].Name(), g_modules[k].Name()));
            return(INIT_FAILED);
           }

   //--- Module beim Risiko-Layer und beim Journal anmelden
   for(int i = 0; i < ArraySize(g_modules); i++)
     {
      g_risk.RegisterModule(g_modules[i].Magic(), g_modules[i].Group());
      g_journal.RegisterModule(g_modules[i].Magic(), g_modules[i].Name());
     }

   int ready = 0;
   for(int i = 0; i < ArraySize(g_modules); i++)
      if(g_modules[i].Init(GetPointer(g_risk), GetPointer(g_exec), GetPointer(g_journal)))
         ready++;

   if(ready == 0)
     {
      CLogger::Error("Nexus", "Kein Modul konnte initialisiert werden.");
      return(INIT_FAILED);
     }

   CLogger::Info("Nexus",
                 StringFormat("%d von %d Modulen bereit | Risiko gesamt %.2f%% / Gruppe %.2f%%",
                              ready, ArraySize(g_modules),
                              InpMaxTotalRiskPct, InpMaxGroupRiskPct));

   if(ArraySize(g_modules) > 1 && !MQLInfoInteger(MQL_TESTER))
      CLogger::Warn("Nexus",
                    "Mehrere Module gleichzeitig aktiv. Das ist erst sinnvoll, wenn "
                    "jedes einzeln getestet und auf Demo bestaetigt wurde.");

   UpdatePanel();
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   for(int i = 0; i < ArraySize(g_modules); i++)
     {
      if(CheckPointer(g_modules[i]) != POINTER_INVALID)
        {
         g_modules[i].Deinit();
         delete g_modules[i];
        }
     }
   ArrayFree(g_modules);

   if(!MQLInfoInteger(MQL_OPTIMIZATION))
      g_journal.PrintSummary(g_start_time);

   Comment("");
   CLogger::Info("Nexus", StringFormat("=== Ende (reason=%d) ===", reason));
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   //--- Reihenfolge ist bewusst: erst die globale Bremse aktualisieren,
   //--- dann duerfen die Module ueberhaupt fragen.
   g_risk.Update();

   for(int i = 0; i < ArraySize(g_modules); i++)
      g_modules[i].Process();

   g_journal.MaybeWriteDailySnapshot();

   static datetime last_panel = 0;
   if(TimeCurrent() != last_panel)
     {
      last_panel = TimeCurrent();
      UpdatePanel();
     }
  }

//+------------------------------------------------------------------+
//| Automatisches Optimierungs-Kriterium                              |
//+------------------------------------------------------------------+
//  Wird NUR im Tester aufgerufen, nach jedem einzelnen Optimierungs-
//  Durchlauf. Zweck: Ohne diese Funktion sortiert der MT5-Optimizer per
//  Default nach Netto-Gewinn ("Balance") - dabei landen die
//  ueberangepassten Ausreisser (wenige Trades, riesiger Drawdown, ein
//  Gluecks-Trade traegt alles) ganz oben, und man muesste jeden
//  einzelnen der oft tausenden Durchlaeufe von Hand aufmachen, um das
//  zu bemerken.
//
//  Mit dieser Funktion UND der Einstellung "Custom max" im Reiter
//  "Einstellungen" des Testers (Feld "Optimierung") sortiert der
//  Optimizer stattdessen nach CStats::RobustnessScore(): Kandidaten
//  mit zu wenigen Trades, zu schwacher Profit Factor oder zu hohem
//  Drawdown werden automatisch auf 0 gesetzt und fallen ans Ende der
//  Ergebnisliste. Uebrig bleiben nur die Durchlaeufe, die es ueberhaupt
//  wert sind, sich manuell anzusehen.
//
//  Ersetzt NICHT die eigentliche Validierung (Walk-Forward, Demo) -
//  filtert nur die offensichtlichen Fehlschlaege automatisch heraus,
//  bevor ueberhaupt ein Mensch draufschaut.
//+------------------------------------------------------------------+
double OnTester()
  {
   if(ArraySize(g_modules) == 0)
      return(0.0);

   ulong magics[];
   ArrayResize(magics, ArraySize(g_modules));
   for(int i = 0; i < ArraySize(g_modules); i++)
      magics[i] = g_modules[i].Magic();

   SRunStats stats;
   if(!CStats::Compute(0, TimeCurrent() + 86400, magics, stats))
      return(0.0);

   double score = CStats::RobustnessScore(stats, InpOptMinTrades,
                                          InpOptMinProfitFactor, InpOptMaxDdPct);

   //--- Landet im Optimierungs-Report als eigene Spalte "Custom" -
   //--- damit bei einem 0.0-Score direkt sichtbar ist, welches
   //--- Mindestkriterium gerissen wurde, statt nur "Score=0" zu sehen.
   if(score <= 0.0)
      PrintFormat("[OnTester] Score=0 | Trades=%d (min %d) PF=%.2f (min %.2f) DD=%.2f%% (max %.2f%%) NettoGewinn=%.2f",
                  stats.trades, InpOptMinTrades, stats.profit_factor, InpOptMinProfitFactor,
                  stats.max_dd_pct, InpOptMaxDdPct, stats.net_profit);

   return(score);
  }
//+------------------------------------------------------------------+
