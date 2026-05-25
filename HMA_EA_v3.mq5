//+------------------------------------------------------------------+
//|                                                    HMA_EA_v3.mq5 |
//|           Hull Moving Average Cross Strategy — v3.0              |
//|  Analyse structurelle | Régime adaptatif | Risk dynamique        |
//|  Trailing stop ATR | Sorties partielles | Filtre sur-filtrage    |
//+------------------------------------------------------------------+
#property copyright   "HMA_EA v3"
#property version     "3.00"
#property strict

#include <Trade\Trade.mqh>

//=== GROUPE 1 — HMA ================================================
input group            "=== HMA ==="
input int    Inp_HMA_Fast        = 9;      // HMA rapide M15
input int    Inp_HMA_Slow        = 21;     // HMA lente M15
input int    Inp_HMA_Trend       = 55;     // HMA tendance M15
input int    Inp_HMA_H1          = 21;     // HMA filtre directionnel H1

//=== GROUPE 2 — STRUCTURE DE MARCHÉ ================================
input group            "=== Structure de Marché ==="
input int    Inp_Struct_Lookback = 40;     // Bougies pour détecter swing high/low
input int    Inp_Struct_Pivot    = 5;      // Bougies de chaque côté pour valider un pivot
input double Inp_Struct_Buffer   = 0.5;    // Distance min swing (× ATR) pour zone valide
input bool   Inp_UseStructFilter = true;   // Activer filtre zones S/R

//=== GROUPE 3 — ATR & VOLATILITÉ ===================================
input group            "=== ATR & Volatilité ==="
input int    Inp_ATR_Period      = 14;     // Période ATR
input int    Inp_ATR_MA_Period   = 20;     // Période MA ATR
input double Inp_ATR_Min_Mult    = 0.8;    // ATR0 > ATR_MA × mult_min
input double Inp_ATR_Max_Mult    = 2.5;    // ATR0 < ATR_MA × mult_max (stress)

//=== GROUPE 4 — RÉGIME DE MARCHÉ ===================================
input group            "=== Régime de Marché ==="
input int    Inp_ADX_Period      = 14;     // Période ADX
input double Inp_ADX_Trend       = 25.0;   // ADX > seuil → tendance confirmée
input double Inp_ADX_Range       = 18.0;   // ADX < seuil → range → pause EA
input int    Inp_Chop_Period     = 14;     // Bougies pour calcul Choppiness Index
input double Inp_Chop_Max        = 61.8;   // Choppiness < seuil (marché pas en range)

//=== GROUPE 5 — CONFIRMATION SIGNAL ================================
input group            "=== Confirmation ==="
input int    Inp_Confirm_Bars    = 2;      // Bougies consécutives confirmant croisement
input bool   Inp_RequireRetest   = false;  // Attendre un retest HMA Slow après croisement

//=== GROUPE 6 — MONEY MANAGEMENT & RISK DYNAMIQUE =================
input group            "=== Money Management ==="
input double Inp_RiskBase        = 1.0;    // Risque de base (%)
input double Inp_RiskMax         = 1.5;    // Risque max (%) — setup de haute qualité
input double Inp_RiskMin         = 0.5;    // Risque min (%) — setup de faible qualité
input double Inp_SL_ATR_Mult     = 1.5;    // Multiplicateur ATR → Stop Loss
input double Inp_TP1_ATR_Mult    = 2.0;    // Multiplicateur ATR → TP partiel (50% du lot)
input double Inp_TP2_ATR_Mult    = 3.5;    // Multiplicateur ATR → TP final
input bool   Inp_UseTrailing     = true;   // Activer trailing stop adaptatif
input double Inp_Trail_ATR_Mult  = 1.0;    // Trailing stop = ATR × mult
input double Inp_MaxDD_Percent   = 10.0;   // Drawdown max (% balance initiale)
input int    Inp_MaxLoss_Streak  = 4;      // Série de pertes max avant pause
input int    Inp_Pause_Bars      = 8;      // Bougies M15 de pause

