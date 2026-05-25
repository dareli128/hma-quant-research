//+------------------------------------------------------------------+
//|                                                    HMA_EA_v2.mq5 |
//|               Hull Moving Average Cross Strategy — v2.0          |
//|        EURUSD M15 + MTF H1 | Régime marché | Volatilité encadrée |
//|        Confirmation signal | Risk réel fiabilisé | DD control     |
//+------------------------------------------------------------------+
#property copyright   "HMA_EA v2"
#property version     "2.00"
#property strict

#include <Trade\Trade.mqh>

//=== GROUPE 1 — HMA ================================================
input group            "=== HMA ==="
input int    Inp_HMA_Fast       = 9;          // Période HMA rapide (M15)
input int    Inp_HMA_Slow       = 21;         // Période HMA lente (M15)
input int    Inp_HMA_Trend      = 55;         // Période HMA tendance (M15)
input int    Inp_HMA_H1         = 21;         // Période HMA filtre directionnel (H1)

//=== GROUPE 2 — ATR & VOLATILITÉ ===================================
input group            "=== ATR & Volatilité ==="
input int    Inp_ATR_Period     = 14;         // Période ATR
input int    Inp_ATR_MA_Period  = 20;         // Période MA ATR (filtre vol. bas)
input double Inp_ATR_Min_Mult   = 1.0;        // ATR0 > ATR_MA × mult_min (vol. suffisante)
input double Inp_ATR_Max_Mult   = 3.0;        // ATR0 < ATR_MA × mult_max (vol. pas chaotique)

//=== GROUPE 3 — FILTRE RÉGIME (ADX) ================================
input group            "=== Filtre Régime ==="
input int    Inp_ADX_Period     = 14;         // Période ADX
input double Inp_ADX_Min        = 20.0;       // ADX minimum pour valider la tendance

//=== GROUPE 4 — CONFIRMATION SIGNAL ================================
input group            "=== Confirmation ==="
input int    Inp_Confirm_Bars   = 2;          // Bougie(s) consécutives confirmant le croisement

//=== GROUPE 5 — MONEY MANAGEMENT ===================================
input group            "=== Money Management ==="
input double Inp_RiskPercent    = 1.0;        // % capital risqué par trade
input double Inp_SL_ATR_Mult    = 1.5;        // Multiplicateur ATR → Stop Loss
input double Inp_TP_ATR_Mult    = 3.0;        // Multiplicateur ATR → Take Profit
input double Inp_MaxDD_Percent  = 10.0;       // Drawdown max avant pause (% balance initiale)
input int    Inp_MaxLoss_Streak = 4;          // Série de pertes max avant pause
input int    Inp_Pause_Bars     = 8;          // Bougie M15 de pause après DD ou streak

//=== GROUPE 6 — FILTRE HORAIRE & SPREAD ============================
input group            "=== Horaire & Spread ==="
input int    Inp_Session_Start  = 7;          // Heure début trading (UTC)
input int    Inp_Session_End    = 20;         // Heure fin trading (UTC)
input double Inp_MaxSpread_Base = 1.0;        // Spread max en heures liquides (pips)
input double Inp_MaxSpread_Off  = 2.5;        // Spread max en heures creuses (pips)
input bool   Inp_FilterNews     = true;       // Bloquer ±30 min autour d'annonces (heure ronde)

//=== GROUPE 7 — EXÉCUTION ==========================================
input group            "=== Exécution ==="
input int    Inp_Slippage       = 10;         // Slippage max (points)
input long   Inp_MagicNumber    = 20250307;   // Numéro magique
input string Inp_Comment        = "HMA_EA_v2";// Commentaire ordres

//===================================================================
//--- Variables globales
//===================================================================
CTrade   trade;
int      atrHandle_M15  = INVALID_HANDLE;
int      adxHandle_M15  = INVALID_HANDLE;
int      atrHandle_H1   = INVALID_HANDLE;   // ATR H1 pour contexte
datetime lastBarTime    = 0;
double   pipFactor      = 1.0;
int      minBarsM15     = 0;
int      symDigits      = 5;

