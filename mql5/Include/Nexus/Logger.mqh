//+------------------------------------------------------------------+
//|                                                       Logger.mqh |
//|                      Nexus Framework - einheitliches Logging      |
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_LOGGER_MQH
#define NEXUS_LOGGER_MQH

enum ENUM_LOG_LEVEL
  {
   LOG_LEVEL_ERROR = 0,   // nur Fehler
   LOG_LEVEL_WARN  = 1,   // Fehler + Warnungen
   LOG_LEVEL_INFO  = 2,   // + Trades und Zustandswechsel
   LOG_LEVEL_DEBUG = 3    // + jedes geprueftes Signal (im Tester laut!)
  };

class CLogger
  {
private:
   static ENUM_LOG_LEVEL s_level;
   static bool           s_silent_in_optimization;

   static bool       Suppressed()
     {
      return(s_silent_in_optimization && MQLInfoInteger(MQL_OPTIMIZATION));
     }

   static void       Emit(const string tag, const string scope, const string msg)
     {
      PrintFormat("[%s] %s | %s", tag, scope, msg);
     }

public:
   static void       SetLevel(const ENUM_LOG_LEVEL level) { s_level = level; }
   static void       SetSilentInOptimization(const bool v) { s_silent_in_optimization = v; }

   static void       Error(const string scope, const string msg)
     {
      if(Suppressed())
         return;
      Emit("ERR ", scope, msg);
     }

   static void       Warn(const string scope, const string msg)
     {
      if(Suppressed() || s_level < LOG_LEVEL_WARN)
         return;
      Emit("WARN", scope, msg);
     }

   static void       Info(const string scope, const string msg)
     {
      if(Suppressed() || s_level < LOG_LEVEL_INFO)
         return;
      Emit("INFO", scope, msg);
     }

   static void       Debug(const string scope, const string msg)
     {
      if(Suppressed() || s_level < LOG_LEVEL_DEBUG)
         return;
      Emit("DBG ", scope, msg);
     }
  };

ENUM_LOG_LEVEL CLogger::s_level = LOG_LEVEL_INFO;
bool           CLogger::s_silent_in_optimization = true;

#endif // NEXUS_LOGGER_MQH
//+------------------------------------------------------------------+
