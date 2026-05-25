//+------------------------------------------------------------------+
//|                                                    HMA_EA_v5.mq5 |
//|           Hull Moving Average Cross Strategy — v5.0              |
//|  ─────────────────────────────────────────────────────────────── |
//|  CORRECTIONS v5 vs v4 :                                          |
//|  [B1] barsSinceEntry incrémenté correctement (anti-overtrading   |
//|       était cassé — compteur ne montait jamais)                  |
//|  [B2] Filtre news corrigé : bloque H-1 fin + H début (pas H+58) |
//|  [B3] Cache HMA : slopes déduits des valeurs cachées (0 recalcul)|
//|  [B4] Sécurité lot : annulation si lotFull < 2×lotMin (pas forçage)|
//|  [B5] g_equityPeak retiré de OnTradeTransaction (doublon incohérent)|
//|  [B6] Filtres durs ADX/CI supprimés — score probabiliste décide  |
//|       seul via Inp_MinProb (fin du double comptage)              |
//|  [B7] Kelly glissant sur N derniers trades (winrate + payoff     |
//|       adaptatifs, plus de paramètres statiques figés)            |
//+------------------------------------------------------------------+
#property copyright   "HMA_EA v5"
#property version     "5.00"
#property strict

#include <Trade\Trade.mqh>

//=== GROUPE 1 — HMA ================================================
input group            "=== HMA ==="
input int    Inp_HMA_Fast        = 9;
input int    Inp_HMA_Slow        = 21;
input int    Inp_HMA_Trend       = 55;
input int    Inp_HMA_H1          = 21;
input double Inp_Slope_Min_Mult  = 0.08;   // Slope min HMA Fast (× ATR_MA)

//=== GROUPE 2 — STRUCTURE DE MARCHÉ ================================
input group            "=== Structure de Marché ==="
input int    Inp_Struct_Lookback = 40;
input int    Inp_Struct_Pivot    = 5;
input double Inp_Struct_Buffer   = 0.5;
input bool   Inp_UseStructFilter = true;

//=== GROUPE 3 — ATR & VOLATILITÉ ===================================
input group            "=== ATR & Volatilité ==="
input int    Inp_ATR_Period      = 14;
input int    Inp_ATR_MA_Period   = 20;
input double Inp_ATR_Min_Mult    = 0.8;
input double Inp_ATR_Max_Mult    = 2.5;

//=== GROUPE 4 — RÉGIME (paramètres pour score proba uniquement) ====
//   [B6] Plus de filtres durs ADX/CI — le score décide seul
input group            "=== Régime de Marché ==="
input int    Inp_ADX_Period      = 14;
input double Inp_ADX_Range       = 18.0;   // ADX plancher (score = 0 en dessous)
input int    Inp_Chop_Period     = 14;
input double Inp_Chop_Max        = 61.8;   // CI plafond (score = 0 au-dessus)

//=== GROUPE 5 — SCORE PROBABILISTE ================================
input group            "=== Score Probabiliste ==="
input double Inp_W_ADX           = 0.35;
input double Inp_W_H1            = 0.30;
input double Inp_W_VOL           = 0.20;
input double Inp_W_CHOP          = 0.15;
input double Inp_MinProb         = 0.45;   // Seuil min pour ouvrir un trade

//=== GROUPE 6 — KELLY ADAPTATIF & MONEY MANAGEMENT ================
input group            "=== Kelly Adaptatif ==="
input double Inp_Kelly_Fraction  = 0.25;   // Fraction Kelly (25% conservateur)
// [B7] Paramètres Kelly glissants — plus de valeurs statiques
input int    Inp_Kelly_Window    = 30;     // Nb de trades pour estimer winrate/payoff
input double Inp_Kelly_WR_Init   = 0.52;  // Winrate initial (avant Inp_Kelly_Window trades)
input double Inp_Kelly_PR_Init   = 1.80;  // Payoff initial (avant Inp_Kelly_Window trades)
input double Inp_RiskFloor       = 0.30;
input double Inp_RiskCeil        = 2.00;
// SL adaptatif
input double Inp_SL_Mult_Trend   = 1.2;   // ADX ≥ 35
input double Inp_SL_Mult_Base    = 1.5;   // ADX ∈ [25, 35[
input double Inp_SL_Mult_Weak    = 2.0;   // ADX ∈ [18, 25[
input double Inp_TP1_ATR_Mult    = 2.0;
input double Inp_TP2_ATR_Mult    = 3.5;
input bool   Inp_UseTrailing     = true;
input double Inp_Trail_ATR_Mult  = 1.0;

