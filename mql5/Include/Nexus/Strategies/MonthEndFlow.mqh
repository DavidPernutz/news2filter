//+------------------------------------------------------------------+
//|                                                  MonthEndFlow.mqh |
//|   Nexus Modul - Monatsende-Rebalancing-Flow, gedacht fuer FX      |
//+------------------------------------------------------------------+
//  Zugrundeliegender Effekt: Grosse institutionelle Anleger (Pensions-
//  fonds, Indexfonds) rebalancen ihre Fremdwaehrungs-Absicherungen und
//  Aktienquoten ueberwiegend zum Monatsende. Das erzeugt einen
//  wiederkehrenden, richtungsgebundenen FX-Orderflow in einem engen
//  Zeitfenster - dokumentiert v. a. fuer den WM/Reuters-Fixing um
//  16:00 UK-Zeit an den letzten 1-2 Handelstagen des Monats.
//
//  Das ist der einzige Ansatz in diesem Satz, dessen Ursache NICHT aus
//  Chartmustern kommt, sondern aus einem Kalender-Termin. Deshalb auch
//  der andere Charakter: kein taegliches Setup, sondern gezielt wenige
//  Tage im Monat - und an allen anderen Tagen bewusst KEIN Trade.
//
//  WICHTIG: Dies ist die spekulativste der vier Erweiterungen. Der
//  Effekt ist in der akademischen Literatur fuer institutionelle
//  Fixing-Fenster belegt, aber ob er bei Retail-Spreads und -Latenz
//  nach Kosten uebrig bleibt, ist offen. Vor Live-Einsatz besonders
//  sorgfaeltig pruefen, ob die historischen Monatsend-Tage im
//  Backtest ueberhaupt eine erkennbare Drift zeigen.
//
//  STARTHYPOTHESE, kein validierter Edge - hier staerker als sonst.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_MONTHENDFLOW_MQH
#define NEXUS_MONTHENDFLOW_MQH

#include "../StrategyBase.mqh"

class CMonthEndFlow : public CStrategyBase
  {
private:
   //--- Parameter
   int               m_days_before_month_end;  // wie viele Handelstage vor Monatsende aktiv
   int               m_entry_hour;             // Serverzeit-Stunde des Einstiegs
   int               m_entry_minute;
   int               m_lookback_days;          // Trendrichtung: Kursverlauf seit wann
   int               m_atr_period;
   double            m_sl_atr_mult;
   double            m_rr;
   bool              m_fade_extreme_month;     // starke Monate eher gegenlaeufig handeln
   double            m_extreme_month_atr;      // Schwelle fuer "starker Monat"

   int               m_h_atr;
   datetime          m_state_month;
   bool              m_traded_this_window;

   //--- Ist "heute" (Server-Handelstag) einer der letzten N Handelstage
   //--- des Kalendermonats? Zaehlt echte D1-Bars rueckwaerts, nicht
   //--- Kalendertage - Wochenenden verzerren sonst die Zaehlung.
   bool              IsInMonthEndWindow(int &days_left)
     {
      days_left = -1;

      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);
      int this_month = now.mon;

      for(int i = 0; i < 10; i++)
        {
         datetime bar_time = iTime(m_symbol, PERIOD_D1, i);
         if(bar_time == 0)
            return(false);

         MqlDateTime bt;
         TimeToStruct(bar_time, bt);

         if(bt.mon != this_month)
           {
            days_left = i;                    // i Handelstage inkl. heute noch in diesem Monat
            return(days_left <= m_days_before_month_end);
           }
        }
      return(false);
     }

   //--- Trendrichtung ueber den Lookback: +1 auf, -1 ab
   int               PriorTrend()
     {
      double close_now  = iClose(m_symbol, PERIOD_D1, 1);
      double close_then = iClose(m_symbol, PERIOD_D1, m_lookback_days + 1);
      if(close_now <= 0.0 || close_then <= 0.0)
         return(0);
      if(close_now > close_then) return(1);
      if(close_now < close_then) return(-1);
      return(0);
     }

