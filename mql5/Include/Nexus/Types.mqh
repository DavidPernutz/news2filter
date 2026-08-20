//+------------------------------------------------------------------+
//|                                                        Types.mqh |
//|                    Nexus Framework - gemeinsame Typen und Structs |
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_TYPES_MQH
#define NEXUS_TYPES_MQH

//--- Signalrichtung, die ein Strategiemodul zurueckgibt
enum ENUM_SIGNAL_DIR
  {
   SIGNAL_NONE = 0,
   SIGNAL_BUY  = 1,
   SIGNAL_SELL = -1
  };

//--- Korrelationsgruppen. Der RiskManager deckelt das Risiko je Gruppe,
//--- damit nicht mehrere Module gleichzeitig dieselbe Wette eingehen.
enum ENUM_RISK_GROUP
  {
   RISK_GROUP_FX       = 0,
   RISK_GROUP_CRYPTO   = 1,
   RISK_GROUP_INDEX    = 2,
   RISK_GROUP_METAL    = 3,
   RISK_GROUP_ENERGY   = 4,
   RISK_GROUP_OTHER    = 5
  };
#define RISK_GROUP_COUNT 6

//--- Warum ein Signal abgelehnt wurde (fuer Logging/Diagnose)
enum ENUM_REJECT_REASON
  {
   REJECT_NONE = 0,
   REJECT_DAILY_LOSS_STOP,
   REJECT_MAX_POSITIONS_TOTAL,
   REJECT_MAX_POSITIONS_MODULE,
   REJECT_TOTAL_RISK_CAP,
   REJECT_GROUP_RISK_CAP,
   REJECT_SYMBOL_ALREADY_OPEN,
   REJECT_LOT_BELOW_MIN,
   REJECT_MARGIN,
   REJECT_INVALID_STOPS,
   REJECT_TRADE_NOT_ALLOWED,
   REJECT_MAX_TRADES_PER_DAY,
   REJECT_SPREAD
  };

//--- Ein Signal ist eine reine Absichtserklaerung des Moduls.
//--- Die Losgroesse bestimmt NICHT das Modul, sondern der RiskManager.
struct SSignal
  {
   ENUM_SIGNAL_DIR   dir;
   double            sl;         // absoluter Preis, Pflichtfeld
   double            tp;         // absoluter Preis, 0 = kein TP
   string            tag;        // kurzer Text fuer Journal/Kommentar

                     SSignal() { Reset(); }
   void              Reset()
     {
      dir = SIGNAL_NONE;
      sl  = 0.0;
      tp  = 0.0;
      tag = "";
     }
   bool              IsValid() const { return(dir != SIGNAL_NONE && sl > 0.0); }
  };

//--- Laufzeit-Zustand einer offenen Position, den das Modul fuer
//--- Break-Even und Trailing braucht.
struct SPositionState
  {
   ulong             ticket;
   double            init_risk;     // Abstand Entry -> initialer SL (Preis)
   double            entry;
   bool              be_applied;

                     SPositionState()
     {
      ticket     = 0;
      init_risk  = 0.0;
      entry      = 0.0;
      be_applied = false;
     }
  };

//--- Textausgabe fuer Ablehnungsgruende
string RejectReasonToString(const ENUM_REJECT_REASON reason)
  {
   switch(reason)
     {
      case REJECT_NONE:                   return("ok");
      case REJECT_DAILY_LOSS_STOP:        return("Tagesverlust-Stop aktiv");
      case REJECT_MAX_POSITIONS_TOTAL:    return("max. Positionen gesamt erreicht");
      case REJECT_MAX_POSITIONS_MODULE:   return("max. Positionen im Modul erreicht");
      case REJECT_TOTAL_RISK_CAP:         return("Gesamtrisiko-Limit erreicht");
      case REJECT_GROUP_RISK_CAP:         return("Gruppenrisiko-Limit erreicht");
      case REJECT_SYMBOL_ALREADY_OPEN:    return("Symbol bereits belegt");
      case REJECT_LOT_BELOW_MIN:          return("berechnetes Lot unter Broker-Minimum");
      case REJECT_MARGIN:                 return("nicht genug freie Margin");
      case REJECT_INVALID_STOPS:          return("SL/TP verletzt Broker-Mindestabstand");
      case REJECT_TRADE_NOT_ALLOWED:      return("Handel nicht erlaubt");
      case REJECT_MAX_TRADES_PER_DAY:     return("max. Trades pro Tag erreicht");
      case REJECT_SPREAD:                 return("Spread zu weit");
     }
   return("unbekannt");
  }

string RiskGroupToString(const ENUM_RISK_GROUP grp)
  {
   switch(grp)
     {
      case RISK_GROUP_FX:      return("FX");
      case RISK_GROUP_CRYPTO:  return("CRYPTO");
      case RISK_GROUP_INDEX:   return("INDEX");
      case RISK_GROUP_METAL:   return("METAL");
      case RISK_GROUP_ENERGY:  return("ENERGY");
      case RISK_GROUP_OTHER:   return("OTHER");
     }
   return("OTHER");
  }

//--- Startzeit des aktuellen Servertages
datetime DayStart(const datetime t)
  {
   MqlDateTime dt;
   TimeToStruct(t, dt);
   dt.hour = 0;
   dt.min  = 0;
   dt.sec  = 0;
   return(StructToTime(dt));
  }

//--- Minuten seit Mitternacht (Serverzeit)
int MinutesOfDay(const datetime t)
  {
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return(dt.hour * 60 + dt.min);
  }

//--- Prueft, ob "now" im Fenster [from_min, to_min) liegt.
//--- Fenster ueber Mitternacht (from > to) werden korrekt behandelt.
bool InMinuteWindow(const int now_min, const int from_min, const int to_min)
  {
   if(from_min == to_min)
      return(true);                       // 24h offen
   if(from_min < to_min)
      return(now_min >= from_min && now_min < to_min);
   return(now_min >= from_min || now_min < to_min);
  }

#endif // NEXUS_TYPES_MQH
//+------------------------------------------------------------------+