//=== GROUPE 7 — CIRCUIT-BREAKER ===================================
input group            "=== Circuit-Breaker ==="
input double Inp_MaxDD_Equity    = 8.0;
input double Inp_MaxDD_Balance   = 12.0;
input int    Inp_MaxLoss_Streak  = 4;
input int    Inp_Pause_Bars      = 8;
// [B1] Délai minimum entre trades (en bougies M15)
input int    Inp_MinBarsBetween  = 2;

//=== GROUPE 8 — FILTRE HORAIRE & SPREAD ============================
input group            "=== Horaire & Spread ==="
input int    Inp_Session_Start   = 7;
input int    Inp_Session_End     = 20;
input double Inp_MaxSpread_Liq   = 1.0;
input double Inp_MaxSpread_Off   = 2.5;
input bool   Inp_FilterNews      = true;
// [B2] Bloque N minutes AVANT chaque heure clé et N minutes APRÈS
input int    Inp_News_BlockMins  = 5;
input string Inp_NewsHours       = "8,13,14,15,19";

//=== GROUPE 9 — EXÉCUTION ==========================================
input group            "=== Exécution ==="
input int    Inp_Slippage        = 10;
input long   Inp_MagicNumber     = 20250307;
input string Inp_Comment         = "HMA_EA_v5";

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

// Circuit-breaker state
double   g_balanceInit  = 0.0;
double   g_equityPeak   = 0.0;
int      g_lossStreak   = 0;
int      g_pauseLeft    = 0;

// [B1] Compteur montant depuis la dernière ouverture de trade
int      g_barsSinceEntry = 999; // init élevé = pas de blocage au démarrage

// [B7] Kelly glissant — historique circulaire des N derniers trades
double   g_tradeProfit[];    // profit net de chaque trade clôturé
double   g_tradeSLDist[];    // distance SL au moment de l'entrée (pour payoff)
int      g_tradeHead    = 0; // index courant dans le buffer circulaire
int      g_tradeFilled  = 0; // nb de trades enregistrés (≤ Inp_Kelly_Window)

// [B3] Cache HMA — toutes les valeurs déduites, zéro recalcul
double   g_hmaF_cur   = 0.0, g_hmaF_prev  = 0.0;
double   g_hmaS_cur   = 0.0, g_hmaS_prev  = 0.0;
double   g_hmaT_cur   = 0.0, g_hmaT_prev  = 0.0;
double   g_hmaH1_cur  = 0.0, g_hmaH1_prev = 0.0;
// Slopes : différences directes, aucun appel HMA supplémentaire
double   g_slopeF     = 0.0; // g_hmaF_cur  - g_hmaF_prev
double   g_slopeT     = 0.0; // g_hmaT_cur  - g_hmaT_prev
double   g_slopeH1    = 0.0; // g_hmaH1_cur - g_hmaH1_prev

// News filter
int      g_newsHours[];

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

//===================================================================
//| [B3] Cache HMA — calcule shift=1 ET shift=2 pour chaque période
//|      Les slopes sont de simples différences : zéro appel HMA extra
//===================================================================
bool RefreshHMACache(const double &closeM15[], const double &closeH1[])
{
   // Fast (M15)
   g_hmaF_cur  = HMA(closeM15, Inp_HMA_Fast,  1);
   g_hmaF_prev = HMA(closeM15, Inp_HMA_Fast,  2);
   if(g_hmaF_cur == 0.0 || g_hmaF_prev == 0.0) return false;
   g_slopeF    = g_hmaF_cur - g_hmaF_prev;          // pas de HMASlope() appelé

   // Slow (M15)
   g_hmaS_cur  = HMA(closeM15, Inp_HMA_Slow,  1);
   g_hmaS_prev = HMA(closeM15, Inp_HMA_Slow,  2);
   if(g_hmaS_cur == 0.0 || g_hmaS_prev == 0.0) return false;

   // Trend (M15)
   g_hmaT_cur  = HMA(closeM15, Inp_HMA_Trend, 1);
   g_hmaT_prev = HMA(closeM15, Inp_HMA_Trend, 2);
   if(g_hmaT_cur == 0.0 || g_hmaT_prev == 0.0) return false;
   g_slopeT    = g_hmaT_cur - g_hmaT_prev;

   // H1
   g_hmaH1_cur  = HMA(closeH1, Inp_HMA_H1, 1);
   g_hmaH1_prev = HMA(closeH1, Inp_HMA_H1, 2);
   if(g_hmaH1_cur == 0.0 || g_hmaH1_prev == 0.0) return false;
   g_slopeH1    = g_hmaH1_cur - g_hmaH1_prev;

   return true;
}

