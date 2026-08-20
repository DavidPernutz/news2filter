//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|   Nexus Framework - globaler Risiko-Layer ueber ALLE Module       |
//+------------------------------------------------------------------+
//  Zweck: Der einzige Grund, mehrere Strategien in einen EA zu packen.
//  Einzelne EAs wissen nichts voneinander - drei Module koennen dann
//  gleichzeitig long Nasdaq gehen und niemand merkt die dreifache
//  Exposure. Diese Klasse ist die gemeinsame Bremse:
//    - Risiko pro Trade   (Positionsgroesse statt Bauchgefuehl)
//    - Risiko gesamt      (Summe aller offenen Stops)
//    - Risiko pro Gruppe  (Korrelations-Deckel: FX/Krypto/Index/...)
//    - Tagesverlust-Stop  (ueberlebt Terminal-Neustart)
//    - Gesamt-Drawdown    (harter Not-Aus)
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_RISKMANAGER_MQH
#define NEXUS_RISKMANAGER_MQH

#include "Types.mqh"
#include "Logger.mqh"
#include "SymbolUtils.mqh"

//--- Momentaufnahme der offenen Exposure, einmal pro Pruefung aufgebaut
struct SRiskSnapshot
  {
   double            risk_total;                    // Kontowaehrung
   double            risk_group[RISK_GROUP_COUNT];
   int               positions_total;
   bool              unprotected;                   // Position ohne SL gefunden

                     SRiskSnapshot() { Reset(); }
   void              Reset()
     {
      risk_total      = 0.0;
      positions_total = 0;
      unprotected     = false;
      ArrayInitialize(risk_group, 0.0);
     }
  };