//=== GROUPE 7 — FILTRE HORAIRE & SPREAD ============================
input group            "=== Horaire & Spread ==="
input int    Inp_Session_Start   = 7;      // Début session (UTC)
input int    Inp_Session_End     = 20;     // Fin session (UTC)
input double Inp_MaxSpread_Liq   = 1.0;    // Spread max heures liquides (pips)
input double Inp_MaxSpread_Off   = 2.5;    // Spread max heures creuses (pips)
input bool   Inp_FilterNews      = true;   // Bloquer ±20 min autour heure ronde

//=== GROUPE 8 — EXÉCUTION ==========================================
input group            "=== Exécution ==="
input int    Inp_Slippage        = 10;
input long   Inp_MagicNumber     = 20250307;
input string Inp_Comment         = "HMA_EA_v3";

//===================================================================
//--- Globals
//===================================================================
CTrade   trade;
int      g_atrM15    = INVALID_HANDLE;
int      g_adxM15    = INVALID_HANDLE;
int      g_atrH1     = INVALID_HANDLE;
datetime g_lastBar   = 0;
double   g_pipFactor = 1.0;
int      g_symDigits = 5;
int      g_minBars   = 0;

// Money management state
double   g_balanceInit   = 0.0;
int      g_lossStreak    = 0;
int      g_pauseLeft     = 0;
int      g_barsSinceClose= 0;

// Trailing stop state (ticket → SL actuel)
ulong    g_trailTicket   = 0;
double   g_trailSL       = 0.0;

//===================================================================
//| WMA
//===================================================================
double WMA(const double &src[], int period, int startIdx)
{
   if(period <= 0 || startIdx < 0) return 0.0;
   double ws = 0.0, s = 0.0;
   for(int i = 0; i < period; i++)
   {
      int idx = startIdx + i;
      if(idx >= ArraySize(src)) return 0.0;
      double w = (double)(period - i);
      s  += src[idx] * w;
      ws += w;
   }
   return (ws == 0.0) ? 0.0 : s / ws;
}

//===================================================================
//| HMA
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

double HMASlope(const double &price[], int period, int shift)
{
   double h1 = HMA(price, period, shift);
   double h2 = HMA(price, period, shift + 1);
   return (h1 == 0.0 || h2 == 0.0) ? 0.0 : h1 - h2;
}

//===================================================================
//| Choppiness Index — mesure si le marché est en range ou tendance  |
//| CI proche de 100 = range pur / CI proche de 38.2 = forte tendance|
//===================================================================
double ChoppinessIndex(const double &high[], const double &low[],
                       const double &close[], int period, int shift)
{
   if(shift + period >= ArraySize(high)) return 100.0;

   // ATR sommé sur [period] bougies
   double atrSum  = 0.0;
   double highMax = high[shift];
   double lowMin  = low[shift];

   for(int i = 0; i < period; i++)
   {
      int idx = shift + i;
      if(idx >= ArraySize(high)) return 100.0;
      double prevClose = (idx + 1 < ArraySize(close)) ? close[idx + 1] : close[idx];
      double tr = MathMax(high[idx] - low[idx],
                  MathMax(MathAbs(high[idx] - prevClose),
                          MathAbs(low[idx]  - prevClose)));
      atrSum += tr;
      if(high[idx] > highMax) highMax = high[idx];
      if(low[idx]  < lowMin)  lowMin  = low[idx];
   }

   double range = highMax - lowMin;
   if(range <= 0.0 || atrSum <= 0.0) return 100.0;

   double ci = 100.0 * MathLog10(atrSum / range) / MathLog10((double)period);
   return ci;
}

