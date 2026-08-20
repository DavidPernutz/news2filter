//+------------------------------------------------------------------+
//|                                         SessionRangeBreakout.mqh |
//|   Nexus Modul - Ausbruch aus der Vorsession-Range, gedacht fuer FX|
//+------------------------------------------------------------------+
//  Hypothese: FX-Majors bilden in der ruhigen Asien-Session eine enge
//  Range. Wenn London/NY Volumen bringt, loest der Ausbruch aus dieser
//  Range oft eine gerichtete Tagesbewegung aus.
//
//  Deshalb passt es zu deinem Profil: strukturbedingt hoechstens 1-2
//  Trades pro Tag, und an Tagen ohne sauberen Ausbruch eben keiner.
//
//  ALLE Zeiten sind BROKER-SERVERZEIT, nicht deine Ortszeit. Das ist
//  der haeufigste Fehler bei Session-Strategien: der Backtest sieht
//  brauchbar aus, handelt aber das falsche Zeitfenster. Serverzeit
//  einmal am Chart pruefen (die Uhr im Market Watch).
//
//  STARTHYPOTHESE, kein validierter Edge.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_SESSIONRANGEBREAKOUT_MQH
#define NEXUS_SESSIONRANGEBREAKOUT_MQH

#include "../StrategyBase.mqh"

class CSessionRangeBreakout : public CStrategyBase
  {
private:
   //--- Range-Fenster (Serverzeit, Minuten seit Mitternacht)
   int               m_range_from_min;
   int               m_range_to_min;

   //--- Parameter
   int               m_atr_period;
   double            m_min_range_atr;      // Range muss >= Faktor * ATR sein
   double            m_max_range_atr;      // ... und <= Faktor * ATR
   double            m_sl_range_fraction;  // Stop als Anteil der Rangebreite
   double            m_min_sl_atr;         // Untergrenze fuer den Stop
   double            m_max_sl_atr;         // Obergrenze fuer den Stop
   double            m_max_extension_atr;  // nicht hinterherlaufen
   double            m_rr;
   bool              m_one_direction_only; // nach dem 1. Trade Tag beenden

   int               m_h_atr;

   //--- Tageszustand
   datetime          m_range_day;
   bool              m_long_done;
   bool              m_short_done;

   void              ResetDayState()
     {
      datetime today = DayStart(TimeCurrent());
      if(today != m_range_day)
        {
         m_range_day  = today;
         m_long_done  = false;
         m_short_done = false;
        }
     }

   //--- Hoch/Tief des heutigen Range-Fensters
   bool              TodayRange(double &range_high, double &range_low)
     {
      range_high = 0.0;
      range_low  = 0.0;

      datetime day0 = DayStart(TimeCurrent());
      datetime from = day0 + m_range_from_min * 60;
      datetime to   = day0 + m_range_to_min   * 60;

      MqlRates rates[];
      int copied = CopyRates(m_symbol, m_tf, from, to - 1, rates);
      if(copied <= 0)
         return(false);

      range_high = rates[0].high;
      range_low  = rates[0].low;

      for(int i = 1; i < copied; i++)
        {
         if(rates[i].high > range_high) range_high = rates[i].high;
         if(rates[i].low  < range_low)  range_low  = rates[i].low;
        }

      return(range_high > range_low);
     }

protected:
   virtual bool      OnInitModule() override
     {
      if(m_range_from_min >= m_range_to_min)
        {
         CLogger::Error(m_name,
                        "Range-Fenster muss innerhalb eines Servertages liegen "
                        "(from < to). Fenster ueber Mitternacht wird nicht unterstuetzt.");
         return(false);
        }

      if(InMinuteWindow(m_range_to_min, m_session_from_min, m_session_to_min) == false &&
         m_session_from_min != m_session_to_min)
         CLogger::Warn(m_name,
                       "Handelsfenster beginnt vor dem Ende der Range - "
                       "es wird erst nach Range-Schluss gehandelt.");

      m_h_atr = iATR(m_symbol, m_tf, m_atr_period);
      if(m_h_atr == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iATR fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }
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
      ResetDayState();

      //--- Erst handeln, wenn die Range wirklich abgeschlossen ist
      if(MinutesOfDay(TimeCurrent()) < m_range_to_min)
         return(false);

      if(m_one_direction_only && (m_long_done || m_short_done))
         return(false);

      double range_high, range_low;
      if(!TodayRange(range_high, range_low))
         return(false);

      double atr[];
      ArraySetAsSeries(atr, true);
      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1 || atr[0] <= 0.0)
         return(false);

      double width = range_high - range_low;

      //--- Zu enge Range = kein echtes Niveau. Zu weite Range = der Move
      //--- ist schon gelaufen, der Stop waere absurd gross.
      if(width < m_min_range_atr * atr[0] || width > m_max_range_atr * atr[0])
        {
         CLogger::Debug(m_name,
                        StringFormat("Range %.5f ausserhalb [%.2f..%.2f] x ATR %.5f",
                                     width, m_min_range_atr, m_max_range_atr, atr[0]));
         return(false);
        }

      double close1 = iClose(m_symbol, m_tf, 1);
      if(close1 <= 0.0)
         return(false);

      bool long_break  = (close1 > range_high) && !m_long_done;
      bool short_break = (close1 < range_low)  && !m_short_done;

      if(!long_break && !short_break)
         return(false);

      //--- Nicht hinterherlaufen: wenn der Ausbruch schon weit gelaufen
      //--- ist, ist das Chance/Risiko-Verhaeltnis bereits verdorben.
      double extension = long_break ? (close1 - range_high) : (range_low - close1);
      if(extension > m_max_extension_atr * atr[0])
        {
         CLogger::Debug(m_name,
                        StringFormat("Ausbruch schon %.5f gelaufen (Limit %.5f) - ausgelassen",
                                     extension, m_max_extension_atr * atr[0]));
         return(false);
        }

      //--- Stop aus der Rangebreite, nach unten und oben durch ATR begrenzt
      double stop_dist = width * m_sl_range_fraction;
      stop_dist = MathMax(stop_dist, m_min_sl_atr * atr[0]);
      stop_dist = MathMin(stop_dist, m_max_sl_atr * atr[0]);
      if(stop_dist <= 0.0)
         return(false);

      double ref = long_break
                   ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                   : SymbolInfoDouble(m_symbol, SYMBOL_BID);
      if(ref <= 0.0)
         return(false);

      if(long_break)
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

      signal.tag = "SRB";

      CLogger::Info(m_name,
                    StringFormat("Range-Ausbruch %s | Range[%.5f/%.5f] Breite=%.5f ATR=%.5f Stop=%.5f",
                                 long_break ? "LONG" : "SHORT",
                                 range_low, range_high, width, atr[0], stop_dist));
      return(true);
     }

   //--- Die Richtung erst als "erledigt" markieren, wenn die Order steht.
   //--- Sonst verbrennt eine Ablehnung durch den RiskManager den Tag.
   virtual void      OnEntryFilled(const SSignal &signal) override
     {
      if(signal.dir == SIGNAL_BUY)
         m_long_done = true;
      else
         if(signal.dir == SIGNAL_SELL)
            m_short_done = true;
     }

