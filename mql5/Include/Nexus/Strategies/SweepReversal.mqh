//+------------------------------------------------------------------+
//|                                                 SweepReversal.mqh |
//|      Nexus Modul - Fehlausbruch ueber das Vortageshoch/-tief (BTC)|
//+------------------------------------------------------------------+
//  Zugrundeliegender Effekt: An offensichtlichen Niveaus (Vortageshoch,
//  Vortagestief) haeufen sich Stop-Orders. Wird das Niveau kurz
//  ueberschritten und der Preis schliesst wieder darunter, war die
//  Bewegung eher das Abraeumen dieser Stops als ein echter Ausbruch.
//
//  Das ist der strukturell ehrlichste Teil der "Liquidity"-Erzaehlung:
//  Stop-Cluster an runden, sichtbaren Niveaus existieren nachweisbar.
//  Alles darueber hinaus - Zonen, Orderblocks, Killzones - ist
//  Interpretation ohne belastbare Datengrundlage.
//
//  Wichtig ist die Abgrenzung Sweep vs. echter Ausbruch: Ein Sweep
//  ueberschreitet das Niveau NUR KURZ. Laeuft der Preis weit darueber
//  hinaus, ist es ein Ausbruch - dagegen zu handeln ist teuer. Genau
//  dafuer sind min/max Sweep-Tiefe da.
//
//  Bewusst gegenlaeufig zum Donchian-Modul konstruiert: Das eine
//  handelt Ausbrueche, das andere deren Scheitern. Wenn beide einen
//  Edge haben, sollten ihre Ergebnisse gering korreliert sein - genau
//  das, was ein Portfolio braucht.
//
//  STARTHYPOTHESE, kein validierter Edge.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_SWEEPREVERSAL_MQH
#define NEXUS_SWEEPREVERSAL_MQH

#include "../StrategyBase.mqh"