//===================================================================
//| Choppiness Index
//===================================================================
double ChoppinessIndex(const double &high[], const double &low[],
                       const double &close[], int period, int shift)
{
   if(shift + period >= ArraySize(high)) return 100.0;
   double atrSum = 0.0, highMax = high[shift], lowMin = low[shift];
   for(int i = 0; i < period; i++)
   {
      int idx = shift + i;
      if(idx >= ArraySize(high)) return 100.0;
      double prevC = (idx + 1 < ArraySize(close)) ? close[idx + 1] : close[idx];
      double tr = MathMax(high[idx] - low[idx],
                  MathMax(MathAbs(high[idx] - prevC), MathAbs(low[idx] - prevC)));
      atrSum += tr;
      if(high[idx] > highMax) highMax = high[idx];
      if(low[idx]  < lowMin)  lowMin  = low[idx];
   }
   double range = highMax - lowMin;
   if(range <= 0.0 || atrSum <= 0.0) return 100.0;
   return 100.0 * MathLog10(atrSum / range) / MathLog10((double)period);
}

//===================================================================
//| Swing High / Low
//===================================================================
double LastSwingHigh(const double &high[], int lookback, int pivot, int shift)
{
   double sh = 0.0;
   for(int i = shift + pivot; i < shift + lookback - pivot; i++)
   {
      bool ok = true;
      for(int j = 1; j <= pivot; j++)
      {
         if(i - j < 0 || i + j >= ArraySize(high)) { ok = false; break; }
         if(high[i] <= high[i-j] || high[i] <= high[i+j]) { ok = false; break; }
      }
      if(ok && high[i] > sh) sh = high[i];
   }
   return sh;
}

double LastSwingLow(const double &low[], int lookback, int pivot, int shift)
{
   double sl = DBL_MAX;
   for(int i = shift + pivot; i < shift + lookback - pivot; i++)
   {
      bool ok = true;
      for(int j = 1; j <= pivot; j++)
      {
         if(i - j < 0 || i + j >= ArraySize(low)) { ok = false; break; }
         if(low[i] >= low[i-j] || low[i] >= low[i+j]) { ok = false; break; }
      }
      if(ok && low[i] < sl) sl = low[i];
   }
   return (sl == DBL_MAX) ? 0.0 : sl;
}

//===================================================================
//| Score Probabiliste Continu [0.0 → 1.0]
//|
//| [B6] Les filtres durs ADX/CI sont supprimés d'OnTick.
//|      C'est ici que le rejet se fait, graduellement.
//|      ADX < ADX_Range → scoreADX = 0 → prob faible → rejet par MinProb
//|      CI > Chop_Max   → scoreChop = 0 → idem
//===================================================================
double SetupProbability(double adx, double slopeH1_val, double atrMA,
                        double volRatio, double ci)
{
   // ADX : linéaire de ADX_Range (0) à 35 (1), plafond au-delà
   double scoreADX = 0.0;
   if(adx >= Inp_ADX_Range)
      scoreADX = (adx >= 35.0) ? 1.0 : (adx - Inp_ADX_Range) / (35.0 - Inp_ADX_Range);

   // H1 momentum : normalisé, plafond à 0.25×ATR_MA
   double slopeNorm = (atrMA > 0.0) ? MathAbs(slopeH1_val) / atrMA : 0.0;
   double scoreH1   = MathMin(1.0, slopeNorm / 0.25);

   // Volatilité : pic gaussien centré sur 1.3×ATR_MA
   double scoreVol = 0.0;
   if(volRatio >= Inp_ATR_Min_Mult && volRatio <= Inp_ATR_Max_Mult)
   {
      double center    = 1.3;
      double halfRange = (Inp_ATR_Max_Mult - Inp_ATR_Min_Mult) / 2.0;
      scoreVol = 1.0 - MathMin(1.0, MathAbs(volRatio - center) / halfRange);
   }

   // Choppiness : linéaire de 0 (CI=Chop_Max) à 1 (CI=0)
   double scoreChop = (ci < Inp_Chop_Max)
                      ? MathMax(0.0, 1.0 - ci / Inp_Chop_Max)
                      : 0.0;

   double totalW = Inp_W_ADX + Inp_W_H1 + Inp_W_VOL + Inp_W_CHOP;
   if(totalW <= 0.0) return 0.0;

   double prob = (Inp_W_ADX  * scoreADX  +
                  Inp_W_H1   * scoreH1   +
                  Inp_W_VOL  * scoreVol  +
                  Inp_W_CHOP * scoreChop) / totalW;

   return MathMax(0.0, MathMin(1.0, prob));
}