// État money management
double   balanceInit    = 0.0;
int      lossStreak     = 0;
int      pauseBarsLeft  = 0;

// Dernière direction ouverte (anti-stop & reverse immédiat)
ENUM_POSITION_TYPE lastClosedType = (ENUM_POSITION_TYPE)-1;
int                barsSinceClose = 0;

//===================================================================
//| WMA                                                              |
//===================================================================
double WMA(const double &src[], int period, int startIdx)
{
   if(period <= 0 || startIdx < 0) return 0.0;
   double weightSum = 0.0, sum = 0.0;
   for(int i = 0; i < period; i++)
   {
      int idx = startIdx + i;
      if(idx >= ArraySize(src)) return 0.0;
      double w = (double)(period - i);
      sum       += src[idx] * w;
      weightSum += w;
   }
   return (weightSum == 0.0) ? 0.0 : sum / weightSum;
}

//===================================================================
//| HMA                                                              |
//===================================================================
double HMA(const double &price[], int period, int shift)
{
   int sqrtP = (int)MathMax(2.0, MathSqrt((double)period));
   int halfP = (int)MathMax(1, period / 2);
   if(shift + period + sqrtP >= ArraySize(price)) return 0.0;

   double raw[];
   ArrayResize(raw, sqrtP);
   for(int k = 0; k < sqrtP; k++)
   {
      int off = shift + k;
      if(off + period >= ArraySize(price)) return 0.0;
      raw[k] = 2.0 * WMA(price, halfP, off) - WMA(price, period, off);
   }
   return WMA(raw, sqrtP, 0);
}

//===================================================================
//| HMA Slope — pente normalisée (positif = hausse)                  |
//===================================================================
double HMASlope(const double &price[], int period, int shift)
{
   double h1 = HMA(price, period, shift);
   double h2 = HMA(price, period, shift + 1);
   if(h1 == 0.0 || h2 == 0.0) return 0.0;
   return h1 - h2;
}

//===================================================================
//| Filtre horaire — vrai si on est dans la session et hors news     |
//===================================================================
bool IsSessionAllowed()
{
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int hour = dt.hour;

   // Session trading
   if(hour < Inp_Session_Start || hour >= Inp_Session_End) return false;

   // Filtre news simplifié : bloquer xx:45 – xx:15 (autour de l'heure ronde)
   if(Inp_FilterNews)
   {
      int min = dt.min;
      if(min >= 45 || min < 15) return false;
   }
   return true;
}

//===================================================================
//| Calcul du spread max adaptatif                                   |
//===================================================================
double MaxSpreadAllowed()
{
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int hour = dt.hour;
   // Heures liquides : 7-12h et 13-17h UTC (chevauchement Londres/NY)
   bool liquid = (hour >= 7 && hour < 12) || (hour >= 13 && hour < 17);
   return liquid ? Inp_MaxSpread_Base : Inp_MaxSpread_Off;
}

//===================================================================
//| OnInit                                                           |
//===================================================================
int OnInit()
{
   symDigits  = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   pipFactor  = (symDigits == 5 || symDigits == 3) ? 10.0 : 1.0;
   minBarsM15 = Inp_HMA_Trend + (int)MathSqrt((double)Inp_HMA_Trend) + Inp_Confirm_Bars + 10;

   // Handles indicateurs
   atrHandle_M15 = iATR(_Symbol, PERIOD_M15, Inp_ATR_Period);
   adxHandle_M15 = iADX(_Symbol, PERIOD_M15, Inp_ADX_Period);
   atrHandle_H1  = iATR(_Symbol, PERIOD_H1,  Inp_ATR_Period);

   if(atrHandle_M15 == INVALID_HANDLE || adxHandle_M15 == INVALID_HANDLE || atrHandle_H1 == INVALID_HANDLE)
   {
      Print("Erreur création handles indicateurs : ", GetLastError());
      return INIT_FAILED;
   }

   // CTrade
   trade.SetExpertMagicNumber(Inp_MagicNumber);
   trade.SetDeviationInPoints(Inp_Slippage);
   trade.SetTypeFilling(ORDER_FILLING_RETURN); // Plus compatible brokers réels que FOK

   balanceInit = AccountInfoDouble(ACCOUNT_BALANCE);

   Print("HMA_EA v2 initialisé | Symbol: ", _Symbol,
         " | Digits: ", symDigits,
         " | PipFactor: ", pipFactor,
         " | MinBars: ", minBarsM15,
         " | Balance init: ", DoubleToString(balanceInit, 2));
   return INIT_SUCCEEDED;
}

