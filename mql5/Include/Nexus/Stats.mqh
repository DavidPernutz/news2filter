//+------------------------------------------------------------------+
//|                                                        Stats.mqh |
//|   Nexus Framework - Kennzahlen aus geschlossenen Trades           |
//+------------------------------------------------------------------+
//  Zweck: Dieselbe Rechnung, die man sonst per Auge aus dem Tester-
//  Report abliest (Profit Factor, Max Drawdown, Trade-Anzahl), hier
//  einmal fest programmiert - damit sie als Zahl weiterverarbeitet
//  werden kann (siehe OnTester() in NexusEA.mq5), statt jedes Mal
//  manuell in den HTML-Report zu schauen.
//
//  Bewusst OHNE TesterStatistics(): die genaue Schreibweise der
//  ENUM_STATISTICS-Konstanten laesst sich hier nicht gegen einen
//  Compiler pruefen, ein Tippfehler darin waere ein stiller
//  Kompilierfehler. Die Werte werden deshalb direkt aus dem
//  Deal-Verlauf rekonstruiert - etwas mehr Code, aber ohne Abhaengigkeit
//  von Konstanten, die hier nicht verifizierbar sind.
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_STATS_MQH
#define NEXUS_STATS_MQH

struct SRunStats
  {
   int               trades;
   int               wins;
   int               losses;
   double            net_profit;
   double            gross_profit;
   double            gross_loss;      // positiv gespeichert (Betrag)
   double            profit_factor;   // 0, wenn keine Verlusttrades vorhanden (nicht definiert)
   double            max_dd_pct;      // relativ zum jeweiligen Equity-Peak
   double            win_rate;        // 0..100

                     SRunStats() { Reset(); }
   void              Reset()
     {
      trades        = 0;
      wins          = 0;
      losses        = 0;
      net_profit    = 0.0;
      gross_profit  = 0.0;
      gross_loss    = 0.0;
      profit_factor = 0.0;
      max_dd_pct    = 0.0;
      win_rate      = 0.0;
     }
  };

class CStats
  {
public:
   //--- Kennzahlen aus allen geschlossenen Deals einer/mehrerer Magic
   //--- Numbers im Zeitraum [from, to]. magics leer = alle Deals des
   //--- aktuellen Kontos/Tests.
   static bool       Compute(const datetime from,
                             const datetime to,
                             const ulong &magics[],
                             SRunStats &out)
     {
      out.Reset();

      if(!HistorySelect(from, to))
         return(false);

      int deals = HistoryDealsTotal();
      if(deals <= 0)
         return(true);                 // valide Antwort: keine Trades

      //--- Chronologisch sortieren, damit die Equity-Kurve stimmt.
      //--- HistoryDealsTotal() liefert i.d.R. bereits zeitlich
      //--- aufsteigend; ein Ticket-Array wird trotzdem explizit
      //--- sortiert, um sich darauf nicht zu verlassen.
      ulong tickets[];
      datetime times[];
      ArrayResize(tickets, deals);
      ArrayResize(times, deals);
      int n = 0;

      for(int i = 0; i < deals; i++)
        {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0)
            continue;
         if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY) != DEAL_ENTRY_OUT)
            continue;

         if(ArraySize(magics) > 0)
           {
            ulong magic = (ulong)HistoryDealGetInteger(ticket, DEAL_MAGIC);
            bool match = false;
            for(int k = 0; k < ArraySize(magics); k++)
               if(magics[k] == magic) { match = true; break; }
            if(!match)
               continue;
           }

         tickets[n] = ticket;
         times[n]   = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);
         n++;
        }

      if(n == 0)
         return(true);

      //--- einfacher Insertion-Sort nach Zeit: n ist im Backtest-Kontext
      //--- klein genug (Trades, nicht Ticks), Komplexität ist irrelevant
      for(int i = 1; i < n; i++)
        {
         ulong    t_tk = tickets[i];
         datetime t_tm = times[i];
         int j = i - 1;
         while(j >= 0 && times[j] > t_tm)
           {
            tickets[j + 1] = tickets[j];
            times[j + 1]   = times[j];
            j--;
           }
         tickets[j + 1] = t_tk;
         times[j + 1]   = t_tm;
        }

      double equity      = 0.0;   // relative Kurve, Startpunkt 0
      double peak         = 0.0;
      double max_dd_money = 0.0;
      double peak_at_dd   = 0.0;  // Peak-Stand, bei dem der groesste DD auftrat

      for(int i = 0; i < n; i++)
        {
         ulong ticket = tickets[i];
         double pnl = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                    + HistoryDealGetDouble(ticket, DEAL_SWAP)
                    + HistoryDealGetDouble(ticket, DEAL_COMMISSION);

         out.trades++;
         out.net_profit += pnl;

         if(pnl > 0.0) { out.wins++;   out.gross_profit += pnl; }
         else
            if(pnl < 0.0) { out.losses++; out.gross_loss += (-pnl); }

         equity += pnl;
         if(equity > peak)
            peak = equity;

         double dd = peak - equity;
         if(dd > max_dd_money)
           {
            max_dd_money = dd;
            peak_at_dd   = peak;
           }
        }

      //--- Drawdown relativ zum Einsatzkapital ausdruecken: Peak ist
      //--- eine RELATIVE Kurve ab 0, das reale Referenzkapital ist die
      //--- Anfangseinlage. Ohne TesterStatistics() ist die exakte
      //--- Anfangseinlage hier nicht sicher verfuegbar, deshalb wird
      //--- konservativ auf die aktuelle Kontobasis bezogen (Balance
      //--- abzueglich des in diesem Zeitraum gemachten Nettogewinns).
      double base = AccountInfoDouble(ACCOUNT_BALANCE) - out.net_profit;
      if(base <= 0.0)
         base = AccountInfoDouble(ACCOUNT_BALANCE);
      if(base > 0.0)
         out.max_dd_pct = (max_dd_money / (base + peak_at_dd)) * 100.0;

      if(out.gross_loss > 0.0)
         out.profit_factor = out.gross_profit / out.gross_loss;

      if(out.trades > 0)
         out.win_rate = 100.0 * out.wins / out.trades;

      return(true);
     }

   //--- Zusammengesetzter Score fuer den MT5-Optimizer (siehe OnTester()
   //--- in NexusEA.mq5). Bestraft explizit das, was ein reiner
   //--- Netto-Gewinn-Score NICHT bestraft: zu wenige Trades (Zufall
   //--- nicht ausschliessbar), schwache Profit Factor, hohen Drawdown.
   //--- Rueckgabe 0.0 = Kandidat faellt durch die Mindestkriterien.
   static double     RobustnessScore(const SRunStats &s,
                                     const int min_trades,
                                     const double min_profit_factor,
                                     const double max_allowed_dd_pct)
     {
      if(s.trades < min_trades)
         return(0.0);
      if(s.net_profit <= 0.0)
         return(0.0);
      if(s.profit_factor > 0.0 && s.profit_factor < min_profit_factor)
         return(0.0);
      if(s.max_dd_pct > max_allowed_dd_pct)
         return(0.0);

      double dd_penalty = 1.0 + s.max_dd_pct;             // hoeherer DD -> kleinerer Score
      double pf_bonus    = MathMin(s.profit_factor, 3.0);  // PF ueber 3 nicht weiter belohnen (meist Overfitting-Symptom)

      return(s.net_profit * pf_bonus / dd_penalty);
     }
  };

#endif // NEXUS_STATS_MQH
//+------------------------------------------------------------------+
