//+------------------------------------------------------------------+
//|                                                 StrategyBase.mqh |
//|      Nexus Framework - Basisklasse fuer alle Strategiemodule      |
//+------------------------------------------------------------------+
//  Ein Modul liefert AUSSCHLIESSLICH ein Signal (Richtung, SL, TP).
//  Positionsgroesse, Freigabe und Ausfuehrung liegen bewusst ausserhalb.
//  Dadurch bleibt jedes Modul einzeln testbar und einzeln abschaltbar -
//  und der Optimizer kann nicht die Mischung ueberanpassen.
//
//  WICHTIG fuer Backtests: Module lesen grundsaetzlich Bar-Index 1
//  (die letzte ABGESCHLOSSENE Bar). Index 0 laeuft noch und wuerde
//  Lookahead-Bias erzeugen - der haeufigste Grund fuer Backtests, die
//  im Test glaenzen und live zusammenbrechen.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_STRATEGYBASE_MQH
#define NEXUS_STRATEGYBASE_MQH

#include "Types.mqh"
#include "Logger.mqh"
#include "SymbolUtils.mqh"
#include "RiskManager.mqh"
#include "Executor.mqh"
#include "Journal.mqh"

class CStrategyBase
  {
protected:
   //--- Identitaet
   string            m_name;
   ulong             m_magic;
   string            m_symbol;
   ENUM_TIMEFRAMES   m_tf;
   bool              m_enabled;
   ENUM_RISK_GROUP   m_group;

   //--- Risiko- und Frequenzgrenzen des Moduls
   double            m_risk_pct;
   int               m_max_positions;
   int               m_max_trades_per_day;
   double            m_max_spread_price;      // 0 = keine Pruefung

   //--- Handelsfenster in SERVERZEIT (Minuten seit Mitternacht)
   int               m_session_from_min;
   int               m_session_to_min;
   bool              m_close_at_session_end;

   //--- Positionsmanagement in R-Vielfachen (R = initialer Stop-Abstand)
   bool              m_use_breakeven;
   double            m_be_trigger_r;
   double            m_be_offset_r;
   bool              m_use_trail;
   double            m_trail_start_r;
   double            m_trail_distance_r;

   //--- Laufzeitzustand
   datetime          m_last_bar_time;
   datetime          m_day;
   int               m_trades_today;
   SPositionState    m_pos[];

   //--- Infrastruktur (gehoert dem EA, nicht dem Modul)
   CRiskManager     *m_risk;
   CExecutor        *m_exec;
   CJournal         *m_journal;

   //--------------------------------------------------------------//
   //  Hilfen fuer abgeleitete Klassen                              //
   //--------------------------------------------------------------//

   bool              NewBar()
     {
      datetime bt = iTime(m_symbol, m_tf, 0);
      if(bt == 0)
         return(false);
      if(bt == m_last_bar_time)
         return(false);
      m_last_bar_time = bt;
      return(true);
     }

   void              ResetDayIfNeeded()
     {
      datetime today = DayStart(TimeCurrent());
      if(today != m_day)
        {
         m_day          = today;
         m_trades_today = 0;
        }
     }

   bool              InSession() const
     {
      return(InMinuteWindow(MinutesOfDay(TimeCurrent()), m_session_from_min, m_session_to_min));
     }

   bool              SpreadOk() const
     {
      if(m_max_spread_price <= 0.0)
         return(true);
      return(CSymbolUtils::SpreadPrice(m_symbol) <= m_max_spread_price);
     }

   //--- Aktueller Positionsstand dieses Moduls
   int               OpenCount() const
     {
      int cnt = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) == m_magic)
            cnt++;
        }
      return(cnt);
     }

   //--- Zustandsliste mit den tatsaechlich offenen Positionen abgleichen.
   //--- Ueberlebt Terminal-Neustarts: was fehlt, wird rekonstruiert.
   void              SyncPositions()
     {
      SPositionState fresh[];

      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;

         SPositionState st;
         st.ticket = ticket;
         st.entry  = PositionGetDouble(POSITION_PRICE_OPEN);

         bool known = false;
         for(int k = 0; k < ArraySize(m_pos); k++)
            if(m_pos[k].ticket == ticket)
              {
               st = m_pos[k];
               known = true;
               break;
              }

         if(!known)
           {
            //--- Rekonstruktion nach Neustart
            double sl  = PositionGetDouble(POSITION_SL);
            long   typ = PositionGetInteger(POSITION_TYPE);
            bool   is_buy = (typ == POSITION_TYPE_BUY);

            bool sl_at_or_beyond_entry = is_buy ? (sl >= st.entry) : (sl > 0.0 && sl <= st.entry);

            if(sl > 0.0 && !sl_at_or_beyond_entry)
              {
               st.init_risk  = MathAbs(st.entry - sl);
               st.be_applied = false;
              }
            else
              {
               //--- SL steht bereits auf/hinter Entry: das urspruengliche R
               //--- ist nicht mehr rekonstruierbar. Trailing wird fuer
               //--- diese Position deaktiviert statt geraten.
               st.init_risk  = 0.0;
               st.be_applied = true;
               CLogger::Warn(m_name,
                             StringFormat("Ticket %I64u uebernommen, initiales R unbekannt - "
                                          "Trailing fuer diese Position aus.", ticket));
              }
           }

         int n = ArraySize(fresh);
         ArrayResize(fresh, n + 1);
         fresh[n] = st;
        }

      ArrayResize(m_pos, ArraySize(fresh));
      for(int i = 0; i < ArraySize(fresh); i++)
         m_pos[i] = fresh[i];
     }

   //--- Break-Even und Trailing, beides in R-Vielfachen gerechnet
   void              ManageOpenPositions()
     {
      if(!m_use_breakeven && !m_use_trail && !m_close_at_session_end)
         return;

      for(int i = 0; i < ArraySize(m_pos); i++)
        {
         ulong ticket = m_pos[i].ticket;
         if(!PositionSelectByTicket(ticket))
            continue;

         bool   is_buy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
         double entry  = m_pos[i].entry;
         double risk   = m_pos[i].init_risk;
         double cur_sl = PositionGetDouble(POSITION_SL);
         double price  = is_buy
                         ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                         : SymbolInfoDouble(m_symbol, SYMBOL_ASK);

         if(m_close_at_session_end && !InSession())
           {
            m_exec.ClosePosition(ticket, "Session-Ende");
            continue;
           }

         if(risk <= 0.0)
            continue;                       // R unbekannt -> nicht anfassen

         double r_now = (is_buy ? (price - entry) : (entry - price)) / risk;

         //--- Break-Even
         if(m_use_breakeven && !m_pos[i].be_applied && r_now >= m_be_trigger_r)
           {
            double new_sl = is_buy
                            ? entry + m_be_offset_r * risk
                            : entry - m_be_offset_r * risk;

            bool improves = is_buy ? (new_sl > cur_sl) : (new_sl < cur_sl || cur_sl == 0.0);
            if(improves && m_exec.ModifyStops(ticket, new_sl, 0.0))
              {
               m_pos[i].be_applied = true;
               CLogger::Info(m_name,
                             StringFormat("Break-Even gesetzt ticket=%I64u bei %.2fR", ticket, r_now));
              }
            continue;
           }

         //--- Trailing
         if(m_use_trail && r_now >= m_trail_start_r)
           {
            double new_sl = is_buy
                            ? price - m_trail_distance_r * risk
                            : price + m_trail_distance_r * risk;

            bool improves = is_buy ? (new_sl > cur_sl) : (new_sl < cur_sl || cur_sl == 0.0);
            if(improves)
               m_exec.ModifyStops(ticket, new_sl, 0.0);
           }
        }
     }

   //--- Signal in eine echte Order ueberfuehren (ueber den RiskManager)
   bool              TryEnter(const SSignal &sig)
     {
      double entry = (sig.dir == SIGNAL_BUY)
                     ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                     : SymbolInfoDouble(m_symbol, SYMBOL_BID);

      if(entry <= 0.0)
         return(false);

      //--- Plausibilitaet: der Stop muss auf der richtigen Seite liegen
      if((sig.dir == SIGNAL_BUY  && sig.sl >= entry) ||
         (sig.dir == SIGNAL_SELL && sig.sl <= entry))
        {
         CLogger::Warn(m_name,
                       StringFormat("Signal verworfen: SL %.5f liegt falsch zum Preis %.5f",
                                    sig.sl, entry));
         return(false);
        }

      ENUM_REJECT_REASON reason = REJECT_NONE;
      double lots = m_risk.Approve(m_symbol, sig.dir, entry, sig.sl, sig.tp,
                                   m_magic, m_risk_pct, m_max_positions, reason);

      if(lots <= 0.0)
        {
         CLogger::Info(m_name,
                       StringFormat("Signal %s abgelehnt: %s",
                                    (sig.dir == SIGNAL_BUY) ? "BUY" : "SELL",
                                    RejectReasonToString(reason)));
         if(CheckPointer(m_journal) != POINTER_INVALID)
            m_journal.LogReject(m_name, m_symbol, sig.dir, reason);
         return(false);
        }

      string comment = StringFormat("%s|%s", m_name, sig.tag);
      ulong ticket = m_exec.OpenPosition(m_symbol, sig.dir, lots, sig.sl, sig.tp, m_magic, comment);

      if(ticket == 0)
         return(false);

      m_trades_today++;

      if(CheckPointer(m_journal) != POINTER_INVALID)
         m_journal.LogEntry(m_name, m_symbol, sig.dir, lots, entry, sig.sl, sig.tp, sig.tag, ticket);

      //--- Erfasst das initiale R aus dem TATSAECHLICHEN Fuellpreis und
      //--- dem gesetzten Stop - nicht aus dem angefragten Preis. Bei
      //--- Slippage weicht beides voneinander ab.
      SyncPositions();

      OnEntryFilled(sig);
      return(true);
     }

   //--------------------------------------------------------------//
   //  Von abgeleiteten Klassen zu implementieren                   //
   //--------------------------------------------------------------//

   //--- Indikator-Handles anlegen
   virtual bool      OnInitModule() { return(true); }
   //--- Handles freigeben
   virtual void      OnDeinitModule() { }
   //--- Signalpruefung, wird NUR bei neuer abgeschlossener Bar gerufen
   virtual bool      CheckSignal(SSignal &signal) { return(false); }
   //--- Wird NUR nach einer tatsaechlich ausgefuehrten Order gerufen.
   //--- Modulinterne Sperren (Cooldown, "einmal pro Tag") gehoeren hierhin
   //--- und NICHT in CheckSignal: ein vom RiskManager abgelehntes Signal
   //--- darf das Modul nicht fuer den Rest des Tages blockieren.
   virtual void      OnEntryFilled(const SSignal &signal) { }