//===================================================================
//| OnDeinit                                                         |
//===================================================================
void OnDeinit(const int reason)
{
   if(atrHandle_M15 != INVALID_HANDLE) IndicatorRelease(atrHandle_M15);
   if(adxHandle_M15 != INVALID_HANDLE) IndicatorRelease(adxHandle_M15);
   if(atrHandle_H1  != INVALID_HANDLE) IndicatorRelease(atrHandle_H1);
   Print("HMA_EA v2 déinitialisé. Raison : ", reason);
}

//===================================================================
//| OnTick                                                           |
//===================================================================
void OnTick()
{
   //--- Nouvelle bougie M15 uniquement
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M15, SERIES_LASTBAR_DATE);
   if(curBar == lastBarTime) return;
   lastBarTime = curBar;

   //--- Compteur pause
   if(pauseBarsLeft > 0) { pauseBarsLeft--; return; }
   if(barsSinceClose > 0) barsSinceClose--;

   //--- Barres suffisantes
   if(Bars(_Symbol, PERIOD_M15) < minBarsM15 + Inp_ATR_MA_Period + 10) return;

   //--- Filtre session horaire
   if(!IsSessionAllowed()) return;

   //--- Vérification drawdown global
   double balanceCur = AccountInfoDouble(ACCOUNT_BALANCE);
   if(balanceInit > 0 && (balanceInit - balanceCur) / balanceInit * 100.0 >= Inp_MaxDD_Percent)
   {
      Print("Drawdown maximal atteint (", Inp_MaxDD_Percent, "%) — trading suspendu.");
      return;
   }

   //--- Vérification streak de pertes
   if(lossStreak >= Inp_MaxLoss_Streak)
   {
      Print("Série de ", lossStreak, " pertes consécutives — pause ", Inp_Pause_Bars, " bougies.");
      pauseBarsLeft = Inp_Pause_Bars;
      lossStreak    = 0;
      return;
   }

   // ---- CHARGEMENT DES DONNÉES ----

   //--- Prix M15
   int barsLoad = minBarsM15 + 10;
   double closeM15[];
   ArraySetAsSeries(closeM15, true);
   if(CopyClose(_Symbol, PERIOD_M15, 0, barsLoad, closeM15) < barsLoad) return;

   //--- Prix H1 (filtre directionnel)
   double closeH1[];
   ArraySetAsSeries(closeH1, true);
   int h1Bars = Inp_HMA_H1 + (int)MathSqrt((double)Inp_HMA_H1) + 10;
   if(CopyClose(_Symbol, PERIOD_H1, 0, h1Bars, closeH1) < h1Bars) return;

   //--- ATR M15
   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(atrHandle_M15, 0, 0, Inp_ATR_MA_Period + 5, atrBuf) < Inp_ATR_MA_Period + 1) return;

   double atr0  = atrBuf[1]; // bougie fermée (index 1, 0 = bougie courante)
   double atrMA = 0.0;
   for(int i = 1; i <= Inp_ATR_MA_Period; i++) atrMA += atrBuf[i];
   atrMA /= (double)Inp_ATR_MA_Period;

   //--- Filtre volatilité ENCADRÉE (ni trop basse, ni chaotique)
   bool volOK = (atr0 > atrMA * Inp_ATR_Min_Mult) && (atr0 < atrMA * Inp_ATR_Max_Mult);
   if(!volOK) return;

   //--- ADX (filtre régime de marché)
   double adxBuf[];
   ArraySetAsSeries(adxBuf, true);
   if(CopyBuffer(adxHandle_M15, 0, 0, 3, adxBuf) < 2) return;
   double adx0 = adxBuf[1]; // bougie fermée
   if(adx0 < Inp_ADX_Min) return; // marché en range → on ne trade pas

   //--- Spread adaptatif
   MqlTick lastTick;
   if(!SymbolInfoTick(_Symbol, lastTick)) return;
   double spreadPips = (lastTick.ask - lastTick.bid) / (_Point * pipFactor);
   if(spreadPips > MaxSpreadAllowed()) return;

   // ---- SIGNAUX ----

   //--- HMA M15 — confirmation sur Inp_Confirm_Bars bougies consécutives
   //    On vérifie que Fast > Slow sur les N dernières bougies (croisement consolidé)
   double hmaFast1 = HMA(closeM15, Inp_HMA_Fast, 1);
   double hmaFast2 = HMA(closeM15, Inp_HMA_Fast, 2);
   double hmaSlow1 = HMA(closeM15, Inp_HMA_Slow, 1);
   double hmaSlow2 = HMA(closeM15, Inp_HMA_Slow, 2);
   double hmaTrend1= HMA(closeM15, Inp_HMA_Trend,1);

   if(hmaFast1 == 0.0 || hmaSlow1 == 0.0 || hmaTrend1 == 0.0) return;

   // Pente HMA Trend (filtre régime alternatif)
   double trendSlope = HMASlope(closeM15, Inp_HMA_Trend, 1);

   // Croisement sur bougie fermée (n-2 → n-1) — anti-repainting
   bool crossLong  = (hmaFast2 <= hmaSlow2) && (hmaFast1 > hmaSlow1);
   bool crossShort = (hmaFast2 >= hmaSlow2) && (hmaFast1 < hmaSlow1);

   // Confirmation N bougies consécutives Fast > Slow (ou < Slow)
   bool confirmLong  = crossLong;
   bool confirmShort = crossShort;
   if(Inp_Confirm_Bars > 1)
   {
      for(int b = 1; b <= Inp_Confirm_Bars && (confirmLong || confirmShort); b++)
      {
         double fB = HMA(closeM15, Inp_HMA_Fast, b);
         double sB = HMA(closeM15, Inp_HMA_Slow, b);
         if(fB == 0.0 || sB == 0.0) { confirmLong = false; confirmShort = false; break; }
         if(confirmLong  && fB <= sB) confirmLong  = false;
         if(confirmShort && fB >= sB) confirmShort = false;
      }
   }

   // Filtre tendance M15 : HMA Trend + pente
   bool trendBullM15 = (closeM15[1] > hmaTrend1) && (trendSlope > 0);
   bool trendBearM15 = (closeM15[1] < hmaTrend1) && (trendSlope < 0);

   //--- Filtre directionnel H1 — HMA H1 et sa pente
   double hmaH1_1  = HMA(closeH1, Inp_HMA_H1, 1);
   double slopeH1  = HMASlope(closeH1, Inp_HMA_H1, 1);
   bool   bullH1   = (closeH1[1] > hmaH1_1) && (slopeH1 > 0);
   bool   bearH1   = (closeH1[1] < hmaH1_1) && (slopeH1 < 0);

   bool signalLong  = confirmLong  && trendBullM15 && bullH1;
   bool signalShort = confirmShort && trendBearM15 && bearH1;

   if(!signalLong && !signalShort) return;

   // ---- ANTI-OVERTRADING : délai après fermeture de position inverse ----
   if(barsSinceClose < Inp_Confirm_Bars) return;

   // ---- CALCUL DU LOT (risk réel fiabilisé) ----
   double balance   = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmt   = balance * Inp_RiskPercent / 100.0;
   double slDist    = atr0 * Inp_SL_ATR_Mult;
   double tpDist    = atr0 * Inp_TP_ATR_Mult;

   // Valeur pip réelle : on utilise SYMBOL_TRADE_TICK_VALUE et SYMBOL_TRADE_TICK_SIZE
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0.0 || tickValue <= 0.0) { Print("Tick size/value invalide"); return; }

   // SL en ticks → valeur monétaire par lot
   double slTicks   = slDist / tickSize;
   double riskPerLot= slTicks * tickValue;
   if(riskPerLot <= 0.0) { Print("riskPerLot invalide"); return; }

   double lotRaw  = riskAmt / riskPerLot;
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lotMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot     = MathFloor(lotRaw / lotStep) * lotStep;
   lot = MathMax(lotMin, MathMin(lotMax, lot));
   if(lot < lotMin) { Print("Lot < minimum (", lotMin, ") — trade ignoré."); return; }

   // Vérification stops level
   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDist < minDist || tpDist < minDist)
   { Print("SL/TP sous stops level — trade ignoré."); return; }

   // ---- STOP & REVERSE avec délai ----
   // On ferme la position inverse PUIS on attend Inp_Confirm_Bars avant d'entrer
   ENUM_POSITION_TYPE oppType = signalLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   bool hadOpposite = HasPosition(oppType);
   if(hadOpposite)
   {
      CloseOppositePositions(oppType);
      lastClosedType = oppType;
      barsSinceClose = Inp_Confirm_Bars; // déclenche le délai
      return; // on n'entre pas cette bougie — on attend la confirmation
   }

   // Pas de position dans le même sens déjà ouverte
   ENUM_POSITION_TYPE ownType = signalLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(HasPosition(ownType)) return;

   // ---- EXÉCUTION ----
   double ask = lastTick.ask;
   double bid = lastTick.bid;
   bool   res = false;

   if(signalLong)
   {
      double sl = NormalizeDouble(ask - slDist, symDigits);
      double tp = NormalizeDouble(ask + tpDist, symDigits);
      res = trade.Buy(lot, _Symbol, ask, sl, tp, Inp_Comment);
   }
   else
   {
      double sl = NormalizeDouble(bid + slDist, symDigits);
      double tp = NormalizeDouble(bid - tpDist, symDigits);
      res = trade.Sell(lot, _Symbol, bid, sl, tp, Inp_Comment);
   }

   if(!res)
      Print("Erreur ordre [", GetLastError(), "] : ", trade.ResultRetcodeDescription());
   else
      Print("TRADE ",  signalLong ? "BUY" : "SELL",
            " | Lot: ", DoubleToString(lot, 2),
            " | SL: ",  DoubleToString(slDist / _Point, 0), " pts",
            " | TP: ",  DoubleToString(tpDist / _Point, 0), " pts",
            " | ADX: ", DoubleToString(adx0, 1),
            " | ATR0/MA: ", DoubleToString(atr0 / atrMA, 2));
}

