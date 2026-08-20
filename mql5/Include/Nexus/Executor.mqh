//+------------------------------------------------------------------+
//|                                                     Executor.mqh |
//|         Nexus Framework - Orderausfuehrung mit Broker-Realitaet   |
//+------------------------------------------------------------------+
#property copyright "news2filter"
#ifndef NEXUS_EXECUTOR_MQH
#define NEXUS_EXECUTOR_MQH

#include <Trade/Trade.mqh>
#include "Types.mqh"
#include "Logger.mqh"
#include "SymbolUtils.mqh"

class CExecutor
  {
private:
   CTrade            m_trade;
   int               m_max_retries;
   int               m_slippage_points;

   //--- Der Broker gibt vor, welche Fuellart er akzeptiert. Falsche
   //--- Fuellart ist eine der haeufigsten Ursachen fuer Order-Rejects.
   void              ApplyFillingMode(const string symbol)
     {
      long modes = SymbolInfoInteger(symbol, SYMBOL_FILLING_MODE);

      if((modes & SYMBOL_FILLING_FOK) != 0)
         m_trade.SetTypeFilling(ORDER_FILLING_FOK);
      else
         if((modes & SYMBOL_FILLING_IOC) != 0)
            m_trade.SetTypeFilling(ORDER_FILLING_IOC);
         else
            m_trade.SetTypeFilling(ORDER_FILLING_RETURN);
     }

   //--- Nur diese Retcodes lohnen einen erneuten Versuch
   bool              IsRetryable(const uint retcode) const
     {
      return(retcode == TRADE_RETCODE_REQUOTE      ||
             retcode == TRADE_RETCODE_PRICE_CHANGED ||
             retcode == TRADE_RETCODE_PRICE_OFF     ||
             retcode == TRADE_RETCODE_TIMEOUT       ||
             retcode == TRADE_RETCODE_CONNECTION);
     }

public:
                     CExecutor()
     {
      m_max_retries     = 3;
      m_slippage_points = 20;
     }

   void              Configure(const int max_retries, const int slippage_points)
     {
      m_max_retries     = max_retries;
      m_slippage_points = slippage_points;
     }

   //--- Marktposition eroeffnen. Gibt das Ticket zurueck oder 0.
   ulong             OpenPosition(const string symbol,
                                  const ENUM_SIGNAL_DIR dir,
                                  const double lots,
                                  const double sl,
                                  const double tp,
                                  const ulong  magic,
                                  const string comment)
     {
      if(!CSymbolUtils::Ensure(symbol))
         return(0);

      m_trade.SetExpertMagicNumber(magic);
      m_trade.SetDeviationInPoints(m_slippage_points);
      m_trade.SetAsyncMode(false);
      ApplyFillingMode(symbol);

      double n_sl = CSymbolUtils::NormalizePrice(symbol, sl);
      double n_tp = (tp > 0.0) ? CSymbolUtils::NormalizePrice(symbol, tp) : 0.0;

      for(int attempt = 1; attempt <= m_max_retries; attempt++)
        {
         double price = (dir == SIGNAL_BUY)
                        ? SymbolInfoDouble(symbol, SYMBOL_ASK)
                        : SymbolInfoDouble(symbol, SYMBOL_BID);

         //--- Zwischen Signal und Ausfuehrung kann der Preis gelaufen sein.
         //--- Dann ist der Stop womoeglich schon auf der falschen Seite.
         if((dir == SIGNAL_BUY  && n_sl >= price) ||
            (dir == SIGNAL_SELL && n_sl <= price))
           {
            CLogger::Warn("Exec",
                          StringFormat("%s: Preis ist ueber den Stop gelaufen (Preis=%.5f SL=%.5f) - verworfen",
                                       symbol, price, n_sl));
            return(0);
           }

         bool ok = (dir == SIGNAL_BUY)
                   ? m_trade.Buy(lots, symbol, 0.0, n_sl, n_tp, comment)
                   : m_trade.Sell(lots, symbol, 0.0, n_sl, n_tp, comment);

         uint retcode = m_trade.ResultRetcode();

         if(ok && (retcode == TRADE_RETCODE_DONE ||
                   retcode == TRADE_RETCODE_DONE_PARTIAL ||
                   retcode == TRADE_RETCODE_PLACED))
           {
            ulong ticket = m_trade.ResultOrder();
            CLogger::Info("Exec",
                          StringFormat("%s %s %.2f Lot @ %.5f SL=%.5f TP=%.5f magic=%I64u ticket=%I64u",
                                       symbol,
                                       (dir == SIGNAL_BUY) ? "BUY" : "SELL",
                                       m_trade.ResultVolume(), m_trade.ResultPrice(),
                                       n_sl, n_tp, magic, ticket));
            return(ticket);
           }

         CLogger::Warn("Exec",
                       StringFormat("%s: Versuch %d/%d fehlgeschlagen retcode=%u (%s)",
                                    symbol, attempt, m_max_retries,
                                    retcode, m_trade.ResultRetcodeDescription()));

         if(!IsRetryable(retcode))
            break;

         Sleep(200);
        }

      return(0);
     }

   //--- Stop-Loss (und optional TP) einer offenen Position aendern
   bool              ModifyStops(const ulong ticket, const double sl, const double tp)
     {
      if(!PositionSelectByTicket(ticket))
         return(false);

      string symbol = PositionGetString(POSITION_SYMBOL);
      double cur_sl = PositionGetDouble(POSITION_SL);
      double cur_tp = PositionGetDouble(POSITION_TP);

      double n_sl = CSymbolUtils::NormalizePrice(symbol, sl);
      double n_tp = (tp > 0.0) ? CSymbolUtils::NormalizePrice(symbol, tp) : cur_tp;

      //--- Sinnlose Modify-Requests vermeiden (kosten nur Server-Roundtrips)
      if(MathAbs(n_sl - cur_sl) < SymbolInfoDouble(symbol, SYMBOL_POINT) &&
         MathAbs(n_tp - cur_tp) < SymbolInfoDouble(symbol, SYMBOL_POINT))
         return(true);

      m_trade.SetExpertMagicNumber((ulong)PositionGetInteger(POSITION_MAGIC));

      if(!m_trade.PositionModify(ticket, n_sl, n_tp))
        {
         CLogger::Warn("Exec",
                       StringFormat("PositionModify ticket=%I64u fehlgeschlagen retcode=%u (%s)",
                                    ticket, m_trade.ResultRetcode(),
                                    m_trade.ResultRetcodeDescription()));
         return(false);
        }

      CLogger::Info("Exec",
                    StringFormat("SL angepasst ticket=%I64u %.5f -> %.5f", ticket, cur_sl, n_sl));
      return(true);
     }

   bool              ClosePosition(const ulong ticket, const string reason)
     {
      if(!PositionSelectByTicket(ticket))
         return(false);

      m_trade.SetExpertMagicNumber((ulong)PositionGetInteger(POSITION_MAGIC));
      ApplyFillingMode(PositionGetString(POSITION_SYMBOL));
      m_trade.SetDeviationInPoints(m_slippage_points);

      if(!m_trade.PositionClose(ticket))
        {
         CLogger::Warn("Exec",
                       StringFormat("PositionClose ticket=%I64u fehlgeschlagen retcode=%u (%s)",
                                    ticket, m_trade.ResultRetcode(),
                                    m_trade.ResultRetcodeDescription()));
         return(false);
        }

      CLogger::Info("Exec", StringFormat("Position geschlossen ticket=%I64u (%s)", ticket, reason));
      return(true);
     }
  };

#endif // NEXUS_EXECUTOR_MQH
//+------------------------------------------------------------------+