//===================================================================
//| [B7] Kelly Glissant — winrate et payoff calculés sur les N
//|      derniers trades réels (buffer circulaire g_tradeProfit[])
//|      Avant d'avoir Inp_Kelly_Window trades, utilise les valeurs
//|      initiales configurées par l'utilisateur.
//===================================================================
void KellyGetParams(double &wr_out, double &pr_out)
{
   if(g_tradeFilled < Inp_Kelly_Window)
   {
      // Pas encore assez de données → valeurs initiales
      wr_out = Inp_Kelly_WR_Init;
      pr_out = Inp_Kelly_PR_Init;
      return;
   }

   int wins = 0;
   double sumWin = 0.0, sumLoss = 0.0;
   int n = MathMin(g_tradeFilled, Inp_Kelly_Window);

   for(int i = 0; i < n; i++)
   {
      double p = g_tradeProfit[i];
      if(p >= 0.0) { wins++; sumWin  += p; }
      else         {          sumLoss += MathAbs(p); }
   }

   int losses = n - wins;
   wr_out = (n > 0) ? (double)wins / (double)n : Inp_Kelly_WR_Init;

   // Payoff = gain moyen / perte moyenne
   double avgWin  = (wins   > 0) ? sumWin  / wins   : 0.0;
   double avgLoss = (losses > 0) ? sumLoss / losses : 1.0;
   pr_out = (avgLoss > 0.0) ? avgWin / avgLoss : Inp_Kelly_PR_Init;

   // Garde-fous
   wr_out = MathMax(0.01, MathMin(0.99, wr_out));
   pr_out = MathMax(0.10, pr_out);
}

double KellyRisk(double setupProb)
{
   double wr, pr;
   KellyGetParams(wr, pr);

   double q         = 1.0 - wr;
   double kellyFull = (pr > 0.0) ? (wr * pr - q) / pr : 0.0;
   if(kellyFull <= 0.0) return Inp_RiskFloor;

   double kellyFrac = kellyFull * Inp_Kelly_Fraction * 100.0; // en %

   // Modulation linéaire par probabilité du setup
   double probRange = 1.0 - Inp_MinProb;
   double risk = Inp_RiskFloor;
   if(probRange > 0.0)
      risk = Inp_RiskFloor +
             (kellyFrac - Inp_RiskFloor) * ((setupProb - Inp_MinProb) / probRange);

   return MathMax(Inp_RiskFloor, MathMin(Inp_RiskCeil, risk));
}

//===================================================================
//| SL Adaptatif selon ADX (inchangé depuis v4, correct)
//===================================================================
double AdaptiveSLMult(double adx)
{
   if(adx >= 35.0) return Inp_SL_Mult_Trend;
   if(adx >= 25.0)
   {
      double t = (adx - 25.0) / (35.0 - 25.0);
      return Inp_SL_Mult_Base - t * (Inp_SL_Mult_Base - Inp_SL_Mult_Trend);
   }
   double t = MathMax(0.0, (adx - Inp_ADX_Range) / (25.0 - Inp_ADX_Range));
   return Inp_SL_Mult_Weak - t * (Inp_SL_Mult_Weak - Inp_SL_Mult_Base);
}