//===================================================================
//| Détection Swing High/Low — analyse structurelle                  |
//| Renvoie le dernier swing high/low sur [lookback] bougies         |
//===================================================================
double LastSwingHigh(const double &high[], int lookback, int pivot, int shift)
{
   double sh = 0.0;
   for(int i = shift + pivot; i < shift + lookback - pivot; i++)
   {
      bool isHigh = true;
      for(int j = 1; j <= pivot; j++)
      {
         if(i - j < 0 || i + j >= ArraySize(high)) { isHigh = false; break; }
         if(high[i] <= high[i - j] || high[i] <= high[i + j]) { isHigh = false; break; }
      }
      if(isHigh && high[i] > sh)
         sh = high[i];
   }
   return sh;
}

double LastSwingLow(const double &low[], int lookback, int pivot, int shift)
{
   double sl = DBL_MAX;
   for(int i = shift + pivot; i < shift + lookback - pivot; i++)
   {
      bool isLow = true;
      for(int j = 1; j <= pivot; j++)
      {
         if(i - j < 0 || i + j >= ArraySize(low)) { isLow = false; break; }
         if(low[i] >= low[i - j] || low[i] >= low[i + j]) { isLow = false; break; }
      }
      if(isLow && low[i] < sl)
         sl = low[i];
   }
   return (sl == DBL_MAX) ? 0.0 : sl;
}

//===================================================================
//| Score de qualité du setup (0 à 3) → module risk dynamique       |
//| +1 ADX fort, +1 alignement H1 fort, +1 ATR dans zone optimale   |
//===================================================================
int SetupScore(double adx, double slopeH1, double atr0, double atrMA)
{
   int score = 0;
   if(adx > Inp_ADX_Trend + 5.0)                                    score++; // tendance forte
   if(MathAbs(slopeH1) > atrMA * 0.1)                               score++; // H1 momentum
   double ratio = atrMA > 0.0 ? atr0 / atrMA : 1.0;
   if(ratio >= 1.1 && ratio <= 1.8)                                  score++; // volatilité saine
   return score;
}

double RiskFromScore(int score)
{
   // score 0 → RiskMin, score 1 → RiskBase, score 2-3 → RiskMax
   if(score == 0) return Inp_RiskMin;
   if(score == 1) return Inp_RiskBase;
   return Inp_RiskMax;
}

//===================================================================
//| Filtre horaire & news
//===================================================================
bool IsSessionAllowed()
{
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   if(dt.hour < Inp_Session_Start || dt.hour >= Inp_Session_End) return false;
   if(Inp_FilterNews)
   {
      int m = dt.min;
      if(m >= 40 || m < 20) return false; // ±20 min autour heure ronde
   }
   return true;
}

double MaxSpreadAllowed()
{
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int h = dt.hour;
   bool liq = (h >= 7 && h < 12) || (h >= 13 && h < 17);
   return liq ? Inp_MaxSpread_Liq : Inp_MaxSpread_Off;
}

//===================================================================
//| Calcul de lot fiabilisé
//===================================================================
double CalcLot(double riskPct, double slDist)
{
   double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmt    = balance * riskPct / 100.0;
   double tickSize   = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0.0 || tickValue <= 0.0) return 0.0;
   double riskPerLot = (slDist / tickSize) * tickValue;
   if(riskPerLot <= 0.0) return 0.0;
   double lotStep    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lotMax     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot        = MathFloor((riskAmt / riskPerLot) / lotStep) * lotStep;
   return MathMax(lotMin, MathMin(lotMax, lot));
}

