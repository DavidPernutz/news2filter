//+------------------------------------------------------------------+
//|                                                QuietRangeFade.mqh |
//|      Nexus Modul - Fade in den ruhigen Stunden, gedacht fuer FX   |
//+------------------------------------------------------------------+
//  Zugrundeliegender Effekt: Der Intraday-Volatilitaetsverlauf von
//  FX-Majors ist eine der stabilsten empirischen Regelmaessigkeiten
//  ueberhaupt - Asien ruhig, London-Eroeffnung Sprung, London/NY-
//  Ueberlappung Maximum. In den ruhigen Stunden fehlt der gerichtete
//  Orderflow, und Ausschlaege laufen eher zurueck als weiter.
//
//  Bewusst als GEGENSTUECK zum SessionRangeBreakout konstruiert:
//  Dasselbe Phaenomen, entgegengesetzte Seite. Das eine handelt den
//  Ausbruch aus der Asien-Range, das andere fadet Ausschlaege
//  innerhalb davon. Wenn beide funktionieren, sollten ihre Ergebnisse
//  negativ korreliert sein - das ist der wertvollste Fall fuers
//  Portfolio, weil sich die Verlustphasen gegenseitig abfedern.
//
//  Kritisch ist der Trendtag-Filter. Faellt eine Nachricht in die
//  ruhige Phase oder laeuft ein starker Tagestrend, ist Fade genau die
//  falsche Seite. Der Filter ueber den Abstand zur Tageseroeffnung ist
//  hier wichtiger als die Baender selbst.
//
//  STARTHYPOTHESE, kein validierter Edge.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_QUIETRANGEFADE_MQH
#define NEXUS_QUIETRANGEFADE_MQH

#include "../StrategyBase.mqh"