class CSweepReversal : public CStrategyBase
  {
private:
   //--- Parameter
   int               m_atr_period;
   double            m_min_sweep_atr;      // Mindest-Ueberschreitung = echter Sweep
   double            m_max_sweep_atr;      // darueber: echter Ausbruch, Finger weg
   double            m_sl_buffer_atr;      // Puffer hinter dem Sweep-Extrem
   double            m_rr;
   double            m_adx_max;            // Trendtag-Filter, 0 = aus
   int               m_adx_period;
   bool              m_require_close_back; // Schlusskurs muss zurueck unter das Niveau

   int               m_h_atr;
   int               m_h_adx;

   //--- Jedes Niveau nur einmal pro Tag handeln
   datetime          m_state_day;
   bool              m_high_done;
   bool              m_low_done;

   void              ResetDayState()
     {
      datetime today = DayStart(TimeCurrent());
      if(today != m_state_day)
        {
         m_state_day = today;
         m_high_done = false;
         m_low_done  = false;
        }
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

      if(m_adx_max > 0.0)
        {
         m_h_adx = iADX(m_symbol, m_tf, m_adx_period);
         if(m_h_adx == INVALID_HANDLE)
           {
            CLogger::Error(m_name, StringFormat("iADX fehlgeschlagen (err=%d)", GetLastError()));
            return(false);
           }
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
      ResetDayState();

      if(m_high_done && m_low_done)
         return(false);

      if(Bars(m_symbol, m_tf) < m_atr_period + 5)
         return(false);
      if(Bars(m_symbol, PERIOD_D1) < 3)
         return(false);

      //--- Vortagesniveaus. Index 1 = gestern, abgeschlossen.
      double prev_high = iHigh(m_symbol, PERIOD_D1, 1);
      double prev_low  = iLow(m_symbol, PERIOD_D1, 1);
      if(prev_high <= 0.0 || prev_low <= 0.0 || prev_high <= prev_low)
         return(false);

      double atr[];
      ArraySetAsSeries(atr, true);
      if(CopyBuffer(m_h_atr, 0, 1, 1, atr) < 1 || atr[0] <= 0.0)
         return(false);

      //--- An ausgepraegten Trendtagen werden Niveaus nicht abgeraeumt,
      //--- sondern schlicht durchlaufen. Dann ist das Setup wertlos.
      if(m_adx_max > 0.0)
        {
         double adx[];
         ArraySetAsSeries(adx, true);
         if(CopyBuffer(m_h_adx, 0, 1, 1, adx) < 1)
            return(false);
         if(adx[0] > m_adx_max)
           {
            CLogger::Debug(m_name,
                           StringFormat("Trendtag: ADX %.1f > %.1f - Niveaus halten selten",
                                        adx[0], m_adx_max));
            return(false);
           }
        }

      double high1  = iHigh(m_symbol, m_tf, 1);
      double low1   = iLow(m_symbol, m_tf, 1);
      double close1 = iClose(m_symbol, m_tf, 1);
      if(close1 <= 0.0)
         return(false);

      double min_sweep = m_min_sweep_atr * atr[0];
      double max_sweep = m_max_sweep_atr * atr[0];

      //--- Sweep nach oben -> Short
      if(!m_high_done)
        {
         double overshoot = high1 - prev_high;
         bool   swept     = (overshoot >= min_sweep && overshoot <= max_sweep);
         bool   rejected  = m_require_close_back ? (close1 < prev_high) : true;

         if(swept && rejected)
           {
            double ref = SymbolInfoDouble(m_symbol, SYMBOL_BID);
            double sl  = high1 + m_sl_buffer_atr * atr[0];
            if(ref > 0.0 && sl > ref)
              {
               signal.dir = SIGNAL_SELL;
               signal.sl  = sl;
               signal.tp  = (m_rr > 0.0) ? ref - m_rr * (sl - ref) : 0.0;
               signal.tag = "SweepH";

               CLogger::Info(m_name,
                             StringFormat("Sweep ueber Vortageshoch %.5f (Ueberschuss %.5f) "
                                          "und Rueckfall auf %.5f -> SHORT",
                                          prev_high, overshoot, close1));
               return(true);
              }
           }
         else
            if(overshoot > max_sweep)
               CLogger::Debug(m_name,
                              StringFormat("%.5f ueber Vortageshoch - echter Ausbruch, kein Sweep",
                                           overshoot));
        }

      //--- Sweep nach unten -> Long
      if(!m_low_done)
        {
         double undershoot = prev_low - low1;
         bool   swept      = (undershoot >= min_sweep && undershoot <= max_sweep);
         bool   rejected   = m_require_close_back ? (close1 > prev_low) : true;

         if(swept && rejected)
           {
            double ref = SymbolInfoDouble(m_symbol, SYMBOL_ASK);
            double sl  = low1 - m_sl_buffer_atr * atr[0];
            if(ref > 0.0 && sl < ref)
              {
               signal.dir = SIGNAL_BUY;
               signal.sl  = sl;
               signal.tp  = (m_rr > 0.0) ? ref + m_rr * (ref - sl) : 0.0;
               signal.tag = "SweepL";

               CLogger::Info(m_name,
                             StringFormat("Sweep unter Vortagestief %.5f (Ueberschuss %.5f) "
                                          "und Rueckkehr auf %.5f -> LONG",
                                          prev_low, undershoot, close1));
               return(true);
              }
           }
        }

      return(false);
     }

   virtual void      OnEntryFilled(const SSignal &signal) override
     {
      if(signal.dir == SIGNAL_SELL)
         m_high_done = true;
      else
         if(signal.dir == SIGNAL_BUY)
            m_low_done = true;
     }

public:
                     CSweepReversal(const ulong magic,
                                    const string symbol,
                                    const ENUM_TIMEFRAMES tf)
      : CStrategyBase("SweepReversal", magic, symbol, tf)
     {
      m_atr_period         = 14;
      m_min_sweep_atr      = 0.10;
      m_max_sweep_atr      = 1.00;
      m_sl_buffer_atr      = 0.30;
      m_rr                 = 2.0;
      m_adx_max            = 30.0;
      m_adx_period         = 14;
      m_require_close_back = true;

      m_h_atr              = INVALID_HANDLE;
      m_h_adx              = INVALID_HANDLE;
      m_state_day          = 0;
      m_high_done          = false;
      m_low_done           = false;

      m_group              = RISK_GROUP_CRYPTO;
      m_max_trades_per_day = 2;
      m_max_positions      = 1;
     }

   void              SetParams(const int atr_period,
                               const double min_sweep_atr,
                               const double max_sweep_atr,
                               const double sl_buffer_atr,
                               const double rr,
                               const double adx_max,
                               const int adx_period,
                               const bool require_close_back)
     {
      m_atr_period         = atr_period;
      m_min_sweep_atr      = min_sweep_atr;
      m_max_sweep_atr      = max_sweep_atr;
      m_sl_buffer_atr      = sl_buffer_atr;
      m_rr                 = rr;
      m_adx_max            = adx_max;
      m_adx_period         = adx_period;
      m_require_close_back = require_close_back;
     }
  };

#endif // NEXUS_SWEEPREVERSAL_MQH
//+------------------------------------------------------------------+
