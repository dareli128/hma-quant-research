//+------------------------------------------------------------------+
//|                                                       HMA_EA.mq5 |
//|                        Hull Moving Average Cross Strategy        |
//|                         EURUSD M15 — Stop & Reverse              |
//+------------------------------------------------------------------+
#property copyright   "HMA_EA"
#property version     "1.00"
#property strict

#include <Trade\Trade.mqh>

//--- Paramètres d'entrée
input int    Inp_HMA_Fast      = 9;          // Période HMA rapide
input int    Inp_HMA_Slow      = 21;         // Période HMA lente
input int    Inp_HMA_Trend     = 55;         // Période HMA tendance
input int    Inp_ATR_Period    = 14;         // Période ATR
input int    Inp_ATR_MA_Period = 20;         // Période MA de l'ATR (filtre volatilité)
input double Inp_RiskPercent   = 1.0;        // % capital risqué par trade
input double Inp_SL_ATR_Mult   = 1.5;        // Multiplicateur ATR → Stop Loss
input double Inp_TP_ATR_Mult   = 3.0;        // Multiplicateur ATR → Take Profit
input double Inp_MaxSpread     = 1.5;        // Spread maximum autorisé (pips)
input int    Inp_Slippage      = 10;         // Slippage maximum (points)
input long   Inp_MagicNumber   = 20250307;   // Numéro magique (ID ordres)
input string Inp_Comment       = "HMA_EA";   // Commentaire des ordres

//--- Variables globales
CTrade        trade;
int           atrHandle       = INVALID_HANDLE;
double        pipFactor        = 1.0;
int           minBarsRequired  = 0;
datetime      lastBarTime      = 0;

//+------------------------------------------------------------------+
//| Fonction WMA — Weighted Moving Average                           |
//+------------------------------------------------------------------+
double WMA(const double &src[], int period, int startIdx)
{
   if(period <= 0) return 0.0;
   double weightSum = 0.0;
   double sum       = 0.0;
   int    n         = period;

   for(int i = 0; i < n; i++)
   {
      int    idx    = startIdx + i;   // i=0 → plus récent
      double weight = (double)(n - i);
      sum       += src[idx] * weight;
      weightSum += weight;
   }
   if(weightSum == 0.0) return 0.0;
   return sum / weightSum;
}

//+------------------------------------------------------------------+
//| Fonction HMA — Hull Moving Average                               |
//| Calcule la HMA pour la bougie à l'index [shift] du tableau close |
//+------------------------------------------------------------------+
double HMA(const double &price[], int period, int shift)
{
   int sqrtPeriod = (int)MathMax(2.0, MathSqrt((double)period));
   int halfPeriod = (int)MathMax(1, period / 2);

   // Nombre de barres nécessaires pour construire raw_series
   // Le plus grand offset nécessaire est : shift + period - 1
   int barsNeeded = shift + period;
   if((int)ArraySize(price) < barsNeeded) return 0.0;

   // Construire raw_series de taille sqrtPeriod
   // Chaque élément k : raw[k] = 2*WMA(half, shift+k) - WMA(full, shift+k)
   double raw_series[];
   ArrayResize(raw_series, sqrtPeriod);

   for(int k = 0; k < sqrtPeriod; k++)
   {
      int offset = shift + k;
      // Vérification des bornes
      if(offset + period - 1 >= (int)ArraySize(price)) return 0.0;

      double wma_full = WMA(price, period,     offset);
      double wma_half = WMA(price, halfPeriod, offset);
      raw_series[k]   = 2.0 * wma_half - wma_full;
   }

   // WMA finale sur raw_series (index 0 = plus récent)
   return WMA(raw_series, sqrtPeriod, 0);
}