//===================================================================
//| [B2] Filtre News corrigé
//|
//| LOGIQUE v4 (cassée) :
//|   if(dt.hour == newsHour && curMin >= 60 - N) → bloque à H+55, H+56...
//|   Ce n'est pas avant H+1, c'est dans la même heure déjà passée.
//|
//| LOGIQUE v5 (correcte) :
//|   Pour chaque heure clé H dans g_newsHours :
//|     Bloque si on est dans les N premières minutes de H    (après H)
//|     Bloque si on est dans les N dernières minutes de H-1  (avant H)
//===================================================================
bool IsNewsBlocked()
{
   if(!Inp_FilterNews) return false;
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int curHour = dt.hour;
   int curMin  = dt.min;

   for(int i = 0; i < ArraySize(g_newsHours); i++)
   {
      int nh = g_newsHours[i];

      // Bloc APRÈS la publication : premières minutes de l'heure clé
      if(curHour == nh && curMin < Inp_News_BlockMins)
         return true;

      // Bloc AVANT la publication : dernières minutes de l'heure précédente
      // On compare curHour avec nh-1, en gérant le cas minuit (nh=0 → pas de H-1)
      if(nh > 0 && curHour == nh - 1 && curMin >= 60 - Inp_News_BlockMins)
         return true;
   }
   return false;
}

bool IsSessionAllowed()
{
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   if(dt.hour < Inp_Session_Start || dt.hour >= Inp_Session_End) return false;
   return !IsNewsBlocked();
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
//| Parse des heures news
//===================================================================
void ParseNewsHours()
{
   ArrayResize(g_newsHours, 0);
   string parts[];
   int n = StringSplit(Inp_NewsHours, ',', parts);
   for(int i = 0; i < n; i++)
   {
      StringTrimLeft(parts[i]); StringTrimRight(parts[i]);
      int h = (int)StringToInteger(parts[i]);
      if(h >= 0 && h <= 23)
      {
         int sz = ArraySize(g_newsHours);
         ArrayResize(g_newsHours, sz + 1);
         g_newsHours[sz] = h;
      }
   }
}

//===================================================================
//| Calcul de lot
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
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lotMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot     = MathFloor((riskAmt / riskPerLot) / lotStep) * lotStep;
   return MathMax(lotMin, MathMin(lotMax, lot));
}

//===================================================================
//| Trailing Stop — scan multi-positions par commentaire (v4 correct)
//===================================================================
void ManageTrailingStop()
{
   if(!Inp_UseTrailing) return;

   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);
   if(CopyBuffer(g_atrM15, 0, 0, 3, atrBuf) < 2) return;
   double trailDist = atrBuf[1] * Inp_Trail_ATR_Mult;

   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL)  != _Symbol)         continue;
      if(PositionGetInteger(POSITION_MAGIC)  != Inp_MagicNumber) continue;
      if(StringFind(PositionGetString(POSITION_COMMENT), "_TP2") < 0) continue;

      ENUM_POSITION_TYPE pt = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);

      if(pt == POSITION_TYPE_BUY)
      {
         double newSL = NormalizeDouble(tick.bid - trailDist, g_symDigits);
         if(newSL > curSL + _Point)
            trade.PositionModify(ticket, newSL, curTP);
      }
      else
      {
         double newSL = NormalizeDouble(tick.ask + trailDist, g_symDigits);
         if(newSL < curSL - _Point || curSL == 0.0)
            trade.PositionModify(ticket, newSL, curTP);
      }
   }
}

//===================================================================
//| Positions helpers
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

//===================================================================
//| [B5 + B7] OnTradeTransaction
//|
//| v4 mettait à jour g_equityPeak ici → doublon incohérent supprimé.
//| v5 enregistre le profit dans le buffer circulaire Kelly glissant.
//===================================================================
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest     &,
                        const MqlTradeResult      &)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)  return;
   if(trans.deal_type != DEAL_TYPE_BUY &&
      trans.deal_type != DEAL_TYPE_SELL)          return;

   ulong dealId = trans.deal;
   if(!HistoryDealSelect(dealId)) return;
   if(HistoryDealGetInteger(dealId, DEAL_MAGIC)  != Inp_MagicNumber) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(dealId, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   double profit = HistoryDealGetDouble(dealId, DEAL_PROFIT);

   // Streak de pertes
   if(profit < 0.0) g_lossStreak++;
   else             g_lossStreak = 0;

   // [B7] Enregistrement dans buffer circulaire Kelly
   if(Inp_Kelly_Window > 0)
   {
      int sz = ArraySize(g_tradeProfit);
      if(sz < Inp_Kelly_Window)
      {
         // Phase d'initialisation : on agrandit jusqu'à Window
         ArrayResize(g_tradeProfit, sz + 1);
         ArrayResize(g_tradeSLDist, sz + 1);
         g_tradeHead = sz;
         g_tradeFilled++;
      }
      g_tradeProfit[g_tradeHead] = profit;
      g_tradeSLDist[g_tradeHead] = 0.0; // réservé pour usage futur (SL réel)
      g_tradeHead = (g_tradeHead + 1) % Inp_Kelly_Window;
      if(g_tradeFilled < Inp_Kelly_Window) g_tradeFilled++;
   }

   // [B5] PAS de mise à jour g_equityPeak ici — fait en continu dans OnTick
}