public:
                     CSessionRangeBreakout(const ulong magic,
                                           const string symbol,
                                           const ENUM_TIMEFRAMES tf)
      : CStrategyBase("SessionRange", magic, symbol, tf)
     {
      m_range_from_min    = 0;        // 00:00 Serverzeit
      m_range_to_min      = 7 * 60;   // 07:00 Serverzeit

      m_atr_period        = 14;
      m_min_range_atr     = 1.0;
      m_max_range_atr     = 6.0;
      m_sl_range_fraction = 1.0;
      m_min_sl_atr        = 0.8;
      m_max_sl_atr        = 3.0;
      m_max_extension_atr = 0.5;
      m_rr                = 2.0;
      m_one_direction_only = true;

      m_h_atr             = INVALID_HANDLE;
      m_range_day         = 0;
      m_long_done         = false;
      m_short_done        = false;

      m_group             = RISK_GROUP_FX;
      m_max_trades_per_day = 1;

      //--- Standard-Handelsfenster: 07:00 - 16:00 Serverzeit
      m_session_from_min  = 7 * 60;
      m_session_to_min    = 16 * 60;
     }

   void              SetRangeWindow(const int from_min, const int to_min)
     {
      m_range_from_min = from_min;
      m_range_to_min   = to_min;
     }

   void              SetParams(const int atr_period,
                               const double min_range_atr,
                               const double max_range_atr,
                               const double sl_range_fraction,
                               const double min_sl_atr,
                               const double max_sl_atr,
                               const double max_extension_atr,
                               const double rr,
                               const bool one_direction_only)
     {
      m_atr_period         = atr_period;
      m_min_range_atr      = min_range_atr;
      m_max_range_atr      = max_range_atr;
      m_sl_range_fraction  = sl_range_fraction;
      m_min_sl_atr         = min_sl_atr;
      m_max_sl_atr         = max_sl_atr;
      m_max_extension_atr  = max_extension_atr;
      m_rr                 = rr;
      m_one_direction_only = one_direction_only;
     }
  };

#endif // NEXUS_SESSIONRANGEBREAKOUT_MQH
//+------------------------------------------------------------------+
