//+------------------------------------------------------------------+
//|                                             DonchianBreakout.mqh |
//|   Nexus Modul - Volatilitaets-Breakout, gedacht fuer BTC (M15/M30)|
//+------------------------------------------------------------------+
//  Hypothese: Krypto laeuft auf kleinen Timeframes phasenweise stark
//  trendig. Ein Ausbruch aus der N-Bar-Range hat dann eine Fortsetzung -
//  aber NUR, wenn gerade ueberhaupt Volatilitaet da ist. Ohne den
//  Volatilitaetsfilter ist derselbe Ausbruch in ruhigen Phasen reines
//  Rauschen und produziert Gebuehren statt Ertrag.
//
//  Das ist eine STARTHYPOTHESE, kein validierter Edge. Die Defaults
//  sind bewusst runde Zahlen und nicht optimiert.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_DONCHIANBREAKOUT_MQH
#define NEXUS_DONCHIANBREAKOUT_MQH

#include "../StrategyBase.mqh"

class CDonchianBreakout : public CStrategyBase
  {
private:
   //--- Parameter
   int               m_channel_period;      // Laenge der Ausbruchs-Range
   int               m_atr_period;
   int               m_atr_avg_period;      // Referenz fuer "ist ueberhaupt Bewegung da"
   double            m_atr_min_factor;      // ATR muss >= Faktor * ATR-Mittel sein
   int               m_trend_period;        // EMA-Trendfilter, 0 = aus
   double            m_sl_atr_mult;
   double            m_rr;                  // Take-Profit als Vielfaches des Risikos
   int               m_cooldown_bars;       // Sperre nach einem Trade

   //--- Handles
   int               m_h_atr;
   int               m_h_atr_avg;
   int               m_h_ema;

   datetime          m_last_entry_bar;

protected:
   virtual bool      OnInitModule() override
     {
      m_h_atr = iATR(m_symbol, m_tf, m_atr_period);
      if(m_h_atr == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iATR fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      //--- Gleitender Durchschnitt AUF dem ATR-Handle: liefert die
      //--- Normal-Volatilitaet, gegen die wir die aktuelle messen.
      m_h_atr_avg = iMA(m_symbol, m_tf, m_atr_avg_period, 0, MODE_SMA, m_h_atr);
      if(m_h_atr_avg == INVALID_HANDLE)
        {
         CLogger::Error(m_name, StringFormat("iMA(ATR) fehlgeschlagen (err=%d)", GetLastError()));
         return(false);
        }

      if(m_trend_period > 0)
        {
         m_h_ema = iMA(m_symbol, m_tf, m_trend_period, 0, MODE_EMA, PRICE_CLOSE);
         if(m_h_ema == INVALID_HANDLE)
           {
            CLogger::Error(m_name, StringFormat("iMA fehlgeschlagen (err=%d)", GetLastError()));
            return(false);
           }
        }

      return(true);
     }

   virtual void      OnDeinitModule() override
     {
      if(m_h_atr     != INVALID_HANDLE) IndicatorRelease(m_h_atr);
      if(m_h_atr_avg != INVALID_HANDLE) IndicatorRelease(m_h_atr_avg);
      if(m_h_ema     != INVALID_HANDLE) IndicatorRelease(m_h_ema);
      m_h_atr = m_h_atr_avg = m_h_ema = INVALID_HANDLE;
     }

   virtual bool      CheckSignal(SSignal &signal) override
     {
      signal.Reset();

      //--- Cooldown nach dem letzten Einstieg
      if(m_last_entry_bar > 0 && m_cooldown_bars > 0)
        {
         int bars_since = iBarShift(m_symbol, m_tf, m_last_entry_bar, false);
         if(bars_since >= 0 && bars_since < m_cooldown_bars)
            return(false);
        }

      int needed = m_channel_period + 3;
      if(Bars(m_symbol, m_tf) < needed + m_atr_avg_period)
         return(false);

      //--- Indikatorwerte der letzten ABGESCHLOSSENEN Bar (Index 1)
      double atr[], atr_avg[], ema[];
      ArraySetAsSeries(atr, true);
      ArraySetAsSeries(atr_avg, true);
      ArraySetAsSeries(ema, true);

      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1)
         return(false);
      if(CopyBuffer(m_h_atr_avg, 0, 1, 1, atr_avg) < 1)
         return(false);
      if(m_trend_period > 0 && CopyBuffer(m_h_ema, 0, 1, 1, ema) < 1)
         return(false);

      if(atr[0] <= 0.0)
         return(false);

      //--- Volatilitaetsfilter: in toten Phasen gar nicht erst handeln
      if(atr_avg[0] > 0.0 && atr[0] < m_atr_min_factor * atr_avg[0])
        {
         CLogger::Debug(m_name,
                        StringFormat("uebersprungen: ATR %.5f < %.2f x Mittel %.5f",
                                     atr[0], m_atr_min_factor, atr_avg[0]));
         return(false);
        }

      //--- Kanal aus den Bars VOR der Signalbar (Index 2 .. period+1).
      //--- Die Signalbar selbst gehoert nicht zum Kanal, sonst kann sie
      //--- ihren eigenen Ausbruch nie ueberschreiten.
      double highs[], lows[];
      ArraySetAsSeries(highs, true);
      ArraySetAsSeries(lows, true);

      if(CopyHigh(m_symbol, m_tf, 2, m_channel_period, highs) < m_channel_period)
         return(false);
      if(CopyLow(m_symbol, m_tf, 2, m_channel_period, lows) < m_channel_period)
         return(false);

      double ch_high = highs[ArrayMaximum(highs, 0, m_channel_period)];
      double ch_low  = lows[ArrayMinimum(lows, 0, m_channel_period)];

      double close1 = iClose(m_symbol, m_tf, 1);
      if(close1 <= 0.0)
         return(false);

      bool long_break  = (close1 > ch_high);
      bool short_break = (close1 < ch_low);

      if(!long_break && !short_break)
         return(false);

      //--- Trendfilter: nur in Richtung des uebergeordneten Trends
      if(m_trend_period > 0)
        {
         if(long_break  && close1 < ema[0]) return(false);
         if(short_break && close1 > ema[0]) return(false);
        }

      double stop_dist = m_sl_atr_mult * atr[0];
      if(stop_dist <= 0.0)
         return(false);

      double ref = (long_break)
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

      signal.tag = StringFormat("DC%d", m_channel_period);

      CLogger::Info(m_name,
                    StringFormat("Ausbruch %s | close=%.5f Kanal[%.5f/%.5f] ATR=%.5f",
                                 long_break ? "LONG" : "SHORT",
                                 close1, ch_low, ch_high, atr[0]));
      return(true);
     }

   //--- Cooldown erst starten, wenn wirklich eine Order zustande kam
   virtual void      OnEntryFilled(const SSignal &signal) override
     {
      m_last_entry_bar = iTime(m_symbol, m_tf, 1);
     }

public:
                     CDonchianBreakout(const ulong magic,
                                       const string symbol,
                                       const ENUM_TIMEFRAMES tf)
      : CStrategyBase("Donchian", magic, symbol, tf)
     {
      m_channel_period = 20;
      m_atr_period     = 14;
      m_atr_avg_period = 50;
      m_atr_min_factor = 1.0;
      m_trend_period   = 200;
      m_sl_atr_mult    = 1.5;
      m_rr             = 2.0;
      m_cooldown_bars  = 8;

      m_h_atr          = INVALID_HANDLE;
      m_h_atr_avg      = INVALID_HANDLE;
      m_h_ema          = INVALID_HANDLE;
      m_last_entry_bar = 0;

      m_group          = RISK_GROUP_CRYPTO;
      m_max_trades_per_day = 3;
     }

   void              SetParams(const int channel_period,
                               const int atr_period,
                               const int atr_avg_period,
                               const double atr_min_factor,
                               const int trend_period,
                               const double sl_atr_mult,
                               const double rr,
                               const int cooldown_bars)
     {
      m_channel_period = channel_period;
      m_atr_period     = atr_period;
      m_atr_avg_period = atr_avg_period;
      m_atr_min_factor = atr_min_factor;
      m_trend_period   = trend_period;
      m_sl_atr_mult    = sl_atr_mult;
      m_rr             = rr;
      m_cooldown_bars  = cooldown_bars;
     }
  };

#endif // NEXUS_DONCHIANBREAKOUT_MQH
//+------------------------------------------------------------------+