public:
                     CStrategyBase(const string name,
                                   const ulong magic,
                                   const string symbol,
                                   const ENUM_TIMEFRAMES tf)
     {
      m_name                 = name;
      m_magic                = magic;
      m_symbol               = symbol;
      m_tf                   = tf;
      m_enabled              = true;
      m_group                = RISK_GROUP_OTHER;

      m_risk_pct             = 0.5;
      m_max_positions        = 1;
      m_max_trades_per_day   = 2;
      m_max_spread_price     = 0.0;

      m_session_from_min     = 0;
      m_session_to_min       = 0;
      m_close_at_session_end = false;

      m_use_breakeven        = true;
      m_be_trigger_r         = 1.0;
      m_be_offset_r          = 0.05;
      m_use_trail            = false;
      m_trail_start_r        = 1.5;
      m_trail_distance_r     = 1.0;

      m_last_bar_time        = 0;
      m_day                  = 0;
      m_trades_today         = 0;

      m_risk                 = NULL;
      m_exec                 = NULL;
      m_journal              = NULL;
     }

   virtual          ~CStrategyBase() { }

   //--- Konfiguration
   void              SetEnabled(const bool v)                 { m_enabled = v; }
   void              SetRiskPct(const double v)               { m_risk_pct = v; }
   void              SetMaxPositions(const int v)             { m_max_positions = v; }
   void              SetMaxTradesPerDay(const int v)          { m_max_trades_per_day = v; }
   void              SetMaxSpreadPrice(const double v)        { m_max_spread_price = v; }
   void              SetGroup(const ENUM_RISK_GROUP g)        { m_group = g; }
   void              SetSession(const int from_min, const int to_min, const bool close_at_end)
     {
      m_session_from_min     = from_min;
      m_session_to_min       = to_min;
      m_close_at_session_end = close_at_end;
     }
   void              SetBreakeven(const bool use, const double trigger_r, const double offset_r)
     {
      m_use_breakeven = use;
      m_be_trigger_r  = trigger_r;
      m_be_offset_r   = offset_r;
     }
   void              SetTrailing(const bool use, const double start_r, const double distance_r)
     {
      m_use_trail        = use;
      m_trail_start_r    = start_r;
      m_trail_distance_r = distance_r;
     }

   //--- Abfragen
   string            Name()       const { return(m_name); }
   ulong             Magic()      const { return(m_magic); }
   //--- bewusst nicht "Symbol()": das wuerde die gleichnamige
   //--- MQL5-Standardfunktion innerhalb der Klasse verdecken
   string            SymbolName() const { return(m_symbol); }
   bool              Enabled()    const { return(m_enabled); }
   ENUM_RISK_GROUP   Group()      const { return(m_group); }

   //--- Lebenszyklus
   bool              Init(CRiskManager *risk, CExecutor *exec, CJournal *journal)
     {
      m_risk    = risk;
      m_exec    = exec;
      m_journal = journal;

      if(!m_enabled)
         return(true);

      if(!CSymbolUtils::Ensure(m_symbol))
        {
         m_enabled = false;
         return(false);
        }

      //--- Wartet auf Kursdaten des Symbols. Bei Multi-Symbol-Betrieb
      //--- sind die Reihen beim ersten Tick oft noch nicht geladen.
      if(Bars(m_symbol, m_tf) < 100)
         CLogger::Warn(m_name,
                       StringFormat("%s %s: erst %d Bars verfuegbar - Modul startet, "
                                    "sobald genug Historie da ist.",
                                    m_symbol, EnumToString(m_tf), Bars(m_symbol, m_tf)));

      if(!OnInitModule())
        {
         CLogger::Error(m_name, "OnInitModule fehlgeschlagen - Modul deaktiviert");
         m_enabled = false;
         return(false);
        }

      //--- Nicht auf der ersten, halbfertigen Bar feuern
      m_last_bar_time = iTime(m_symbol, m_tf, 0);
      m_day           = DayStart(TimeCurrent());

      SyncPositions();

      CLogger::Info(m_name,
                    StringFormat("bereit | %s %s magic=%I64u Risiko=%.2f%% Gruppe=%s",
                                 m_symbol, EnumToString(m_tf), m_magic,
                                 m_risk_pct, RiskGroupToString(m_group)));
      return(true);
     }

   void              Deinit()
     {
      OnDeinitModule();
     }

   //--- Wird vom EA bei jedem Tick gerufen
   void              Process()
     {
      if(!m_enabled)
         return;

      ResetDayIfNeeded();
      SyncPositions();
      ManageOpenPositions();

      if(!NewBar())
         return;

      if(m_max_trades_per_day > 0 && m_trades_today >= m_max_trades_per_day)
         return;

      if(OpenCount() >= m_max_positions)
         return;

      if(!InSession())
         return;

      if(!SpreadOk())
        {
         CLogger::Debug(m_name,
                        StringFormat("Bar uebersprungen: Spread %.5f > Limit %.5f",
                                     CSymbolUtils::SpreadPrice(m_symbol), m_max_spread_price));
         return;
        }

      SSignal sig;
      if(!CheckSignal(sig))
         return;

      if(!sig.IsValid())
        {
         CLogger::Warn(m_name, "CheckSignal lieferte ein unvollstaendiges Signal (SL fehlt)");
         return;
        }

      TryEnter(sig);
     }
  };

#endif // NEXUS_STRATEGYBASE_MQH
//+------------------------------------------------------------------+
