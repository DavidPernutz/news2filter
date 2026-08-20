//+------------------------------------------------------------------+
//|                                                VwapReversion.mqh |
//|      Nexus Modul - Rueckkehr zum Session-VWAP, gedacht fuer Indizes|
//+------------------------------------------------------------------+
//  Hypothese: An Range-Tagen wirkt der Session-VWAP als Magnet. Wird er
//  weit verlassen und der Preis kehrt sichtbar um, ist die Rueckkehr
//  zum VWAP wahrscheinlicher als die Fortsetzung.
//
//  Der entscheidende Teil ist NICHT der VWAP - den sieht jeder. Es ist
//  der Regime-Filter: an Trendtagen ist genau dieses Setup ein
//  Verlustautomat, weil der Preis am Band entlanglaeuft statt
//  umzukehren. Ohne den Filter ist das Modul wertlos.
//
//  MT5 hat keinen eingebauten Session-VWAP, deshalb wird er hier aus
//  den Bars seit Tagesbeginn selbst gerechnet.
//
//  STARTHYPOTHESE, kein validierter Edge.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_VWAPREVERSION_MQH
#define NEXUS_VWAPREVERSION_MQH

#include "../StrategyBase.mqh"

class CVwapReversion : public CStrategyBase
  {
private:
   //--- Parameter
   double            m_band_mult;          // Bandabstand in Standardabweichungen
   int               m_atr_period;
   int               m_adx_period;
   double            m_adx_max;            // darueber = Trendtag = nicht handeln
   double            m_sl_atr_buffer;      // Puffer hinter dem Extrem
   int               m_min_bars_session;   // VWAP braucht Datenbasis
   double            m_min_target_atr;     // TP muss den Aufwand lohnen
   double            m_max_sl_atr;         // Notbremse gegen Riesenstops

   int               m_h_atr;
   int               m_h_adx;

   //--- Session-VWAP und Standardabweichung aus den Bars seit Tagesstart.
   //--- Die noch laufende Bar (Index 0) wird bewusst ausgeschlossen.
   bool              ComputeVwap(double &vwap, double &stddev, int &bars_used)
     {
      vwap      = 0.0;
      stddev    = 0.0;
      bars_used = 0;

      datetime day0 = DayStart(TimeCurrent());

      MqlRates rates[];
      int copied = CopyRates(m_symbol, m_tf, day0, TimeCurrent(), rates);
      if(copied <= 0)
         return(false);

      datetime forming = iTime(m_symbol, m_tf, 0);

      double sum_pv = 0.0, sum_v = 0.0;

      for(int i = 0; i < copied; i++)
        {
         if(rates[i].time >= forming)
            continue;                            // laufende Bar auslassen

         double tp  = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
         double vol = (double)rates[i].tick_volume;
         if(vol <= 0.0)
            vol = 1.0;

         sum_pv += tp * vol;
         sum_v  += vol;
         bars_used++;
        }

      if(sum_v <= 0.0 || bars_used <= 0)
         return(false);

      vwap = sum_pv / sum_v;

      //--- volumengewichtete Streuung um den VWAP
      double sum_var = 0.0;
      for(int i = 0; i < copied; i++)
        {
         if(rates[i].time >= forming)
            continue;

         double tp  = (rates[i].high + rates[i].low + rates[i].close) / 3.0;
         double vol = (double)rates[i].tick_volume;
         if(vol <= 0.0)
            vol = 1.0;

         double d = tp - vwap;
         sum_var += vol * d * d;
        }

      stddev = MathSqrt(sum_var / sum_v);
      return(stddev > 0.0);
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

      m_h_adx = iADX(m_symbol, m_tf, m_adx_period);
      if(m_h_adx == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iADX fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }
      return(true);
     }

   virtual void      OnDeinitModule() override
     {
      if(m_h_atr != INVALID_HANDLE) IndicatorRelease(m_h_atr);
      if(m_h_adx != INVALID_HANDLE) IndicatorRelease(m_h_adx);
      m_h_atr = m_h_adx = INVALID_HANDLE;
     }

   virtual bool      CheckSignal(SSignal &signal) override
     {
      signal.Reset();

      if(Bars(m_symbol, m_tf) < m_atr_period + m_adx_period + 5)
         return(false);

      double vwap, stddev;
      int bars_used = 0;
      if(!ComputeVwap(vwap, stddev, bars_used))
         return(false);

      if(bars_used < m_min_bars_session)
        {
         CLogger::Debug(m_name,
                        StringFormat("erst %d Bars in der Session (min %d) - VWAP noch instabil",
                                     bars_used, m_min_bars_session));
         return(false);
        }

      double atr[], adx[];
      ArraySetAsSeries(atr, true);
      ArraySetAsSeries(adx, true);

      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1 || atr[0] <= 0.0)
         return(false);
      if(CopyBuffer(m_h_adx, 0, 1, 1, adx) < 1)
         return(false);

      //--- Regime-Filter: an Trendtagen laeuft der Preis am Band entlang,
      //--- statt zurueckzukehren. Dann gar nicht erst antreten.
      if(adx[0] > m_adx_max)
        {
         CLogger::Debug(m_name,
                        StringFormat("Trendtag: ADX %.1f > %.1f - kein Reversion-Setup",
                                     adx[0], m_adx_max));
         return(false);
        }

      double upper = vwap + m_band_mult * stddev;
      double lower = vwap - m_band_mult * stddev;

      double close1 = iClose(m_symbol, m_tf, 1);
      double close2 = iClose(m_symbol, m_tf, 2);
      double high1  = iHigh(m_symbol, m_tf, 1);
      double high2  = iHigh(m_symbol, m_tf, 2);
      double low1   = iLow(m_symbol, m_tf, 1);
      double low2   = iLow(m_symbol, m_tf, 2);

      if(close1 <= 0.0 || close2 <= 0.0)
         return(false);

      //--- Setup: Bar 2 schliesst ausserhalb des Bandes, Bar 1 wieder
      //--- hinein. Erst diese Rueckkehr ist das Signal - ein blosses
      //--- Beruehren des Bandes reicht nicht.
      bool short_setup = (close2 > upper) && (close1 <= upper);
      bool long_setup  = (close2 < lower) && (close1 >= lower);

      if(!short_setup && !long_setup)
         return(false);

      double ref = short_setup
                   ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                   : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      if(ref <= 0.0)
         return(false);

      //--- Das Ziel muss auch wirklich in Handelsrichtung liegen. Nach
      //--- einer schnellen Gegenbewegung kann der Preis den VWAP bereits
      //--- durchlaufen haben - dann gibt es nichts mehr zu holen.
      if((short_setup && ref <= vwap) || (long_setup && ref >= vwap))
        {
         CLogger::Debug(m_name, "VWAP liegt bereits auf der falschen Seite - ausgelassen");
         return(false);
        }

      //--- Ziel ist der VWAP. Liegt er zu nah, deckt der Gewinn nicht
      //--- einmal die Kosten - dann lieber kein Trade.
      double target_dist = MathAbs(ref - vwap);
      if(target_dist < m_min_target_atr * atr[0])
        {
         CLogger::Debug(m_name,
                        StringFormat("VWAP nur %.5f entfernt (min %.5f) - lohnt nicht",
                                     target_dist, m_min_target_atr * atr[0]));
         return(false);
        }

      if(short_setup)
        {
         double extreme = MathMax(high1, high2);
         double sl = extreme + m_sl_atr_buffer * atr[0];

         if((sl - ref) > m_max_sl_atr * atr[0])
           {
            CLogger::Debug(m_name, "Stop waere zu gross - ausgelassen");
            return(false);
           }

         signal.dir = SIGNAL_SELL;
         signal.sl  = sl;
         signal.tp  = vwap;
        }
      else
        {
         double extreme = MathMin(low1, low2);
         double sl = extreme - m_sl_atr_buffer * atr[0];

         if((ref - sl) > m_max_sl_atr * atr[0])
           {
            CLogger::Debug(m_name, "Stop waere zu gross - ausgelassen");
            return(false);
           }

         signal.dir = SIGNAL_BUY;
         signal.sl  = sl;
         signal.tp  = vwap;
        }

      signal.tag = StringFormat("VWAP%.1f", m_band_mult);

      CLogger::Info(m_name,
                    StringFormat("Reversion %s | VWAP=%.5f Band=%.5f ADX=%.1f Ziel=%.5f",
                                 short_setup ? "SHORT" : "LONG",
                                 vwap, short_setup ? upper : lower, adx[0], vwap));
      return(true);
     }