//===================================================================
//| OnTradeTransaction — suivi des fermetures pour streak            |
//===================================================================
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest     &request,
                        const MqlTradeResult      &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(trans.deal_type != DEAL_TYPE_BUY && trans.deal_type != DEAL_TYPE_SELL) return;

   ulong dealTicket = trans.deal;
   if(!HistoryDealSelect(dealTicket)) return;
   if(HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != Inp_MagicNumber) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealTicket, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   double profit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
   if(profit < 0.0)
      lossStreak++;
   else
      lossStreak = 0;
}

//===================================================================
//| Fermeture positions par type                                     |
//===================================================================
void CloseOppositePositions(ENUM_POSITION_TYPE typeToClose)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL)  != _Symbol)         continue;
      if(PositionGetInteger(POSITION_MAGIC)  != Inp_MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE)   != typeToClose) continue;
      if(!trade.PositionClose(ticket))
         Print("Erreur fermeture [", ticket, "] : ", trade.ResultRetcodeDescription());
   }
}

//===================================================================
//| Vérification existence d'une position                           |
//===================================================================
bool HasPosition(ENUM_POSITION_TYPE posType)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL)  != _Symbol)         continue;
      if(PositionGetInteger(POSITION_MAGIC)  != Inp_MagicNumber) continue;
      if((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE)   == posType) return true;
   }
   return false;
}
//+------------------------------------------------------------------+
