//+------------------------------------------------------------------+
//|                                              MomentumPullback.mqh |
//|   Nexus Modul - Trend aus hoeherem TF, Einstieg im Ruecksetzer    |
//+------------------------------------------------------------------+
//  Zugrundeliegender Effekt: Zeitreihen-Momentum. Dass Renditen ueber
//  mittlere Horizonte positiv autokorreliert sind, ist eine der am
//  breitesten dokumentierten Anomalien ueber viele Assetklassen -
//  und in Krypto historisch besonders ausgepraegt.
//
//  Unterschied zum Donchian-Modul: Dort ist der Einstieg der Ausbruch
//  selbst, hier der Ruecksetzer im bestehenden Trend. Gleiche
//  Trendrichtung, anderes Timing - und vor allem ein deutlich engerer
//  Stop, weil der Einstieg nahe am Referenzpunkt liegt statt am
//  Extrem. Das ist der eigentliche Grund fuer diese Konstruktion: nicht
//  bessere Trefferquote, sondern besseres Chance/Risiko-Verhaeltnis.
//
//  Preis dafuer: Man verpasst Trends, die ohne Ruecksetzer durchlaufen.
//
//  STARTHYPOTHESE, kein validierter Edge.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_MOMENTUMPULLBACK_MQH
#define NEXUS_MOMENTUMPULLBACK_MQH

#include "../StrategyBase.mqh"