//+------------------------------------------------------------------+
//| OnInit                                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   // Détection auto 4/5 chiffres
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   pipFactor  = (digits == 5 || digits == 3) ? 10.0 : 1.0;

   // Barres minimales requises
   minBarsRequired = Inp_HMA_Trend + (int)MathSqrt((double)Inp_HMA_Trend) + 5;

   // Initialisation du handle ATR
   atrHandle = iATR(_Symbol, PERIOD_M15, Inp_ATR_Period);
   if(atrHandle == INVALID_HANDLE)
   {
      Print("Erreur création handle ATR : ", GetLastError());
      return INIT_FAILED;
   }

   // Configuration CTrade
   trade.SetExpertMagicNumber(Inp_MagicNumber);
   trade.SetDeviationInPoints(Inp_Slippage);
   trade.SetTypeFilling(ORDER_FILLING_FOK);

   Print("HMA_EA initialisé — Symbol: ", _Symbol,
         " | Digits: ", digits,
         " | PipFactor: ", pipFactor,
         " | MinBars: ", minBarsRequired);

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| OnDeinit                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(atrHandle != INVALID_HANDLE)
      IndicatorRelease(atrHandle);

   Print("HMA_EA déinitialisé. Raison : ", reason);
}

//+------------------------------------------------------------------+
//| OnTick                                                            |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- Exécution uniquement à l'ouverture d'une nouvelle bougie M15
   datetime currentBarTime = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M15, SERIES_LASTBAR_DATE);
   if(currentBarTime == lastBarTime) return;
   lastBarTime = currentBarTime;

   //--- Vérification du nombre de barres disponibles
   int totalBars = Bars(_Symbol, PERIOD_M15);
   if(totalBars < minBarsRequired + Inp_ATR_MA_Period + 5)
   {
      Print("Barres insuffisantes : ", totalBars, " / requis : ", minBarsRequired);
      return;
   }

   //--- Récupération des prix de clôture (bougies fermées, série inversée)
   int    barsToLoad = minBarsRequired + 5;
   double close[];
   ArraySetAsSeries(close, true);   // index 0 = bougie la plus récente
   if(CopyClose(_Symbol, PERIOD_M15, 0, barsToLoad, close) < barsToLoad)
   {
      Print("Erreur CopyClose : ", GetLastError());
      return;
   }

   //--- Récupération buffer ATR
   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   int atrCopied = CopyBuffer(atrHandle, 0, 0, Inp_ATR_MA_Period + 2, atrBuf);
   if(atrCopied < Inp_ATR_MA_Period + 1)
   {
      Print("Erreur CopyBuffer ATR (", atrCopied, ") : ", GetLastError());
      return;
   }

   //--- atr0 = valeur ATR sur la bougie fermée (index Inp_ATR_MA_Period = la plus ancienne copiée)
   double atr0  = atrBuf[Inp_ATR_MA_Period];
   double atrMA = 0.0;
   for(int i = 0; i < Inp_ATR_MA_Period; i++)
      atrMA += atrBuf[i];
   atrMA /= (double)Inp_ATR_MA_Period;

   bool volatilityOK = (atr0 > atrMA);

   //--- Vérification du spread
   MqlTick lastTick;
   if(!SymbolInfoTick(_Symbol, lastTick))
   {
      Print("Erreur SymbolInfoTick : ", GetLastError());
      return;
   }
   double spreadPips = (lastTick.ask - lastTick.bid) / (_Point * pipFactor);
   if(spreadPips > Inp_MaxSpread)
   {
      Print("Spread trop large : ", DoubleToString(spreadPips, 1), " pips (max ", Inp_MaxSpread, ")");
      return;
   }

   //--- Pré-condition filtre volatilité
   if(!volatilityOK)
   {
      // Print("Volatilité insuffisante — ATR0=", atr0, " ATR_MA=", atrMA);
      return;
   }

   //--- Calcul des valeurs HMA (shifts 1 et 2 — bougies fermées)
   // shift=1 → bougie fermée (n-1), shift=2 → bougie avant (n-2)
   double hmaFast1  = HMA(close, Inp_HMA_Fast,  1);
   double hmaFast2  = HMA(close, Inp_HMA_Fast,  2);
   double hmaSlow1  = HMA(close, Inp_HMA_Slow,  1);
   double hmaSlow2  = HMA(close, Inp_HMA_Slow,  2);
   double hmaTrend1 = HMA(close, Inp_HMA_Trend, 1);

   if(hmaFast1 == 0.0 || hmaSlow1 == 0.0 || hmaTrend1 == 0.0)
   {
      Print("Calcul HMA invalide — barres insuffisantes.");
      return;
   }

   //--- Détection signal
   bool signalLong  = (hmaFast2 <= hmaSlow2) && (hmaFast1 > hmaSlow1) && (close[1] > hmaTrend1);
   bool signalShort = (hmaFast2 >= hmaSlow2) && (hmaFast1 < hmaSlow1) && (close[1] < hmaTrend1);

   if(!signalLong && !signalShort) return;

   //--- Calcul du lot
   double balance  = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmt  = balance * Inp_RiskPercent / 100.0;
   double slPrice  = atr0 * Inp_SL_ATR_Mult;
   double tpPrice  = atr0 * Inp_TP_ATR_Mult;
   double slPips   = slPrice / (_Point * pipFactor);

   if(slPips <= 0.0)
   {
      Print("slPips invalide : ", slPips);
      return;
   }

   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE) * pipFactor;
   if(tickValue <= 0.0)
   {
      Print("Tick value invalide : ", tickValue);
      return;
   }

   double lotRaw  = riskAmt / (slPips * tickValue);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lotMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);

   // Arrondi inférieur au step
   double lot = MathFloor(lotRaw / lotStep) * lotStep;
   lot = MathMax(lotMin, MathMin(lotMax, lot));

   if(lot < lotMin)
   {
      Print("Lot calculé (", DoubleToString(lot, 2), ") inférieur au minimum (", lotMin, ") — trade ignoré.");
      return;
   }

   //--- Vérification distance minimale SL/TP
   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slPrice < minDist || tpPrice < minDist)
   {
      Print("SL/TP trop proche du prix (stops level) — trade ignoré. SL=", slPrice, " TP=", tpPrice, " MinDist=", minDist);
      return;
   }

   //--- Fermeture position inverse (Stop & Reverse)
   CloseOppositePositions(signalLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY);

   //--- Vérification qu'aucune position dans le même sens n'existe déjà
   if(HasPosition(signalLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL)) return;

   //--- Exécution ordre
   double ask = lastTick.ask;
   double bid = lastTick.bid;

   bool result = false;
   if(signalLong)
   {
      double sl = NormalizeDouble(ask - slPrice, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      double tp = NormalizeDouble(ask + tpPrice, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      result = trade.Buy(lot, _Symbol, ask, sl, tp, Inp_Comment);
   }
   else // signalShort
   {
      double sl = NormalizeDouble(bid + slPrice, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      double tp = NormalizeDouble(bid - tpPrice, (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS));
      result = trade.Sell(lot, _Symbol, bid, sl, tp, Inp_Comment);
   }

   if(!result)
   {
      Print("Erreur ouverture ordre [", GetLastError(), "] : ", trade.ResultRetcodeDescription());
   }
   else
   {
      Print("Ordre exécuté — ",
            signalLong ? "BUY" : "SELL",
            " | Lot: ", DoubleToString(lot, 2),
            " | SL: ", DoubleToString(slPrice / _Point, 0), " pts",
            " | TP: ", DoubleToString(tpPrice / _Point, 0), " pts",
            " | ATR0: ", DoubleToString(atr0 / _Point, 0), " pts");
   }
}

//+------------------------------------------------------------------+
//| Ferme toutes les positions d'un type donné pour ce symbole/magic |
//+------------------------------------------------------------------+
void CloseOppositePositions(ENUM_POSITION_TYPE typeToClose)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL)           != _Symbol)          continue;
      if(PositionGetInteger(POSITION_MAGIC)           != Inp_MagicNumber)  continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) != typeToClose) continue;

      if(!trade.PositionClose(ticket))
         Print("Erreur fermeture position [", ticket, "] : ", trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| Vérifie si une position d'un type donné est déjà ouverte        |
//+------------------------------------------------------------------+
bool HasPosition(ENUM_POSITION_TYPE posType)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL)           != _Symbol)         continue;
      if(PositionGetInteger(POSITION_MAGIC)           != Inp_MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == posType) return true;
   }
   return false;
}
//+------------------------------------------------------------------+