class CRiskManager
  {
private:
   //--- Konfiguration
   double            m_max_total_risk_pct;
   double            m_max_group_risk_pct;
   int               m_max_positions_total;
   double            m_max_daily_loss_pct;
   double            m_max_total_dd_pct;
   double            m_margin_buffer;
   bool              m_allow_multiple_per_symbol;

   //--- registrierte Module (Magic -> Gruppe)
   ulong             m_magics[];
   ENUM_RISK_GROUP   m_groups[];

   //--- Tages- und Drawdown-Zustand
   datetime          m_current_day;
   double            m_day_start_equity;
   double            m_peak_equity;
   bool              m_daily_halt;
   bool              m_hard_halt;

   string            m_gv_prefix;

   //--- Basis fuer die Risikoberechnung: bewusst das Minimum aus Balance
   //--- und Equity. Im Drawdown schrumpft die Positionsgroesse dadurch
   //--- automatisch mit, statt das Risiko konstant hoch zu halten.
   double            RiskBase() const
     {
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
      return(MathMin(bal, eq));
     }

   int               GroupIndexOf(const ulong magic) const
     {
      for(int i = 0; i < ArraySize(m_magics); i++)
         if(m_magics[i] == magic)
            return((int)m_groups[i]);
      return((int)RISK_GROUP_OTHER);
     }

   bool              IsOurMagic(const ulong magic) const
     {
      for(int i = 0; i < ArraySize(m_magics); i++)
         if(m_magics[i] == magic)
            return(true);
      return(false);
     }

   //--- GlobalVariables ueberleben Terminal-Neustarts. Ohne das waere der
   //--- Tagesverlust-Stop nach einem Neustart wirkungslos - genau dann,
   //--- wenn er am wichtigsten ist.
   void              StatePersist()
     {
      GlobalVariableSet(m_gv_prefix + "day",       (double)m_current_day);
      GlobalVariableSet(m_gv_prefix + "day_eq",    m_day_start_equity);
      GlobalVariableSet(m_gv_prefix + "peak_eq",   m_peak_equity);
      GlobalVariableSet(m_gv_prefix + "halt",      m_daily_halt ? 1.0 : 0.0);
      GlobalVariableSet(m_gv_prefix + "hard_halt", m_hard_halt  ? 1.0 : 0.0);
     }

   void              StateRestore()
     {
      if(GlobalVariableCheck(m_gv_prefix + "day"))
         m_current_day = (datetime)GlobalVariableGet(m_gv_prefix + "day");
      if(GlobalVariableCheck(m_gv_prefix + "day_eq"))
         m_day_start_equity = GlobalVariableGet(m_gv_prefix + "day_eq");
      if(GlobalVariableCheck(m_gv_prefix + "peak_eq"))
         m_peak_equity = GlobalVariableGet(m_gv_prefix + "peak_eq");
      if(GlobalVariableCheck(m_gv_prefix + "halt"))
         m_daily_halt = (GlobalVariableGet(m_gv_prefix + "halt") > 0.5);
      if(GlobalVariableCheck(m_gv_prefix + "hard_halt"))
         m_hard_halt = (GlobalVariableGet(m_gv_prefix + "hard_halt") > 0.5);
     }

public:
                     CRiskManager()
     {
      m_max_total_risk_pct        = 3.0;
      m_max_group_risk_pct        = 2.0;
      m_max_positions_total       = 4;
      m_max_daily_loss_pct        = 3.0;
      m_max_total_dd_pct          = 15.0;
      m_margin_buffer             = 3.0;
      m_allow_multiple_per_symbol = false;
      m_current_day               = 0;
      m_day_start_equity          = 0.0;
      m_peak_equity               = 0.0;
      m_daily_halt                = false;
      m_hard_halt                 = false;
      m_gv_prefix                 = "Nexus_";
     }

   void              Configure(const double max_total_risk_pct,
                               const double max_group_risk_pct,
                               const int    max_positions_total,
                               const double max_daily_loss_pct,
                               const double max_total_dd_pct,
                               const double margin_buffer,
                               const bool   allow_multiple_per_symbol)
     {
      m_max_total_risk_pct        = max_total_risk_pct;
      m_max_group_risk_pct        = max_group_risk_pct;
      m_max_positions_total       = max_positions_total;
      m_max_daily_loss_pct        = max_daily_loss_pct;
      m_max_total_dd_pct          = max_total_dd_pct;
      m_margin_buffer             = margin_buffer;
      m_allow_multiple_per_symbol = allow_multiple_per_symbol;
     }

   bool              Init(const string instance_id)
     {
      //--- GlobalVariable-Namen sind auf 63 Zeichen begrenzt. Laengere
      //--- Namen wuerden stillschweigend fehlschlagen - und damit genau
      //--- den Tagesverlust-Stop aushebeln.
      string id = instance_id;
      if(StringLen(id) > 16)
         id = StringSubstr(id, 0, 16);

      m_gv_prefix = StringFormat("Nexus_%I64d_%s_", AccountInfoInteger(ACCOUNT_LOGIN), id);

      //--- Im Tester nie alten Zustand uebernehmen: das wuerde Laeufe
      //--- gegenseitig verfaelschen.
      if(!MQLInfoInteger(MQL_TESTER))
         StateRestore();

      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      datetime today = DayStart(TimeCurrent());

      if(m_current_day != today)
        {
         m_current_day      = today;
         m_day_start_equity = eq;
         m_daily_halt       = false;
        }
      if(m_peak_equity <= 0.0)
         m_peak_equity = eq;

      StatePersist();

      CLogger::Info("Risk",
                    StringFormat("init | Basis=%.2f Tagesstart=%.2f Peak=%.2f DayHalt=%s HardHalt=%s",
                                 RiskBase(), m_day_start_equity, m_peak_equity,
                                 m_daily_halt ? "JA" : "nein",
                                 m_hard_halt  ? "JA" : "nein"));
      return(true);
     }

   void              RegisterModule(const ulong magic, const ENUM_RISK_GROUP group)
     {
      int n = ArraySize(m_magics);
      ArrayResize(m_magics, n + 1);
      ArrayResize(m_groups, n + 1);
      m_magics[n] = magic;
      m_groups[n] = group;
     }

   //--- Einmal pro Tick: Tageswechsel, Tagesverlust-Stop, Not-Aus
   void              Update()
     {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      datetime today = DayStart(TimeCurrent());

      if(today != m_current_day)
        {
         m_current_day      = today;
         m_day_start_equity = eq;
         m_daily_halt       = false;
         CLogger::Info("Risk", StringFormat("neuer Handelstag | Startequity=%.2f", eq));
        }

      if(eq > m_peak_equity)
         m_peak_equity = eq;

      if(!m_daily_halt && m_max_daily_loss_pct > 0.0 && m_day_start_equity > 0.0)
        {
         double dd_day = (m_day_start_equity - eq) / m_day_start_equity * 100.0;
         if(dd_day >= m_max_daily_loss_pct)
           {
            m_daily_halt = true;
            CLogger::Warn("Risk",
                          StringFormat("TAGESVERLUST-STOP: -%.2f%% (Limit %.2f%%). "
                                       "Keine neuen Trades bis morgen.",
                                       dd_day, m_max_daily_loss_pct));
           }
        }

      if(!m_hard_halt && m_max_total_dd_pct > 0.0 && m_peak_equity > 0.0)
        {
         double dd_tot = (m_peak_equity - eq) / m_peak_equity * 100.0;
         if(dd_tot >= m_max_total_dd_pct)
           {
            m_hard_halt = true;
            CLogger::Error("Risk",
                           StringFormat("NOT-AUS: Gesamt-Drawdown -%.2f%% (Limit %.2f%%). "
                                        "EA nimmt keine neuen Trades mehr an - manuell pruefen.",
                                        dd_tot, m_max_total_dd_pct));
           }
        }

      StatePersist();
     }

   bool              IsHalted() const { return(m_daily_halt || m_hard_halt); }
   bool              IsHardHalted() const { return(m_hard_halt); }

   //--- Offene Exposure aller registrierten Module aufsummieren.
   //--- "Risiko" = tatsaechlicher Geldverlust bis zum aktuellen SL.
   void              BuildSnapshot(SRiskSnapshot &snap) const
     {
      snap.Reset();

      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;

         ulong magic = (ulong)PositionGetInteger(POSITION_MAGIC);
         if(!IsOurMagic(magic))
            continue;

         snap.positions_total++;

         string sym    = PositionGetString(POSITION_SYMBOL);
         double open   = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl     = PositionGetDouble(POSITION_SL);
         double volume = PositionGetDouble(POSITION_VOLUME);

         if(sl <= 0.0)
           {
            //--- Ohne SL ist das Risiko nach oben offen. Das darf im
            //--- Framework nicht vorkommen; wir blocken dann Neueinstiege.
            snap.unprotected = true;
            continue;
           }

         double dist = MathAbs(open - sl);
         double risk = CSymbolUtils::LossPerLot(sym, dist) * volume;

         snap.risk_total += risk;
         snap.risk_group[GroupIndexOf(magic)] += risk;
        }
     }

   int               CountPositions(const ulong magic) const
     {
      int cnt = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) == magic)
            cnt++;
        }
      return(cnt);
     }

   bool              SymbolHasPosition(const string symbol) const
     {
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC)))
            continue;
         if(PositionGetString(POSITION_SYMBOL) == symbol)
            return(true);
        }
      return(false);
     }

   //--- Zentrale Freigabe. Liefert die erlaubte Losgroesse oder 0 mit Grund.
   //--- Reihenfolge der Pruefungen ist bewusst: erst harte Sperren, dann
   //--- Budgets, dann Broker-Realitaet (Stops, Lot-Minimum, Margin).
   double            Approve(const string symbol,
                             const ENUM_SIGNAL_DIR dir,
                             const double entry,
                             const double sl,
                             const double tp,
                             const ulong  magic,
                             const double risk_pct,
                             const int    max_positions_module,
                             ENUM_REJECT_REASON &reason)
     {
      reason = REJECT_NONE;

      if(m_hard_halt || m_daily_halt)
        {
         reason = REJECT_DAILY_LOSS_STOP;
         return(0.0);
        }

      if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ||
         !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)   ||
         !AccountInfoInteger(ACCOUNT_TRADE_EXPERT)    ||
         !MQLInfoInteger(MQL_TRADE_ALLOWED))
        {
         reason = REJECT_TRADE_NOT_ALLOWED;
         return(0.0);
        }

      double stop_distance = MathAbs(entry - sl);
      if(stop_distance <= 0.0)
        {
         reason = REJECT_INVALID_STOPS;
         return(0.0);
        }

      SRiskSnapshot snap;
      BuildSnapshot(snap);

      if(snap.unprotected)
        {
         CLogger::Error("Risk", "Offene Position OHNE Stop-Loss gefunden - "
                                "keine neuen Einstiege, bis das bereinigt ist.");
         reason = REJECT_INVALID_STOPS;
         return(0.0);
        }

      if(snap.positions_total >= m_max_positions_total)
        {
         reason = REJECT_MAX_POSITIONS_TOTAL;
         return(0.0);
        }

      if(max_positions_module > 0 && CountPositions(magic) >= max_positions_module)
        {
         reason = REJECT_MAX_POSITIONS_MODULE;
         return(0.0);
        }

      if(!m_allow_multiple_per_symbol && SymbolHasPosition(symbol))
        {
         reason = REJECT_SYMBOL_ALREADY_OPEN;
         return(0.0);
        }

      //--- Budget: gewuenschtes Risiko gegen Rest-Budget kappen
      double base       = RiskBase();
      double want_money = base * risk_pct / 100.0;

      double cap_total  = base * m_max_total_risk_pct / 100.0;
      double free_total = cap_total - snap.risk_total;
      if(free_total <= 0.0)
        {
         reason = REJECT_TOTAL_RISK_CAP;
         return(0.0);
        }

      int    gidx       = GroupIndexOf(magic);
      double cap_group  = base * m_max_group_risk_pct / 100.0;
      double free_group = cap_group - snap.risk_group[gidx];
      if(free_group <= 0.0)
        {
         reason = REJECT_GROUP_RISK_CAP;
         return(0.0);
        }

      double allowed_money = MathMin(want_money, MathMin(free_total, free_group));

      if(allowed_money < want_money)
         CLogger::Info("Risk",
                       StringFormat("%s: Risiko gekappt %.2f -> %.2f (frei gesamt %.2f, frei Gruppe %s %.2f)",
                                    symbol, want_money, allowed_money,
                                    free_total, RiskGroupToString((ENUM_RISK_GROUP)gidx), free_group));

      if(!CSymbolUtils::StopsAreValid(symbol, dir, entry, sl, tp))
        {
         reason = REJECT_INVALID_STOPS;
         return(0.0);
        }

      double lots = CSymbolUtils::LotsForRisk(symbol, allowed_money, stop_distance);
      if(lots <= 0.0)
        {
         //--- Haeufigster Fall bei kleinem Konto: das Broker-Mindestlot
         //--- wuerde mehr riskieren als erlaubt. Bewusst kein Trade.
         reason = REJECT_LOT_BELOW_MIN;
         double min_lot   = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
         double min_risk  = CSymbolUtils::LossPerLot(symbol, stop_distance) * min_lot;
         CLogger::Warn("Risk",
                       StringFormat("%s: Mindestlot %.2f riskiert %.2f, erlaubt sind %.2f -> kein Trade",
                                    symbol, min_lot, min_risk, allowed_money));
         return(0.0);
        }

      if(!CSymbolUtils::MarginIsSufficient(symbol, dir, lots, m_margin_buffer))
        {
         reason = REJECT_MARGIN;
         return(0.0);
        }

      return(lots);
     }

   //--- Reporting
   double            DayStartEquity() const { return(m_day_start_equity); }
   double            PeakEquity()     const { return(m_peak_equity); }

   string            StatusLine() const
     {
      SRiskSnapshot snap;
      BuildSnapshot(snap);
      double base = RiskBase();
      double pct  = (base > 0.0) ? snap.risk_total / base * 100.0 : 0.0;

      string groups = "";
      for(int g = 0; g < RISK_GROUP_COUNT; g++)
         if(snap.risk_group[g] > 0.0)
            groups += StringFormat("%s=%.2f ",
                                   RiskGroupToString((ENUM_RISK_GROUP)g), snap.risk_group[g]);

      return(StringFormat("Pos=%d Risiko=%.2f (%.2f%% von %.2f) %s%s",
                          snap.positions_total, snap.risk_total, pct, base,
                          groups,
                          m_hard_halt ? "[NOT-AUS]" : (m_daily_halt ? "[TAGESSTOP]" : "")));
     }
  };

#endif // NEXUS_RISKMANAGER_MQH
//+------------------------------------------------------------------+