class CMomentumPullback : public CStrategyBase
  {
private:
   //--- Parameter
   ENUM_TIMEFRAMES   m_htf;                // Timeframe fuer die Trendrichtung
   int               m_htf_ema_period;
   int               m_pullback_ema;       // Ruecksetzer-Referenz im Einstiegs-TF
   int               m_rsi_period;
   double            m_rsi_long_max;       // im Aufwaertstrend: RSI muss darunter waren
   double            m_rsi_short_min;
   int               m_atr_period;
   double            m_sl_buffer_atr;
   double            m_rr;
   int               m_cooldown_bars;
   double            m_min_trend_slope_atr;// EMA-Steigung als Trendstaerke, 0 = aus

   int               m_h_htf_ema;
   int               m_h_ema;
   int               m_h_rsi;
   int               m_h_atr;

   datetime          m_last_entry_bar;

   //--- Trendrichtung aus dem hoeheren Timeframe
   //--- +1 = aufwaerts, -1 = abwaerts, 0 = kein klarer Trend
   int               HigherTfTrend(const double atr_ref)
     {
      double ema[];
      ArraySetAsSeries(ema, true);

      //--- Zwei Werte: aktueller Stand und Vergleichspunkt fuer die Steigung
      int need = (m_min_trend_slope_atr > 0.0) ? 6 : 1;
      if(CopyBuffer(m_h_htf_ema, 0, 1, need, ema) < need)
         return(0);

      double htf_close = iClose(m_symbol, m_htf, 1);
      if(htf_close <= 0.0)
         return(0);

      int dir = 0;
      if(htf_close > ema[0])
         dir = 1;
      else
         if(htf_close < ema[0])
            dir = -1;

      if(dir == 0)
         return(0);

      //--- Ein flacher EMA bedeutet Seitwaerts, nicht Trend. Ohne diesen
      //--- Filter feuert das Modul im Chop am haeufigsten - genau dort,
      //--- wo Trendfolge am teuersten ist.
      if(m_min_trend_slope_atr > 0.0 && atr_ref > 0.0)
        {
         double slope = ema[0] - ema[need - 1];
         if(MathAbs(slope) < m_min_trend_slope_atr * atr_ref)
           {
            CLogger::Debug(m_name,
                           StringFormat("HTF-EMA zu flach (Steigung %.5f) - kein Trend", slope));
            return(0);
           }
         if((dir == 1 && slope < 0.0) || (dir == -1 && slope > 0.0))
            return(0);
        }

      return(dir);
     }

protected:
   virtual bool      OnInitModule() override
     {
      if(m_htf < m_tf)
        {
         CLogger::Error(m_name, "Trend-Timeframe muss groesser sein als der Einstiegs-Timeframe");
         return(false);
        }

      m_h_htf_ema = iMA(m_symbol, m_htf, m_htf_ema_period, 0, MODE_EMA, PRICE_CLOSE);
      m_h_ema     = iMA(m_symbol, m_tf,  m_pullback_ema,   0, MODE_EMA, PRICE_CLOSE);
      m_h_rsi     = iRSI(m_symbol, m_tf, m_rsi_period, PRICE_CLOSE);
      m_h_atr     = iATR(m_symbol, m_tf, m_atr_period);

      if(m_h_htf_ema == INVALID_HANDLE || m_h_ema == INVALID_HANDLE ||
         m_h_rsi == INVALID_HANDLE || m_h_atr == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("Indikator-Handle fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }
      return(true);
     }

   virtual void      OnDeinitModule() override
     {
      if(m_h_htf_ema != INVALID_HANDLE) IndicatorRelease(m_h_htf_ema);
      if(m_h_ema     != INVALID_HANDLE) IndicatorRelease(m_h_ema);
      if(m_h_rsi     != INVALID_HANDLE) IndicatorRelease(m_h_rsi);
      if(m_h_atr     != INVALID_HANDLE) IndicatorRelease(m_h_atr);
      m_h_htf_ema = m_h_ema = m_h_rsi = m_h_atr = INVALID_HANDLE;
     }

   virtual bool      CheckSignal(SSignal &signal) override
     {
      signal.Reset();

      if(m_last_entry_bar > 0 && m_cooldown_bars > 0)
        {
         int bars_since = iBarShift(m_symbol, m_tf, m_last_entry_bar, false);
         if(bars_since >= 0 && bars_since < m_cooldown_bars)
            return(false);
        }

      if(Bars(m_symbol, m_tf) < m_pullback_ema + m_rsi_period + 5)
         return(false);
      if(Bars(m_symbol, m_htf) < m_htf_ema_period + 10)
         return(false);

      double atr[], ema[], rsi[];
      ArraySetAsSeries(atr, true);
      ArraySetAsSeries(ema, true);
      ArraySetAsSeries(rsi, true);

      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1 || atr[0] <= 0.0)
         return(false);
      if(CopyBuffer(m_h_ema, 0, 1, 2, ema) < 2)      // Bars 1 und 2
         return(false);
      if(CopyBuffer(m_h_rsi, 0, 1, 2, rsi) < 2)
         return(false);

      int trend = HigherTfTrend(atr[0]);
      if(trend == 0)
         return(false);

      double close1 = iClose(m_symbol, m_tf, 1);
      double close2 = iClose(m_symbol, m_tf, 2);
      double low1   = iLow(m_symbol, m_tf, 1);
      double low2   = iLow(m_symbol, m_tf, 2);
      double high1  = iHigh(m_symbol, m_tf, 1);
      double high2  = iHigh(m_symbol, m_tf, 2);

      if(close1 <= 0.0 || close2 <= 0.0)
         return(false);

      //--- Setup: Bar 2 lag im Ruecksetzer unter/ueber dem EMA,
      //--- Bar 1 nimmt den Trend wieder auf. Erst diese Wiederaufnahme
      //--- ist das Signal - ein blosses Antippen reicht nicht.
      if(trend == 1)
        {
         bool pulled_back = (close2 < ema[1]) && (rsi[1] < m_rsi_long_max);
         bool resumed     = (close1 > ema[0]);

         if(!pulled_back || !resumed)
            return(false);

         double ref = SymbolInfoDouble(m_symbol, SYMBOL_ASK);
         double sl  = MathMin(low1, low2) - m_sl_buffer_atr * atr[0];
         if(ref <= 0.0 || sl >= ref)
            return(false);

         signal.dir = SIGNAL_BUY;
         signal.sl  = sl;
         signal.tp  = (m_rr > 0.0) ? ref + m_rr * (ref - sl) : 0.0;
         signal.tag = "PbLong";

         CLogger::Info(m_name,
                       StringFormat("Ruecksetzer beendet LONG | HTF-Trend auf, RSI war %.1f, "
                                    "close %.5f ueber EMA %.5f",
                                    rsi[1], close1, ema[0]));
         return(true);
        }

      bool pulled_back = (close2 > ema[1]) && (rsi[1] > m_rsi_short_min);
      bool resumed     = (close1 < ema[0]);

      if(!pulled_back || !resumed)
         return(false);

      double ref = SymbolInfoDouble(m_symbol, SYMBOL_BID);
      double sl  = MathMax(high1, high2) + m_sl_buffer_atr * atr[0];
      if(ref <= 0.0 || sl <= ref)
         return(false);

      signal.dir = SIGNAL_SELL;
      signal.sl  = sl;
      signal.tp  = (m_rr > 0.0) ? ref - m_rr * (sl - ref) : 0.0;
      signal.tag = "PbShort";

      CLogger::Info(m_name,
                    StringFormat("Ruecksetzer beendet SHORT | HTF-Trend ab, RSI war %.1f, "
                                 "close %.5f unter EMA %.5f",
                                 rsi[1], close1, ema[0]));
      return(true);
     }

   virtual void      OnEntryFilled(const SSignal &signal) override
     {
      m_last_entry_bar = iTime(m_symbol, m_tf, 1);
     }

public:
                     CMomentumPullback(const ulong magic,
                                       const string symbol,
                                       const ENUM_TIMEFRAMES tf)
      : CStrategyBase("MomPullback", magic, symbol, tf)
     {
      m_htf                 = PERIOD_H4;
      m_htf_ema_period      = 50;
      m_pullback_ema        = 20;
      m_rsi_period          = 14;
      m_rsi_long_max        = 45.0;
      m_rsi_short_min       = 55.0;
      m_atr_period          = 14;
      m_sl_buffer_atr       = 0.5;
      m_rr                  = 2.5;
      m_cooldown_bars       = 6;
      m_min_trend_slope_atr = 0.5;

      m_h_htf_ema           = INVALID_HANDLE;
      m_h_ema               = INVALID_HANDLE;
      m_h_rsi               = INVALID_HANDLE;
      m_h_atr               = INVALID_HANDLE;
      m_last_entry_bar      = 0;

      m_group               = RISK_GROUP_CRYPTO;
      m_max_trades_per_day  = 2;
      m_max_positions       = 1;
     }

   void              SetParams(const ENUM_TIMEFRAMES htf,
                               const int htf_ema_period,
                               const int pullback_ema,
                               const int rsi_period,
                               const double rsi_long_max,
                               const double rsi_short_min,
                               const int atr_period,
                               const double sl_buffer_atr,
                               const double rr,
                               const int cooldown_bars,
                               const double min_trend_slope_atr)
     {
      m_htf                 = htf;
      m_htf_ema_period      = htf_ema_period;
      m_pullback_ema        = pullback_ema;
      m_rsi_period          = rsi_period;
      m_rsi_long_max        = rsi_long_max;
      m_rsi_short_min       = rsi_short_min;
      m_atr_period          = atr_period;
      m_sl_buffer_atr       = sl_buffer_atr;
      m_rr                  = rr;
      m_cooldown_bars       = cooldown_bars;
      m_min_trend_slope_atr = min_trend_slope_atr;
     }
  };

#endif // NEXUS_MOMENTUMPULLBACK_MQH
//+------------------------------------------------------------------+