public:
                     CVwapReversion(const ulong magic,
                                    const string symbol,
                                    const ENUM_TIMEFRAMES tf)
      : CStrategyBase("VwapReversion", magic, symbol, tf)
     {
      m_band_mult        = 2.0;
      m_atr_period       = 14;
      m_adx_period       = 14;
      m_adx_max          = 25.0;
      m_sl_atr_buffer    = 0.5;
      m_min_bars_session = 20;
      m_min_target_atr   = 1.0;
      m_max_sl_atr       = 3.0;

      m_h_atr            = INVALID_HANDLE;
      m_h_adx            = INVALID_HANDLE;

      m_group            = RISK_GROUP_INDEX;
      m_max_trades_per_day = 2;

      //--- VWAP-Reversion lebt von Liquiditaet: US-Kernzeit.
      //--- Werte in SERVERZEIT, an den eigenen Broker anpassen.
      m_session_from_min = 15 * 60 + 45;
      m_session_to_min   = 21 * 60;
      m_close_at_session_end = true;
     }

   void              SetParams(const double band_mult,
                               const int atr_period,
                               const int adx_period,
                               const double adx_max,
                               const double sl_atr_buffer,
                               const int min_bars_session,
                               const double min_target_atr,
                               const double max_sl_atr)
     {
      m_band_mult        = band_mult;
      m_atr_period       = atr_period;
      m_adx_period       = adx_period;
      m_adx_max          = adx_max;
      m_sl_atr_buffer    = sl_atr_buffer;
      m_min_bars_session = min_bars_session;
      m_min_target_atr   = min_target_atr;
      m_max_sl_atr       = max_sl_atr;
     }
  };

#endif // NEXUS_VWAPREVERSION_MQH
//+------------------------------------------------------------------+