class CQuietRangeFade : public CStrategyBase
  {
private:
   //--- Parameter
   int               m_bb_period;
   double            m_bb_deviation;
   int               m_atr_period;
   double            m_sl_buffer_atr;
   double            m_max_open_dist_atr;  // Abstand zur Tageseroeffnung (Trendtag-Filter)
   double            m_max_atr_ratio;      // aktuelle vs. normale Volatilitaet
   int               m_atr_avg_period;
   double            m_min_target_atr;     // Ziel muss den Aufwand lohnen
   double            m_max_sl_atr;
   bool              m_target_middle;      // Ziel = Mittelband, sonst R-Vielfaches
   double            m_rr;

   int               m_h_bb;
   int               m_h_atr;
   int               m_h_atr_avg;
   int               m_h_atr_d1;

protected:
   virtual bool      OnInitModule() override
     {
      m_h_bb = iBands(m_symbol, m_tf, m_bb_period, 0, m_bb_deviation, PRICE_CLOSE);
      if(m_h_bb == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iBands fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      m_h_atr = iATR(m_symbol, m_tf, m_atr_period);
      if(m_h_atr == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iATR fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      m_h_atr_avg = iMA(m_symbol, m_tf, m_atr_avg_period, 0, MODE_SMA, m_h_atr);
      if(m_h_atr_avg == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iMA(ATR) fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      m_h_atr_d1 = iATR(m_symbol, PERIOD_D1, 14);
      if(m_h_atr_d1 == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iATR(D1) fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      if(m_session_from_min == m_session_to_min)
         CLogger::Warn(m_name,
                       "Kein Zeitfenster gesetzt - das Modul lebt von den ruhigen Stunden. "
                       "Ohne Fenster handelt es auch die London-Eroeffnung, wo Fade teuer ist.");
      return(true);
     }

   virtual void      OnDeinitModule() override
     {
      if(m_h_bb      != INVALID_HANDLE) IndicatorRelease(m_h_bb);
      if(m_h_atr     != INVALID_HANDLE) IndicatorRelease(m_h_atr);
      if(m_h_atr_avg != INVALID_HANDLE) IndicatorRelease(m_h_atr_avg);
      if(m_h_atr_d1  != INVALID_HANDLE) IndicatorRelease(m_h_atr_d1);
      m_h_bb = m_h_atr = m_h_atr_avg = m_h_atr_d1 = INVALID_HANDLE;
     }

   virtual bool      CheckSignal(SSignal &signal) override
     {
      signal.Reset();

      if(Bars(m_symbol, m_tf) < m_bb_period + m_atr_avg_period + 5)
         return(false);

      double upper[], lower[], middle[], atr[], atr_avg[], atr_d1[];
      ArraySetAsSeries(upper, true);
      ArraySetAsSeries(lower, true);
      ArraySetAsSeries(middle, true);
      ArraySetAsSeries(atr, true);
      ArraySetAsSeries(atr_avg, true);
      ArraySetAsSeries(atr_d1, true);

      //--- Bollinger-Buffer: 0 = Mittelband, 1 = oberes, 2 = unteres
      if(CopyBuffer(m_h_bb, 0, 1, 2, middle) < 2) return(false);
      if(CopyBuffer(m_h_bb, 1, 1, 2, upper)  < 2) return(false);
      if(CopyBuffer(m_h_bb, 2, 1, 2, lower)  < 2) return(false);

      if(CopyBuffer(m_h_atr,     0, 1, 1, atr)     < 1 || atr[0] <= 0.0) return(false);
      if(CopyBuffer(m_h_atr_avg, 0, 1, 1, atr_avg) < 1)                  return(false);
      if(CopyBuffer(m_h_atr_d1,  0, 1, 1, atr_d1)  < 1)                  return(false);

      //--- Volatilitaetsausbruch: wenn die aktuelle Volatilitaet deutlich
      //--- ueber der normalen liegt, ist etwas los. Dann nicht faden.
      if(atr_avg[0] > 0.0 && atr[0] > m_max_atr_ratio * atr_avg[0])
        {
         CLogger::Debug(m_name,
                        StringFormat("Volatilitaetsschub: ATR %.5f > %.2f x Mittel %.5f - kein Fade",
                                     atr[0], m_max_atr_ratio, atr_avg[0]));
         return(false);
        }

      //--- Trendtag-Filter: liegt der Preis schon weit von der
      //--- Tageseroeffnung entfernt, laeuft eine gerichtete Bewegung.
      //--- Genau dann ist Fade die falsche Seite.
      if(m_max_open_dist_atr > 0.0 && atr_d1[0] > 0.0)
        {
         double day_open = iOpen(m_symbol, PERIOD_D1, 0);
         double px       = iClose(m_symbol, m_tf, 1);
         if(day_open > 0.0 && px > 0.0)
           {
            double dist = MathAbs(px - day_open);
            if(dist > m_max_open_dist_atr * atr_d1[0])
              {
               CLogger::Debug(m_name,
                              StringFormat("bereits %.5f von der Tageseroeffnung entfernt "
                                           "(Limit %.5f) - Trendtag, kein Fade",
                                           dist, m_max_open_dist_atr * atr_d1[0]));
               return(false);
              }
           }
        }

      double close1 = iClose(m_symbol, m_tf, 1);
      double close2 = iClose(m_symbol, m_tf, 2);
      double high1  = iHigh(m_symbol, m_tf, 1);
      double high2  = iHigh(m_symbol, m_tf, 2);
      double low1   = iLow(m_symbol, m_tf, 1);
      double low2   = iLow(m_symbol, m_tf, 2);

      if(close1 <= 0.0 || close2 <= 0.0)
         return(false);

      //--- Bar 2 schliesst ausserhalb des Bandes, Bar 1 wieder hinein.
      bool short_setup = (close2 > upper[1]) && (close1 <= upper[0]);
      bool long_setup  = (close2 < lower[1]) && (close1 >= lower[0]);

      if(!short_setup && !long_setup)
         return(false);

      double ref = short_setup
                   ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                   : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      if(ref <= 0.0)
         return(false);

      double target = m_target_middle ? middle[0] : 0.0;

      if(short_setup)
        {
         double sl = MathMax(high1, high2) + m_sl_buffer_atr * atr[0];
         if(sl <= ref || (sl - ref) > m_max_sl_atr * atr[0])
            return(false);

         if(m_target_middle)
           {
            if(target >= ref || (ref - target) < m_min_target_atr * atr[0])
              {
               CLogger::Debug(m_name, "Mittelband zu nah oder auf der falschen Seite - ausgelassen");
               return(false);
              }
           }
         else
            target = ref - m_rr * (sl - ref);

         signal.dir = SIGNAL_SELL;
         signal.sl  = sl;
         signal.tp  = target;
        }
      else
        {
         double sl = MathMin(low1, low2) - m_sl_buffer_atr * atr[0];
         if(sl >= ref || (ref - sl) > m_max_sl_atr * atr[0])
            return(false);

         if(m_target_middle)
           {
            if(target <= ref || (target - ref) < m_min_target_atr * atr[0])
              {
               CLogger::Debug(m_name, "Mittelband zu nah oder auf der falschen Seite - ausgelassen");
               return(false);
              }
           }
         else
            target = ref + m_rr * (ref - sl);

         signal.dir = SIGNAL_BUY;
         signal.sl  = sl;
         signal.tp  = target;
        }

      signal.tag = "Fade";

      CLogger::Info(m_name,
                    StringFormat("Fade %s | Band[%.5f/%.5f] Mitte=%.5f ATR=%.5f",
                                 short_setup ? "SHORT" : "LONG",
                                 lower[0], upper[0], middle[0], atr[0]));
      return(true);
     }

public:
                     CQuietRangeFade(const ulong magic,
                                     const string symbol,
                                     const ENUM_TIMEFRAMES tf)
      : CStrategyBase("QuietFade", magic, symbol, tf)
     {
      m_bb_period          = 20;
      m_bb_deviation       = 2.0;
      m_atr_period         = 14;
      m_sl_buffer_atr      = 0.5;
      m_max_open_dist_atr  = 0.5;
      m_max_atr_ratio      = 1.5;
      m_atr_avg_period     = 50;
      m_min_target_atr     = 0.6;
      m_max_sl_atr         = 2.5;
      m_target_middle      = true;
      m_rr                 = 1.5;

      m_h_bb               = INVALID_HANDLE;
      m_h_atr              = INVALID_HANDLE;
      m_h_atr_avg          = INVALID_HANDLE;
      m_h_atr_d1           = INVALID_HANDLE;

      m_group              = RISK_GROUP_FX;
      m_max_trades_per_day = 2;
      m_max_positions      = 1;

      //--- Ruhige Stunden: Asien-Session. SERVERZEIT, an den eigenen
      //--- Broker anpassen. Endet bewusst vor der London-Eroeffnung.
      m_session_from_min     = 1 * 60;
      m_session_to_min       = 7 * 60;
      m_close_at_session_end = true;
     }

   void              SetParams(const int bb_period,
                               const double bb_deviation,
                               const int atr_period,
                               const double sl_buffer_atr,
                               const double max_open_dist_atr,
                               const double max_atr_ratio,
                               const int atr_avg_period,
                               const double min_target_atr,
                               const double max_sl_atr,
                               const bool target_middle,
                               const double rr)
     {
      m_bb_period         = bb_period;
      m_bb_deviation      = bb_deviation;
      m_atr_period        = atr_period;
      m_sl_buffer_atr     = sl_buffer_atr;
      m_max_open_dist_atr = max_open_dist_atr;
      m_max_atr_ratio     = max_atr_ratio;
      m_atr_avg_period    = atr_avg_period;
      m_min_target_atr    = min_target_atr;
      m_max_sl_atr        = max_sl_atr;
      m_target_middle     = target_middle;
      m_rr                = rr;
     }
  };

#endif // NEXUS_QUIETRANGEFADE_MQH
//+------------------------------------------------------------------+
