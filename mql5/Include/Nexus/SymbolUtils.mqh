//+------------------------------------------------------------------+
//|                                                  SymbolUtils.mqh |
//|        Nexus Framework - Symbol-Mathematik (Lots, Stops, Spread)  |
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_SYMBOLUTILS_MQH
#define NEXUS_SYMBOLUTILS_MQH

#include "Types.mqh"
#include "Logger.mqh"

class CSymbolUtils
  {
public:
   //--- Symbol im MarketWatch verfuegbar machen (Pflicht bei Multi-Symbol-Betrieb)
   static bool       Ensure(const string symbol)
     {
      if(!SymbolInfoInteger(symbol, SYMBOL_SELECT))
        {
         if(!SymbolSelect(symbol, true))
           {
            CLogger::Error("SymbolUtils",
                           StringFormat("Symbol '%s' konnte nicht selektiert werden (err=%d)",
                                        symbol, GetLastError()));
            return(false);
           }
        }
      return(true);
     }

   //--- Geldverlust pro 1.0 Lot bei gegebener Stop-Distanz (in Kontowaehrung).
   //--- Bewusst ueber TickValue/TickSize statt ueber Point, damit die Formel
   //--- fuer FX, Indizes, Krypto und Rohstoffe gleichermassen stimmt.
   static double     LossPerLot(const string symbol, const double stop_distance)
     {
      if(stop_distance <= 0.0)
         return(0.0);

      double tick_size = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      double tick_val  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);

      if(tick_val <= 0.0)
         tick_val = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      if(tick_size <= 0.0)
         tick_size = SymbolInfoDouble(symbol, SYMBOL_POINT);

      if(tick_size <= 0.0 || tick_val <= 0.0)
        {
         CLogger::Error("SymbolUtils",
                        StringFormat("%s: TickSize/TickValue unbrauchbar (size=%.10f val=%.5f)",
                                     symbol, tick_size, tick_val));
         return(0.0);
        }

      return((stop_distance / tick_size) * tick_val);
     }

   //--- Losgroesse aus Risikobetrag und Stop-Distanz.
   //--- Rundet IMMER ab, damit das Risikobudget nie ueberschritten wird.
   //--- Rueckgabe 0.0 = Trade nicht moeglich (Aufrufer entscheidet).
   static double     LotsForRisk(const string symbol,
                                 const double risk_money,
                                 const double stop_distance)
     {
      double loss_per_lot = LossPerLot(symbol, stop_distance);
      if(loss_per_lot <= 0.0 || risk_money <= 0.0)
         return(0.0);

      double raw = risk_money / loss_per_lot;

      double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      double vmin = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
      double vmax = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
      if(step <= 0.0)
         step = 0.01;

      double lots = MathFloor(raw / step) * step;
      lots = NormalizeDouble(lots, VolumeDigits(step));

      if(lots > vmax)
         lots = vmax;
      if(lots < vmin)
         return(0.0);          // bewusst 0: lieber kein Trade als zu viel Risiko

      return(lots);
     }

   //--- Nachkommastellen passend zum Volume-Step
   static int        VolumeDigits(const double step)
     {
      if(step >= 1.0)   return(0);
      if(step >= 0.1)   return(1);
      if(step >= 0.01)  return(2);
      return(3);
     }

   //--- Mindestabstand des Brokers fuer SL/TP in Preiseinheiten
   static double     StopsLevelDistance(const string symbol)
     {
      long   level = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      return((double)level * point);
     }

   //--- Prueft, ob SL/TP den Broker-Mindestabstand einhalten
   static bool       StopsAreValid(const string symbol,
                                   const ENUM_SIGNAL_DIR dir,
                                   const double price,
                                   const double sl,
                                   const double tp)
     {
      double min_dist = StopsLevelDistance(symbol);
      if(min_dist <= 0.0)
         min_dist = SymbolInfoDouble(symbol, SYMBOL_POINT);

      if(dir == SIGNAL_BUY)
        {
         if(sl > 0.0 && (price - sl) < min_dist) return(false);
         if(tp > 0.0 && (tp - price) < min_dist) return(false);
        }
      else
        {
         if(sl > 0.0 && (sl - price) < min_dist) return(false);
         if(tp > 0.0 && (price - tp) < min_dist) return(false);
        }
      return(true);
     }

   //--- Aktueller Spread in Preiseinheiten
   static double     SpreadPrice(const string symbol)
     {
      double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
      double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
      return(ask - bid);
     }

   //--- Preis auf die Tick-Groesse des Symbols runden
   static double     NormalizePrice(const string symbol, const double price)
     {
      double tick_size = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tick_size <= 0.0)
         return(NormalizeDouble(price, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)));
      return(NormalizeDouble(MathRound(price / tick_size) * tick_size,
                             (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS)));
     }

   //--- Reicht die freie Margin fuer diesen Trade (inkl. Puffer)?
   static bool       MarginIsSufficient(const string symbol,
                                        const ENUM_SIGNAL_DIR dir,
                                        const double lots,
                                        const double buffer_factor)
     {
      ENUM_ORDER_TYPE type = (dir == SIGNAL_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double price = (dir == SIGNAL_BUY)
                     ? SymbolInfoDouble(symbol, SYMBOL_ASK)
                     : SymbolInfoDouble(symbol, SYMBOL_BID);

      double margin = 0.0;
      if(!OrderCalcMargin(type, symbol, lots, price, margin))
        {
         CLogger::Warn("SymbolUtils",
                       StringFormat("%s: OrderCalcMargin fehlgeschlagen (err=%d)",
                                    symbol, GetLastError()));
         return(false);
        }

      double free_margin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      return(margin * buffer_factor <= free_margin);
     }

   //--- Heuristische Zuordnung zur Korrelationsgruppe. Broker-Suffixe wie
   //--- ".raw" oder "_ecn" stoeren nicht, da nur auf Teilstrings geprueft wird.
   //--- Bei exotischen Symbolnamen im EA die Gruppe manuell setzen.
   static ENUM_RISK_GROUP GuessGroup(const string symbol)
     {
      string s = symbol;
      StringToUpper(s);

      if(StringFind(s, "BTC") >= 0 || StringFind(s, "ETH") >= 0 ||
         StringFind(s, "XRP") >= 0 || StringFind(s, "LTC") >= 0 ||
         StringFind(s, "SOL") >= 0 || StringFind(s, "DOGE") >= 0)
         return(RISK_GROUP_CRYPTO);

      if(StringFind(s, "XAU") >= 0 || StringFind(s, "XAG") >= 0 ||
         StringFind(s, "GOLD") >= 0 || StringFind(s, "SILVER") >= 0 ||
         StringFind(s, "XPT") >= 0 || StringFind(s, "XPD") >= 0)
         return(RISK_GROUP_METAL);

      if(StringFind(s, "OIL") >= 0 || StringFind(s, "WTI") >= 0 ||
         StringFind(s, "BRENT") >= 0 || StringFind(s, "NGAS") >= 0 ||
         StringFind(s, "NATGAS") >= 0)
         return(RISK_GROUP_ENERGY);

      if(StringFind(s, "NAS") >= 0 || StringFind(s, "US30") >= 0 ||
         StringFind(s, "US100") >= 0 || StringFind(s, "US500") >= 0 ||
         StringFind(s, "SPX") >= 0 || StringFind(s, "DAX") >= 0 ||
         StringFind(s, "GER") >= 0 || StringFind(s, "DE40") >= 0 ||
         StringFind(s, "UK100") >= 0 || StringFind(s, "JP225") >= 0 ||
         StringFind(s, "NDX") >= 0)
         return(RISK_GROUP_INDEX);

      //--- FX zuletzt: zwei bekannte Waehrungscodes im Namen
      string ccy[] = {"USD","EUR","GBP","JPY","CHF","AUD","NZD","CAD","SEK","NOK"};
      int hits = 0;
      for(int i = 0; i < ArraySize(ccy); i++)
         if(StringFind(s, ccy[i]) >= 0)
            hits++;
      if(hits >= 2)
         return(RISK_GROUP_FX);

      return(RISK_GROUP_OTHER);
     }
  };

#endif // NEXUS_SYMBOLUTILS_MQH
//+------------------------------------------------------------------+
