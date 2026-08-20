//+------------------------------------------------------------------+
//|                                                      Journal.mqh |
//|    Nexus Framework - CSV-Journal je Modul (Basis fuer Korrelation)|
//+------------------------------------------------------------------+
//  Warum: Ohne getrennte Zahlen pro Modul weisst du nie, welches Modul
//  den Ertrag traegt und welches nur mitlaeuft. Die Tagesdatei ist
//  ausserdem die Rohdatenbasis, um die Korrelation der Module
//  auszurechnen - und genau die entscheidet, ob ein Portfolio aus
//  mehreren Strategien den Drawdown wirklich glaettet.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_JOURNAL_MQH
#define NEXUS_JOURNAL_MQH

#include "Types.mqh"
#include "Logger.mqh"

class CJournal
  {
private:
   bool              m_enabled;
   string            m_dir;
   string            m_trades_file;
   string            m_daily_file;

   ulong             m_magics[];
   string            m_names[];

   datetime          m_last_snapshot_day;

   bool              AppendLine(const string filename, const string header, const string line)
     {
      if(!m_enabled)
         return(false);

      bool is_new = !FileIsExist(filename);

      int h = FileOpen(filename, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI);
      if(h == INVALID_HANDLE)
        {
         CLogger::Warn("Journal",
                       StringFormat("Datei '%s' nicht schreibbar (err=%d)", filename, GetLastError()));
         return(false);
        }

      FileSeek(h, 0, SEEK_END);
      if(is_new && header != "")
         FileWrite(h, header);
      FileWrite(h, line);
      FileClose(h);
      return(true);
     }

   //--- Geschlossene PnL eines Moduls innerhalb eines Zeitraums.
   //--- Summiert Profit + Swap + Kommission, damit die Zahl der
   //--- Realitaet entspricht und nicht der Brutto-Illusion.
   double            ClosedProfit(const ulong magic,
                                  const datetime from,
                                  const datetime to,
                                  int &trade_count) const
     {
      trade_count = 0;
      double total = 0.0;

      if(!HistorySelect(from, to))
         return(0.0);

      int deals = HistoryDealsTotal();
      for(int i = 0; i < deals; i++)
        {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0)
            continue;
         if((ulong)HistoryDealGetInteger(ticket, DEAL_MAGIC) != magic)
            continue;
         if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY) != DEAL_ENTRY_OUT)
            continue;

         total += HistoryDealGetDouble(ticket, DEAL_PROFIT)
                  + HistoryDealGetDouble(ticket, DEAL_SWAP)
                  + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
         trade_count++;
        }
      return(total);
     }

public:
                     CJournal()
     {
      m_enabled           = false;
      m_dir               = "Nexus";
      m_last_snapshot_day = 0;
     }

   bool              Init(const string instance_id, const bool enabled)
     {
      //--- In der Optimierung schreiben dutzende Agenten parallel - das
      //--- Journal waere wertlos und wuerde nur bremsen.
      m_enabled = enabled && !MQLInfoInteger(MQL_OPTIMIZATION);
      if(!m_enabled)
         return(true);

      string suffix = MQLInfoInteger(MQL_TESTER) ? "_test" : "";
      m_trades_file = StringFormat("%s\\%s%s_trades.csv", m_dir, instance_id, suffix);
      m_daily_file  = StringFormat("%s\\%s%s_daily.csv",  m_dir, instance_id, suffix);

      m_last_snapshot_day = DayStart(TimeCurrent());

      CLogger::Info("Journal",
                    StringFormat("aktiv -> MQL5\\Files\\%s und %s", m_trades_file, m_daily_file));
      return(true);
     }

   void              RegisterModule(const ulong magic, const string name)
     {
      int n = ArraySize(m_magics);
      ArrayResize(m_magics, n + 1);
      ArrayResize(m_names,  n + 1);
      m_magics[n] = magic;
      m_names[n]  = name;
     }

   void              LogEntry(const string module_name,
                              const string symbol,
                              const ENUM_SIGNAL_DIR dir,
                              const double lots,
                              const double entry,
                              const double sl,
                              const double tp,
                              const string tag,
                              const ulong  ticket)
     {
      if(!m_enabled)
         return;

      string header = "time;module;symbol;dir;lots;entry;sl;tp;risk_price_dist;tag;ticket";
      string line = StringFormat("%s;%s;%s;%s;%.2f;%.5f;%.5f;%.5f;%.5f;%s;%I64u",
                                 TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
                                 module_name, symbol,
                                 (dir == SIGNAL_BUY) ? "BUY" : "SELL",
                                 lots, entry, sl, tp, MathAbs(entry - sl), tag, ticket);
      AppendLine(m_trades_file, header, line);
     }

   void              LogReject(const string module_name,
                               const string symbol,
                               const ENUM_SIGNAL_DIR dir,
                               const ENUM_REJECT_REASON reason)
     {
      if(!m_enabled)
         return;

      string header = "time;module;symbol;dir;lots;entry;sl;tp;risk_price_dist;tag;ticket";
      string line = StringFormat("%s;%s;%s;%s;0.00;0.00000;0.00000;0.00000;0.00000;REJECT:%s;0",
                                 TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
                                 module_name, symbol,
                                 (dir == SIGNAL_BUY) ? "BUY" : "SELL",
                                 RejectReasonToString(reason));
      AppendLine(m_trades_file, header, line);
     }

   //--- Einmal pro Tag: eine Zeile je Modul mit der geschlossenen PnL
   //--- des Vortages. Genau diese Spalten brauchst du spaeter fuer die
   //--- Korrelationsmatrix zwischen den Modulen.
   void              MaybeWriteDailySnapshot()
     {
      if(!m_enabled)
         return;

      datetime today = DayStart(TimeCurrent());
      if(today == m_last_snapshot_day)
         return;

      datetime from = m_last_snapshot_day;
      datetime to   = today;

      string header = "date;module;magic;closed_pnl;trades;equity_end";
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);

      for(int i = 0; i < ArraySize(m_magics); i++)
        {
         int cnt = 0;
         double pnl = ClosedProfit(m_magics[i], from, to, cnt);

         string line = StringFormat("%s;%s;%I64u;%.2f;%d;%.2f",
                                    TimeToString(from, TIME_DATE),
                                    m_names[i], m_magics[i], pnl, cnt, equity);
         AppendLine(m_daily_file, header, line);
        }

      m_last_snapshot_day = today;
     }

   //--- Am Ende eines Laufs: kompakte Bilanz je Modul ins Log.
   //--- Zeigt sofort, welches Modul traegt und welches nur Kosten macht.
   void              PrintSummary(const datetime from)
     {
      double grand_total = 0.0;
      int    grand_count = 0;

      CLogger::Info("Journal", "----- Bilanz je Modul -----");
      for(int i = 0; i < ArraySize(m_magics); i++)
        {
         int cnt = 0;
         double pnl = ClosedProfit(m_magics[i], from, TimeCurrent() + 86400, cnt);
         grand_total += pnl;
         grand_count += cnt;

         CLogger::Info("Journal",
                       StringFormat("%-24s trades=%-4d pnl=%10.2f  (%.2f pro Trade)",
                                    m_names[i], cnt, pnl,
                                    (cnt > 0) ? pnl / cnt : 0.0));
        }
      CLogger::Info("Journal",
                    StringFormat("%-24s trades=%-4d pnl=%10.2f", "GESAMT", grand_count, grand_total));
     }
  };

#endif // NEXUS_JOURNAL_MQH
//+------------------------------------------------------------------+