//===================================================================
//| OnInit
//===================================================================
int OnInit()
{
   g_symDigits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   g_pipFactor = (g_symDigits == 5 || g_symDigits == 3) ? 10.0 : 1.0;
   g_minBars   = Inp_HMA_Trend + (int)MathSqrt((double)Inp_HMA_Trend)
                 + Inp_Struct_Lookback + 3 + 15;

   g_atrM15 = iATR(_Symbol, PERIOD_M15, Inp_ATR_Period);
   g_adxM15 = iADX(_Symbol, PERIOD_M15, Inp_ADX_Period);
   g_atrH1  = iATR(_Symbol, PERIOD_H1,  Inp_ATR_Period);

   if(g_atrM15 == INVALID_HANDLE || g_adxM15 == INVALID_HANDLE ||
      g_atrH1  == INVALID_HANDLE)
   { Print("Erreur handles : ", GetLastError()); return INIT_FAILED; }

   trade.SetExpertMagicNumber(Inp_MagicNumber);
   trade.SetDeviationInPoints(Inp_Slippage);
   trade.SetTypeFilling(ORDER_FILLING_RETURN);

   g_balanceInit = AccountInfoDouble(ACCOUNT_BALANCE);
   g_equityPeak  = AccountInfoDouble(ACCOUNT_EQUITY);
   g_barsSinceEntry = Inp_MinBarsBetween + 1; // pas de blocage initial

   // Validation poids
   double wSum = Inp_W_ADX + Inp_W_H1 + Inp_W_VOL + Inp_W_CHOP;
   if(wSum <= 0.0)
   { Print("ERREUR : somme des poids probabilistes = 0"); return INIT_FAILED; }

   // Initialisation buffers Kelly
   ArrayResize(g_tradeProfit, 0);
   ArrayResize(g_tradeSLDist, 0);
   g_tradeHead   = 0;
   g_tradeFilled = 0;

   ParseNewsHours();

   // Affichage Kelly initial
   double kellyFull0 = (Inp_Kelly_PR_Init > 0.0)
      ? (Inp_Kelly_WR_Init * Inp_Kelly_PR_Init - (1.0 - Inp_Kelly_WR_Init))
        / Inp_Kelly_PR_Init * 100.0
      : 0.0;
   double kellyFrac0 = kellyFull0 * Inp_Kelly_Fraction;

   Print("HMA_EA v5 | ", _Symbol,
         " | Digits:",       g_symDigits,
         " | BalanceInit:",  DoubleToString(g_balanceInit, 2),
         " | KellyInit:",    DoubleToString(kellyFrac0, 2), "%",
         " | Window:",       Inp_Kelly_Window, " trades",
         " | MinProb:",      DoubleToString(Inp_MinProb, 2),
         " | NewsHours:",    ArraySize(g_newsHours),
         " | MinBars:",      Inp_MinBarsBetween);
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

   // Affichage Kelly final pour diagnostic
   double wr, pr;
   KellyGetParams(wr, pr);
   double kellyFull = (pr > 0.0) ? (wr * pr - (1.0 - wr)) / pr * 100.0 : 0.0;
   Print("HMA_EA v5 stop | WR:", DoubleToString(wr * 100.0, 1), "%",
         " | Payoff:", DoubleToString(pr, 2),
         " | Kelly brut:", DoubleToString(kellyFull, 1), "%",
         " | Trades enregistrés:", g_tradeFilled,
         " | Raison:", reason);
}