//===================================================================
//| OnInit
//===================================================================
int OnInit()
{
   g_symDigits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   g_pipFactor = (g_symDigits == 5 || g_symDigits == 3) ? 10.0 : 1.0;
   g_minBars   = Inp_HMA_Trend + (int)MathSqrt((double)Inp_HMA_Trend)
                 + Inp_Struct_Lookback + Inp_Confirm_Bars + 15;

   g_atrM15 = iATR(_Symbol, PERIOD_M15, Inp_ATR_Period);
   g_adxM15 = iADX(_Symbol, PERIOD_M15, Inp_ADX_Period);
   g_atrH1  = iATR(_Symbol, PERIOD_H1,  Inp_ATR_Period);

   if(g_atrM15 == INVALID_HANDLE || g_adxM15 == INVALID_HANDLE || g_atrH1 == INVALID_HANDLE)
   { Print("Erreur handles : ", GetLastError()); return INIT_FAILED; }

   trade.SetExpertMagicNumber(Inp_MagicNumber);
   trade.SetDeviationInPoints(Inp_Slippage);
   trade.SetTypeFilling(ORDER_FILLING_RETURN);

   g_balanceInit = AccountInfoDouble(ACCOUNT_BALANCE);

   Print("HMA_EA v3 | ", _Symbol, " | Digits:", g_symDigits,
         " | MinBars:", g_minBars, " | BalanceInit:", DoubleToString(g_balanceInit, 2));
   return INIT_SUCCEEDED;
}

//===================================================================
//| OnDeinit
//===================================================================
void OnDeinit(const int reason)
{
   if(g_atrM15 != INVALID_HANDLE) IndicatorRelease(g_atrM15);
   if(g_adxM15 != INVALID_HANDLE) IndicatorRelease(g_adxM15);
   if(g_atrH1  != INVALID_HANDLE) IndicatorRelease(g_atrH1);
   Print("HMA_EA v3 déinitialisé. Raison:", reason);
}