protected:
   virtual bool      OnInitModule() override
     {
      m_h_atr = iATR(m_symbol, m_tf, m_atr_period);
      if(m_h_atr == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iATR fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }
      if(Bars(m_symbol, PERIOD_D1) < m_lookback_days + 15)
         CLogger::Warn(m_name, "Wenig D1-Historie - Trendrichtung anfangs unzuverlaessig");
      return(true);
     }

   virtual void      OnDeinitModule() override
     {
      if(m_h_atr != INVALID_HANDLE)
         IndicatorRelease(m_h_atr);
      m_h_atr = INVALID_HANDLE;
     }

   virtual bool      CheckSignal(SSignal &signal) override
     {
      signal.Reset();

      datetime today = DayStart(TimeCurrent());
      MqlDateTime mt;
      TimeToStruct(today, mt);
      datetime month_key = today - (mt.day - 1) * 86400;   // grobe Monats-ID reicht hier

      if(month_key != m_state_month)
        {
         m_state_month         = month_key;
         m_traded_this_window  = false;
        }

      if(m_traded_this_window)
         return(false);

      int days_left = -1;
      if(!IsInMonthEndWindow(days_left))
         return(false);

      //--- Nur im definierten Einstiegsfenster feuern, nicht ganztaegig
      int now_min   = MinutesOfDay(TimeCurrent());
      int entry_min = m_entry_hour * 60 + m_entry_minute;
      if(!InMinuteWindow(now_min, entry_min, entry_min + 30))
         return(false);

      if(Bars(m_symbol, PERIOD_D1) < m_lookback_days + 5)
         return(false);

      double atr[];
      ArraySetAsSeries(atr, true);
      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1 || atr[0] <= 0.0)
         return(false);

      int trend = PriorTrend();
      if(trend == 0)
         return(false);

      //--- Kernannahme: Rebalancing-Flow verstaerkt haeufig den
      //--- Monatstrend (Fonds gleichen ihre gestiegene/gesunkene
      //--- Fremdwaehrungsquote in dieselbe Richtung nach). Bei
      //--- extrem starken Monaten kann stattdessen eine Gegenreaktion
      //--- ueberwiegen - deshalb der optionale Fade-Schalter.
      double atr_d1 = 0.0;
      double close_now  = iClose(m_symbol, PERIOD_D1, 1);
      double close_then = iClose(m_symbol, PERIOD_D1, m_lookback_days + 1);
      double month_move = MathAbs(close_now - close_then);

      int dir = trend;
      if(m_fade_extreme_month && atr[0] > 0.0 && month_move > m_extreme_month_atr * atr[0] * MathSqrt(m_lookback_days))
        {
         dir = -trend;
         CLogger::Info(m_name,
                       StringFormat("aussergewoehnlich starker Monat (%.5f Bewegung) - "
                                    "handle gegen den Trend statt mit ihm", month_move));
        }

      double ref = (dir == 1)
                   ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                   : SymbolInfoDouble(m_symbol, SYMBOL_BID);
      if(ref <= 0.0)
         return(false);

      double stop_dist = m_sl_atr_mult * atr[0];
      if(stop_dist <= 0.0)
         return(false);

      if(dir == 1)
        {
         signal.dir = SIGNAL_BUY;
         signal.sl  = ref - stop_dist;
         signal.tp  = (m_rr > 0.0) ? ref + m_rr * stop_dist : 0.0;
        }
      else
        {
         signal.dir = SIGNAL_SELL;
         signal.sl  = ref + stop_dist;
         signal.tp  = (m_rr > 0.0) ? ref - m_rr * stop_dist : 0.0;
        }

      signal.tag = StringFormat("MEF_d%d", days_left);

      CLogger::Info(m_name,
                    StringFormat("Monatsend-Fenster (%d Handelstage bis Monatsende) | "
                                 "%d-Tage-Trend=%s -> %s",
                                 days_left, m_lookback_days,
                                 (trend == 1) ? "auf" : "ab",
                                 (signal.dir == SIGNAL_BUY) ? "LONG" : "SHORT"));
      return(true);
     }

   virtual void      OnEntryFilled(const SSignal &signal) override
     {
      m_traded_this_window = true;
     }

public:
                     CMonthEndFlow(const ulong magic,
                                   const string symbol,
                                   const ENUM_TIMEFRAMES tf)
      : CStrategyBase("MonthEndFlow", magic, symbol, tf)
     {
      m_days_before_month_end = 2;
      m_entry_hour            = 15;
      m_entry_minute          = 0;
      m_lookback_days         = 10;
      m_atr_period            = 14;
      m_sl_atr_mult           = 1.5;
      m_rr                    = 2.0;
      m_fade_extreme_month    = false;
      m_extreme_month_atr     = 2.0;

      m_h_atr                 = INVALID_HANDLE;
      m_state_month           = 0;
      m_traded_this_window    = false;

      m_group                 = RISK_GROUP_FX;
      m_max_trades_per_day    = 1;
      m_max_positions         = 1;

      //--- Handelsfenster grosszuegig um den Fixing-Termin, damit der
      //--- Einstieg innerhalb des Fensters ueberhaupt greifen kann.
      //--- SERVERZEIT - an den eigenen Broker und das WM-Fixing (16:00
      //--- UK-Zeit) anpassen.
      m_session_from_min = 14 * 60;
      m_session_to_min   = 17 * 60;
     }

   void              SetParams(const int days_before_month_end,
                               const int entry_hour,
                               const int entry_minute,
                               const int lookback_days,
                               const int atr_period,
                               const double sl_atr_mult,
                               const double rr,
                               const bool fade_extreme_month,
                               const double extreme_month_atr)
     {
      m_days_before_month_end = days_before_month_end;
      m_entry_hour            = entry_hour;
      m_entry_minute          = entry_minute;
      m_lookback_days         = lookback_days;
      m_atr_period            = atr_period;
      m_sl_atr_mult           = sl_atr_mult;
      m_rr                    = rr;
      m_fade_extreme_month    = fade_extreme_month;
      m_extreme_month_atr     = extreme_month_atr;
     }
  };

#endif // NEXUS_MONTHENDFLOW_MQH
//+------------------------------------------------------------------+