//===================================================================
//| OnTick
//===================================================================
void OnTick()
{
   // Trailing à chaque tick
   ManageTrailingStop();

   // Nouvelle bougie M15 uniquement
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M15, SERIES_LASTBAR_DATE);
   if(curBar == g_lastBar) return;
   g_lastBar = curBar;

   // [B1] Incrément du compteur à chaque nouvelle bougie
   if(g_barsSinceEntry < 9999) g_barsSinceEntry++;

   if(g_pauseLeft > 0) { g_pauseLeft--; return; }

   if(Bars(_Symbol, PERIOD_M15) < g_minBars + Inp_ATR_MA_Period + 10) return;

   // Session & news
   if(!IsSessionAllowed()) return;

   // ----------------------------------------------------------------
   // Circuit-breaker equity (rolling peak) + balance initiale
   // [B5] Seul endroit où g_equityPeak est mis à jour
   // ----------------------------------------------------------------
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   if(equity > g_equityPeak) g_equityPeak = equity;

   if(g_equityPeak > 0.0 &&
      (g_equityPeak - equity) / g_equityPeak * 100.0 >= Inp_MaxDD_Equity)
   { Print("DD equity atteint (", DoubleToString(Inp_MaxDD_Equity, 1), "%)"); return; }

   if(g_balanceInit > 0.0 &&
      (g_balanceInit - balance) / g_balanceInit * 100.0 >= Inp_MaxDD_Balance)
   { Print("DD balance atteint (", DoubleToString(Inp_MaxDD_Balance, 1), "%)"); return; }

   // Streak de pertes
   if(g_lossStreak >= Inp_MaxLoss_Streak)
   {
      Print("Streak ", g_lossStreak, " — pause ", Inp_Pause_Bars, " bougies.");
      g_pauseLeft  = Inp_Pause_Bars;
      g_lossStreak = 0;
      return;
   }

   // ----------------------------------------------------------------
   // Chargement des données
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
   // [B6] PAS de filtres durs ADX/CI ici
   //      Le score probabiliste gère seul le rejet via Inp_MinProb
   // ----------------------------------------------------------------

   // Volatilité encadrée (filtre dur conservé car purement technique)
   double volRatio = (atrMA > 0.0) ? atr0 / atrMA : 1.0;
   if(volRatio < Inp_ATR_Min_Mult || volRatio > Inp_ATR_Max_Mult) return;

   // Spread
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;
   double spreadPips = (tick.ask - tick.bid) / (_Point * g_pipFactor);
   if(spreadPips > MaxSpreadAllowed()) return;

   // ----------------------------------------------------------------
   // [B3] Cache HMA — toutes slopes déduites, zéro appel HMA extra
   // ----------------------------------------------------------------
   if(!RefreshHMACache(closeM15, closeH1)) return;

   // ----------------------------------------------------------------
   // Signaux HMA
   // ----------------------------------------------------------------
   bool crossLong  = (g_hmaF_prev <= g_hmaS_prev) && (g_hmaF_cur > g_hmaS_cur);
   bool crossShort = (g_hmaF_prev >= g_hmaS_prev) && (g_hmaF_cur < g_hmaS_cur);

   // Confirmation momentum : slope déduit du cache, pas de HMASlope() appelé
   double slopeMin = atrMA * Inp_Slope_Min_Mult;
   if(crossLong  &&  g_slopeF < slopeMin)  crossLong  = false;
   if(crossShort && -g_slopeF < slopeMin)  crossShort = false;

   // Filtre tendance M15 (slope déduit du cache)
   bool bullM15 = (closeM15[1] > g_hmaT_cur) && (g_slopeT > 0.0);
   bool bearM15 = (closeM15[1] < g_hmaT_cur) && (g_slopeT < 0.0);

   // Filtre H1 (slope déduit du cache)
   bool bullH1 = (closeH1[1] > g_hmaH1_cur) && (g_slopeH1 > 0.0);
   bool bearH1 = (closeH1[1] < g_hmaH1_cur) && (g_slopeH1 < 0.0);

   bool sigLong  = crossLong  && bullM15 && bullH1;
   bool sigShort = crossShort && bearM15 && bearH1;
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // Structure S/R
   // ----------------------------------------------------------------
   if(Inp_UseStructFilter)
   {
      double swHigh = LastSwingHigh(highM15, Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double swLow  = LastSwingLow (lowM15,  Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double buf    = atr0 * Inp_Struct_Buffer;
      if(sigLong  && swHigh > 0.0 && (swHigh - tick.ask) < buf) sigLong  = false;
      if(sigShort && swLow  > 0.0 && (tick.bid - swLow)  < buf) sigShort = false;
   }
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // [B1] Anti-overtrading — compteur montant correct
   // ----------------------------------------------------------------
   if(g_barsSinceEntry < Inp_MinBarsBetween) return;

   // ----------------------------------------------------------------
   // Stop & Reverse — ferme l'opposé, attend la bougie suivante
   // ----------------------------------------------------------------
   ENUM_POSITION_TYPE oppType = sigLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   if(HasPosition(oppType))
   {
      ClosePositions(oppType);
      g_barsSinceEntry = 0; // repart de zéro → blocage Inp_MinBarsBetween bougies
      return;
   }
   ENUM_POSITION_TYPE ownType = sigLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(HasPosition(ownType)) return;

   // ----------------------------------------------------------------
   // Score probabiliste — [B6] seul gardien du régime maintenant
   // ----------------------------------------------------------------
   double ci   = ChoppinessIndex(highM15, lowM15, closeM15, Inp_Chop_Period, 1);
   double prob = SetupProbability(adx0, g_slopeH1, atrMA, volRatio, ci);
   if(prob < Inp_MinProb)
   {
      // Log discret — pas de Print à chaque bougie pour ne pas saturer le journal
      return;
   }

   // ----------------------------------------------------------------
   // [B7] Kelly glissant → risque dynamique adapté aux perfs réelles
   // ----------------------------------------------------------------
   double riskPct = KellyRisk(prob);

   // SL adaptatif
   double slMult  = AdaptiveSLMult(adx0);
   double slDist  = atr0 * slMult;
   double tp1Dist = atr0 * Inp_TP1_ATR_Mult;
   double tp2Dist = atr0 * Inp_TP2_ATR_Mult;

   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDist < minDist || tp2Dist < minDist)
   { Print("SL/TP sous stops level — ignoré."); return; }

   // ----------------------------------------------------------------
   // [B4] Calcul lot sécurisé — annulation si lotFull < 2×lotMin
   // ----------------------------------------------------------------
   double lotFull = CalcLot(riskPct, slDist);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

   // Sécurité : on doit pouvoir ouvrir DEUX positions distinctes ≥ lotMin
   if(lotFull < 2.0 * lotMin)
   {
      Print("Lot total (", DoubleToString(lotFull, 2), ") < 2×lotMin — trade ignoré.");
      return;
   }

   double lotHalf = MathFloor((lotFull / 2.0) / lotStep) * lotStep;
   // lotHalf ne peut plus être < lotMin grâce au garde-fou ci-dessus
   double lotMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   lotHalf = MathMin(lotHalf, lotMax);

   // ----------------------------------------------------------------
   // Exécution — 2 ordres (TP1 partiel + TP2 trailing)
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
         res2 = trade.Buy(lotHalf, _Symbol, ask, sl, tp2, Inp_Comment + "_TP2");
   }
   else
   {
      double sl  = NormalizeDouble(bid + slDist,  g_symDigits);
      double tp1 = NormalizeDouble(bid - tp1Dist, g_symDigits);
      double tp2 = NormalizeDouble(bid - tp2Dist, g_symDigits);
      res1 = trade.Sell(lotHalf, _Symbol, bid, sl, tp1, Inp_Comment + "_TP1");
      if(res1)
         res2 = trade.Sell(lotHalf, _Symbol, bid, sl, tp2, Inp_Comment + "_TP2");
   }

   if(!res1)
   {
      Print("Erreur TP1 [", GetLastError(), "] : ", trade.ResultRetcodeDescription());
      return;
   }

   // [B1] Reset compteur uniquement si le trade est effectivement ouvert
   g_barsSinceEntry = 0;

   // Kelly stats courantes pour log
   double wr_log, pr_log;
   KellyGetParams(wr_log, pr_log);

   Print("TRADE ", sigLong ? "BUY" : "SELL",
         " | Prob:",    DoubleToString(prob,   3),
         " | Risk%:",   DoubleToString(riskPct,2),
         " | SL_x:",    DoubleToString(slMult, 2),
         " | Lot×2:",   DoubleToString(lotHalf * 2.0, 2),
         " | SL:",      DoubleToString(slDist  / _Point, 0), "pts",
         " | TP1:",     DoubleToString(tp1Dist / _Point, 0), "pts",
         " | TP2:",     DoubleToString(tp2Dist / _Point, 0), "pts",
         " | ADX:",     DoubleToString(adx0,   1),
         " | CI:",      DoubleToString(ci,      1),
         " | Vol:",     DoubleToString(volRatio,2),
         " | WR:",      DoubleToString(wr_log * 100.0, 1), "%",
         " | PR:",      DoubleToString(pr_log,  2),
         " | KTrades:", g_tradeFilled);
}
//+------------------------------------------------------------------+