//===================================================================
//| OnTick — logique principale
//===================================================================
void OnTick()
{
   //--- Trailing stop (exécuté à chaque tick, pas seulement à la bougie)
   if(Inp_UseTrailing && g_trailTicket != 0)
      ManageTrailingStop();

   //--- Nouvelle bougie M15 uniquement pour la logique d'entrée
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M15, SERIES_LASTBAR_DATE);
   if(curBar == g_lastBar) return;
   g_lastBar = curBar;

   if(g_pauseLeft > 0)     { g_pauseLeft--;      return; }
   if(g_barsSinceClose > 0)  g_barsSinceClose--;

   if(Bars(_Symbol, PERIOD_M15) < g_minBars + Inp_ATR_MA_Period + 10) return;

   //--- Filtre session
   if(!IsSessionAllowed()) return;

   //--- Drawdown global
   double balCur = AccountInfoDouble(ACCOUNT_BALANCE);
   if(g_balanceInit > 0.0 &&
      (g_balanceInit - balCur) / g_balanceInit * 100.0 >= Inp_MaxDD_Percent)
   { Print("DD max atteint — trading suspendu."); return; }

   //--- Streak de pertes
   if(g_lossStreak >= Inp_MaxLoss_Streak)
   {
      Print("Streak ", g_lossStreak, " — pause ", Inp_Pause_Bars, " bougies.");
      g_pauseLeft   = Inp_Pause_Bars;
      g_lossStreak  = 0;
      return;
   }

   // ----------------------------------------------------------------
   // CHARGEMENT DES DONNÉES
   // ----------------------------------------------------------------
   int barsLoad = g_minBars + Inp_ATR_MA_Period + 10;

   double closeM15[], highM15[], lowM15[];
   ArraySetAsSeries(closeM15, true);
   ArraySetAsSeries(highM15,  true);
   ArraySetAsSeries(lowM15,   true);
   if(CopyClose(_Symbol, PERIOD_M15, 0, barsLoad, closeM15) < barsLoad) return;
   if(CopyHigh (_Symbol, PERIOD_M15, 0, barsLoad, highM15)  < barsLoad) return;
   if(CopyLow  (_Symbol, PERIOD_M15, 0, barsLoad, lowM15)   < barsLoad) return;

   double closeH1[];
   ArraySetAsSeries(closeH1, true);
   int h1Bars = Inp_HMA_H1 + (int)MathSqrt((double)Inp_HMA_H1) + 10;
   if(CopyClose(_Symbol, PERIOD_H1, 0, h1Bars, closeH1) < h1Bars) return;

   // ATR M15
   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(g_atrM15, 0, 0, Inp_ATR_MA_Period + 5, atrBuf) < Inp_ATR_MA_Period + 1) return;
   double atr0 = atrBuf[1];
   double atrMA = 0.0;
   for(int i = 1; i <= Inp_ATR_MA_Period; i++) atrMA += atrBuf[i];
   atrMA /= (double)Inp_ATR_MA_Period;

   // ADX M15
   double adxBuf[];
   ArraySetAsSeries(adxBuf, true);
   if(CopyBuffer(g_adxM15, 0, 0, 3, adxBuf) < 2) return;
   double adx0 = adxBuf[1];

   // ----------------------------------------------------------------
   // FILTRE RÉGIME ADAPTATIF
   // Deux méthodes combinées : ADX + Choppiness Index
   // ----------------------------------------------------------------
   bool isTrend = (adx0 >= Inp_ADX_Range);  // souple : on ne coupe pas trop de trades
   if(!isTrend) return;

   double ci = ChoppinessIndex(highM15, lowM15, closeM15, Inp_Chop_Period, 1);
   if(ci > Inp_Chop_Max) return; // marché trop chaotique / range

   // ----------------------------------------------------------------
   // FILTRE VOLATILITÉ ENCADRÉE
   // ----------------------------------------------------------------
   double volRatio = (atrMA > 0.0) ? atr0 / atrMA : 1.0;
   if(volRatio < Inp_ATR_Min_Mult || volRatio > Inp_ATR_Max_Mult) return;

   // ----------------------------------------------------------------
   // FILTRE SPREAD
   // ----------------------------------------------------------------
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;
   double spreadPips = (tick.ask - tick.bid) / (_Point * g_pipFactor);
   if(spreadPips > MaxSpreadAllowed()) return;

   // ----------------------------------------------------------------
   // SIGNAUX HMA
   // ----------------------------------------------------------------
   double hmaF1  = HMA(closeM15, Inp_HMA_Fast,  1);
   double hmaF2  = HMA(closeM15, Inp_HMA_Fast,  2);
   double hmaS1  = HMA(closeM15, Inp_HMA_Slow,  1);
   double hmaS2  = HMA(closeM15, Inp_HMA_Slow,  2);
   double hmaT1  = HMA(closeM15, Inp_HMA_Trend, 1);
   double slopeT = HMASlope(closeM15, Inp_HMA_Trend, 1);

   if(hmaF1 == 0.0 || hmaS1 == 0.0 || hmaT1 == 0.0) return;

   bool crossLong  = (hmaF2 <= hmaS2) && (hmaF1 > hmaS1);
   bool crossShort = (hmaF2 >= hmaS2) && (hmaF1 < hmaS1);

   // Confirmation N bougies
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

   // Retest optionnel : le prix doit avoir retouché la HMA Slow après le croisement
   if(Inp_RequireRetest && confirmLong)
   {
      bool retested = false;
      for(int b = 1; b <= Inp_Confirm_Bars + 3; b++)
      {
         if(lowM15[b] <= hmaS1 + atr0 * 0.3) { retested = true; break; }
      }
      if(!retested) confirmLong = false;
   }
   if(Inp_RequireRetest && confirmShort)
   {
      bool retested = false;
      for(int b = 1; b <= Inp_Confirm_Bars + 3; b++)
      {
         if(highM15[b] >= hmaS1 - atr0 * 0.3) { retested = true; break; }
      }
      if(!retested) confirmShort = false;
   }

   // Filtre tendance M15
   bool bullM15 = (closeM15[1] > hmaT1) && (slopeT > 0.0);
   bool bearM15 = (closeM15[1] < hmaT1) && (slopeT < 0.0);

   // Filtre directionnel H1
   double hmaH1   = HMA(closeH1, Inp_HMA_H1, 1);
   double slopeH1 = HMASlope(closeH1, Inp_HMA_H1, 1);
   bool   bullH1  = (closeH1[1] > hmaH1) && (slopeH1 > 0.0);
   bool   bearH1  = (closeH1[1] < hmaH1) && (slopeH1 < 0.0);

   bool sigLong  = confirmLong  && bullM15 && bullH1;
   bool sigShort = confirmShort && bearM15 && bearH1;
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // ANALYSE STRUCTURELLE — filtre zones S/R
   // Entrée LONG invalide si prix trop près d'un swing high récent
   // Entrée SHORT invalide si prix trop près d'un swing low récent
   // ----------------------------------------------------------------
   if(Inp_UseStructFilter)
   {
      double swHigh = LastSwingHigh(highM15, Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double swLow  = LastSwingLow (lowM15,  Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double buffer = atr0 * Inp_Struct_Buffer;

      if(sigLong  && swHigh > 0.0 && (swHigh - tick.ask) < buffer)
      {
         // Prix à moins d'un buffer d'une résistance — signal annulé
         // Print("LONG annulé : prix proche résistance swing high ", DoubleToString(swHigh, g_symDigits));
         sigLong = false;
      }
      if(sigShort && swLow  > 0.0 && (tick.bid - swLow)  < buffer)
      {
         // Prix à moins d'un buffer d'un support — signal annulé
         // Print("SHORT annulé : prix proche support swing low ", DoubleToString(swLow, g_symDigits));
         sigShort = false;
      }
   }
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // ANTI-OVERTRADING
   // ----------------------------------------------------------------
   if(g_barsSinceClose < Inp_Confirm_Bars) return;

   // ----------------------------------------------------------------
   // STOP & REVERSE avec délai
   // ----------------------------------------------------------------
   ENUM_POSITION_TYPE oppType = sigLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   if(HasPosition(oppType))
   {
      ClosePositions(oppType);
      g_barsSinceClose = Inp_Confirm_Bars;
      g_trailTicket    = 0;
      return;
   }
   ENUM_POSITION_TYPE ownType = sigLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(HasPosition(ownType)) return;

   // ----------------------------------------------------------------
   // SCORE DE QUALITÉ & RISK DYNAMIQUE
   // ----------------------------------------------------------------
   int    score    = SetupScore(adx0, slopeH1, atr0, atrMA);
   double riskPct  = RiskFromScore(score);
   double slDist   = atr0 * Inp_SL_ATR_Mult;
   double tp1Dist  = atr0 * Inp_TP1_ATR_Mult;
   double tp2Dist  = atr0 * Inp_TP2_ATR_Mult;

   double minDist  = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDist < minDist || tp2Dist < minDist)
   { Print("SL/TP sous stops level — trade ignoré."); return; }

   // Lot total → divisé en 2 moitiés (TP1 = 50%, TP2 = 50%)
   double lotFull  = CalcLot(riskPct, slDist);
   double lotStep  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   // TP1 = moitié, TP2 = moitié (arrondi au step, minimum lotMin chacun)
   double lotHalf  = MathFloor((lotFull / 2.0) / lotStep) * lotStep;
   if(lotHalf < lotMin) lotHalf = lotMin;
   if(lotFull < lotMin) { Print("Lot total < minimum — trade ignoré."); return; }

   // ----------------------------------------------------------------
   // EXÉCUTION — 2 ordres (TP1 partiel + TP2 final)
   // ----------------------------------------------------------------
   double ask = tick.ask, bid = tick.bid;
   bool   res1 = false, res2 = false;

   if(sigLong)
   {
      double sl  = NormalizeDouble(ask - slDist,  g_symDigits);
      double tp1 = NormalizeDouble(ask + tp1Dist, g_symDigits);
      double tp2 = NormalizeDouble(ask + tp2Dist, g_symDigits);
      res1 = trade.Buy(lotHalf, _Symbol, ask, sl, tp1, Inp_Comment + "_TP1");
      if(res1)
      {
         res2 = trade.Buy(lotHalf, _Symbol, ask, sl, tp2, Inp_Comment + "_TP2");
         // Enregistrer le ticket TP2 pour le trailing (le dernier ordre ouvert)
         if(res2) g_trailTicket = trade.ResultOrder();
      }
   }
   else
   {
      double sl  = NormalizeDouble(bid + slDist,  g_symDigits);
      double tp1 = NormalizeDouble(bid - tp1Dist, g_symDigits);
      double tp2 = NormalizeDouble(bid - tp2Dist, g_symDigits);
      res1 = trade.Sell(lotHalf, _Symbol, bid, sl, tp1, Inp_Comment + "_TP1");
      if(res1)
      {
         res2 = trade.Sell(lotHalf, _Symbol, bid, sl, tp2, Inp_Comment + "_TP2");
         if(res2) g_trailTicket = trade.ResultOrder();
      }
   }

   if(!res1)
      Print("Erreur ordre TP1 [", GetLastError(), "] : ", trade.ResultRetcodeDescription());
   else
      Print("TRADE ", sigLong ? "BUY" : "SELL",
            " | Score:", score, " | Risk:", DoubleToString(riskPct, 1), "%",
            " | Lot:", DoubleToString(lotHalf * 2.0, 2),
            " | SL:", DoubleToString(slDist  / _Point, 0), "pts",
            " | TP1:", DoubleToString(tp1Dist / _Point, 0), "pts",
            " | TP2:", DoubleToString(tp2Dist / _Point, 0), "pts",
            " | ADX:", DoubleToString(adx0, 1),
            " | CI:", DoubleToString(ci, 1),
            " | Vol:", DoubleToString(volRatio, 2));
}

//===================================================================
//| Trailing Stop Adaptatif — exécuté à chaque tick sur TP2 order   |
//===================================================================
void ManageTrailingStop()
{
   if(!PositionSelectByTicket(g_trailTicket)) { g_trailTicket = 0; return; }
   if(PositionGetString(POSITION_SYMBOL)  != _Symbol)         return;
   if(PositionGetInteger(POSITION_MAGIC)  != Inp_MagicNumber) return;

   // ATR courant pour le trailing
   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(g_atrM15, 0, 0, 3, atrBuf) < 2) return;
   double atrCur  = atrBuf[1];
   double trailDist = atrCur * Inp_Trail_ATR_Mult;

   ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double curSL  = PositionGetDouble(POSITION_SL);
   double curTP  = PositionGetDouble(POSITION_TP);
   double newSL  = 0.0;

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;

   if(posType == POSITION_TYPE_BUY)
   {
      newSL = NormalizeDouble(tick.bid - trailDist, g_symDigits);
      if(newSL > curSL + _Point) // ne recule jamais
         trade.PositionModify(g_trailTicket, newSL, curTP);
   }
   else
   {
      newSL = NormalizeDouble(tick.ask + trailDist, g_symDigits);
      if(newSL < curSL - _Point || curSL == 0.0)
         trade.PositionModify(g_trailTicket, newSL, curTP);
   }
}

//===================================================================
//| OnTradeTransaction — suivi streak + reset trailing ticket        |
//===================================================================
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest     &,
                        const MqlTradeResult      &)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(trans.deal_type != DEAL_TYPE_BUY && trans.deal_type != DEAL_TYPE_SELL) return;
   ulong dt = trans.deal;
   if(!HistoryDealSelect(dt)) return;
   if(HistoryDealGetInteger(dt, DEAL_MAGIC) != Inp_MagicNumber) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dt, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   double profit = HistoryDealGetDouble(dt, DEAL_PROFIT);
   if(profit < 0.0) g_lossStreak++;
   else             g_lossStreak = 0;

   // Si le ticket fermé est notre trailing ticket, on le reset
   ulong posTicket = HistoryDealGetInteger(dt, DEAL_POSITION_ID);
   if(posTicket == g_trailTicket) g_trailTicket = 0;
}

//===================================================================
//| ClosePositions
//===================================================================
void ClosePositions(ENUM_POSITION_TYPE typeToClose)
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
//| HasPosition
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
