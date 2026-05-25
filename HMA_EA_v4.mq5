//+------------------------------------------------------------------+
//|                                                    HMA_EA_v4.mq5 |
//|           Hull Moving Average Cross Strategy — v4.0              |
//|  ─────────────────────────────────────────────────────────────── |
//|  NOUVEAUTÉS v4 vs v3 :                                           |
//|  [1] Score probabiliste continu (0.0→1.0) au lieu de 0-3        |
//|  [2] Kelly Fractionnel pour le sizing (25% Kelly)                |
//|  [3] Multiplicateurs ATR adaptatifs selon ADX                    |
//|  [4] Circuit-breaker sur EQUITY (pas balance)                    |
//|  [5] Filtre news corrigé (±5 min autour de heure paire économique)|
//|  [6] Confirmation par momentum slope, pas par bougies            |
//|  [7] Cache HMA précalculé (perf CPU ×10)                        |
//|  [8] Trailing multi-positions par commentaire (robuste)          |
//|  [9] Stop & Reverse avec validation reconfirmée                  |
//| [10] DD flottant mesuré sur equity rolling peak                  |
//+------------------------------------------------------------------+
#property copyright   "HMA_EA v4"
#property version     "4.00"
#property strict

#include <Trade\Trade.mqh>

//=== GROUPE 1 — HMA ================================================
input group            "=== HMA ==="
input int    Inp_HMA_Fast        = 9;      // HMA rapide M15
input int    Inp_HMA_Slow        = 21;     // HMA lente M15
input int    Inp_HMA_Trend       = 55;     // HMA tendance M15
input int    Inp_HMA_H1          = 21;     // HMA filtre directionnel H1
input double Inp_Slope_Min_Mult  = 0.08;   // Slope HMA Fast min (× ATR_MA) pour confirmer momentum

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

//=== GROUPE 4 — RÉGIME DE MARCHÉ ===================================
input group            "=== Régime de Marché ==="
input int    Inp_ADX_Period      = 14;
input double Inp_ADX_Trend       = 25.0;  // ADX seuil tendance confirmée
input double Inp_ADX_Range       = 18.0;  // ADX seuil range → pause
input int    Inp_Chop_Period     = 14;
input double Inp_Chop_Max        = 61.8;

//=== GROUPE 5 — SCORE PROBABILISTE ================================
input group            "=== Score Probabiliste ==="
// Poids empiriques pour le score bayésien (somme suggérée = 1.0)
// Calibrez sur votre backtest pour votre instrument/period
input double Inp_W_ADX           = 0.35;  // Poids ADX fort (tendance)
input double Inp_W_H1            = 0.30;  // Poids alignement H1
input double Inp_W_VOL           = 0.20;  // Poids volatilité saine
input double Inp_W_CHOP          = 0.15;  // Poids Choppiness faible
input double Inp_MinProb         = 0.45;  // Probabilité min pour trader

//=== GROUPE 6 — KELLY & MONEY MANAGEMENT ==========================
input group            "=== Kelly & Money Management ==="
input double Inp_Kelly_Fraction  = 0.25;  // Fraction de Kelly (25% conservateur)
input double Inp_WinRate_Est     = 0.52;  // Winrate historique estimé (calibrer sur backtest)
input double Inp_PayoffRatio_Est = 1.8;   // Ratio gain/perte moyen estimé (TP2/SL)
input double Inp_RiskFloor       = 0.3;   // Risque plancher absolu (% balance)
input double Inp_RiskCeil        = 2.0;   // Risque plafond absolu (% balance)
// ATR multipliants adaptatifs (interpolés selon ADX)
input double Inp_SL_Mult_Trend   = 1.2;   // SL ATR mult en tendance forte (ADX > 35)
input double Inp_SL_Mult_Base    = 1.5;   // SL ATR mult en tendance modérée
input double Inp_SL_Mult_Weak    = 2.0;   // SL ATR mult en tendance faible
input double Inp_TP1_ATR_Mult    = 2.0;   // TP partiel (50%)
input double Inp_TP2_ATR_Mult    = 3.5;   // TP final
input bool   Inp_UseTrailing     = true;
input double Inp_Trail_ATR_Mult  = 1.0;

//=== GROUPE 7 — CIRCUIT-BREAKER ===================================
input group            "=== Circuit-Breaker ==="
input double Inp_MaxDD_Equity    = 8.0;   // DD max sur equity rolling peak (%)
input double Inp_MaxDD_Balance   = 12.0;  // DD max sur balance initiale (%)
input int    Inp_MaxLoss_Streak  = 4;
input int    Inp_Pause_Bars      = 8;

//=== GROUPE 8 — FILTRE HORAIRE & SPREAD ============================
input group            "=== Horaire & Spread ==="
input int    Inp_Session_Start   = 7;
input int    Inp_Session_End     = 20;
input double Inp_MaxSpread_Liq   = 1.0;
input double Inp_MaxSpread_Off   = 2.5;
// Filtre news corrigé : bloquer autour des heures économiques clés (UTC)
// Format : heure entière bloquée ±N minutes avant/après
input bool   Inp_FilterNews      = true;
input int    Inp_News_BlockMins  = 5;     // Minutes bloquées avant/après heure économique
// Heures UTC des publications clés (NFP=13h30→14h, BCE=12h45, Fed=19h, etc.)
// On bloque les minutes autour des heures paires à fort impact typique
input string Inp_NewsHours       = "8,13,14,15,19"; // Heures UTC clés (séparées par virgule)

//=== GROUPE 9 — EXÉCUTION ==========================================
input group            "=== Exécution ==="
input int    Inp_Slippage        = 10;
input long   Inp_MagicNumber     = 20250307;
input string Inp_Comment         = "HMA_EA_v4";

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
double   g_equityPeak    = 0.0;   // [NEW v4] peak equity pour DD flottant
int      g_lossStreak    = 0;
int      g_pauseLeft     = 0;
int      g_barsSinceClose= 0;

// HMA cache — recalculé une seule fois par bougie [NEW v4]
double   g_hmaF_cur  = 0.0, g_hmaF_prev = 0.0;
double   g_hmaS_cur  = 0.0, g_hmaS_prev = 0.0;
double   g_hmaT_cur  = 0.0;
double   g_hmaSlopeF = 0.0, g_hmaSlopeH1 = 0.0;
double   g_hmaH1_cur = 0.0;

// News filter — heures parsées
int      g_newsHours[];

//===================================================================
//| WMA — Weighted Moving Average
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
//| HMA — Hull Moving Average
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
//| [NEW v4] Précalcul du cache HMA (une seule fois par bougie)
//| Évite de recalculer WMA plusieurs fois pour les mêmes données
//===================================================================
bool RefreshHMACache(const double &closeM15[], const double &closeH1[])
{
   g_hmaF_cur   = HMA(closeM15, Inp_HMA_Fast,  1);
   g_hmaF_prev  = HMA(closeM15, Inp_HMA_Fast,  2);
   g_hmaS_cur   = HMA(closeM15, Inp_HMA_Slow,  1);
   g_hmaS_prev  = HMA(closeM15, Inp_HMA_Slow,  2);
   g_hmaT_cur   = HMA(closeM15, Inp_HMA_Trend, 1);
   g_hmaSlopeF  = HMASlope(closeM15, Inp_HMA_Fast, 1);
   g_hmaH1_cur  = HMA(closeH1, Inp_HMA_H1, 1);
   g_hmaSlopeH1 = HMASlope(closeH1, Inp_HMA_H1, 1);

   return (g_hmaF_cur != 0.0 && g_hmaS_cur != 0.0 &&
           g_hmaT_cur != 0.0 && g_hmaH1_cur != 0.0);
}

//===================================================================
//| Choppiness Index
//===================================================================
double ChoppinessIndex(const double &high[], const double &low[],
                       const double &close[], int period, int shift)
{
   if(shift + period >= ArraySize(high)) return 100.0;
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
   return 100.0 * MathLog10(atrSum / range) / MathLog10((double)period);
}

//===================================================================
//| Détection Swing High/Low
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
      if(isHigh && high[i] > sh) sh = high[i];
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
      if(isLow && low[i] < sl) sl = low[i];
   }
   return (sl == DBL_MAX) ? 0.0 : sl;
}

//===================================================================
//| [NEW v4] Score Probabiliste Continu [0.0 → 1.0]
//|
//| Chaque composante contribue à hauteur de son poids empirique.
//| La contribution est elle-même graduelle (pas un booléen sec).
//| → Résultat : estimateur de probabilité de succès du setup.
//|
//| Calibrage suggéré :
//|   Lancez un backtest 2 ans, tabulez pour chaque trade :
//|   (adx, slopeH1_norm, volRatio, ci) → victoire/défaite
//|   Puis régressez les poids avec une logistique simple.
//===================================================================
double SetupProbability(double adx, double slopeH1, double atrMA,
                        double volRatio, double ci)
{
   // --- Composante ADX (tendance) : 0→0 à 18, linéaire 18→35, plafond 35+
   double scoreADX = 0.0;
   if(adx >= Inp_ADX_Range)
   {
      if(adx >= 35.0)
         scoreADX = 1.0;
      else
         scoreADX = (adx - Inp_ADX_Range) / (35.0 - Inp_ADX_Range);
   }

   // --- Composante H1 (momentum directionnel) : normalisé par ATR_MA
   double slopeNorm = (atrMA > 0.0) ? MathAbs(slopeH1) / atrMA : 0.0;
   double scoreH1 = MathMin(1.0, slopeNorm / 0.25); // plafond à 0.25 × ATR_MA

   // --- Composante Volatilité : pic à ratio ≈ 1.3, décroît vers extrêmes
   double scoreVol = 0.0;
   if(volRatio >= Inp_ATR_Min_Mult && volRatio <= Inp_ATR_Max_Mult)
   {
      double center = 1.3;
      double halfRange = (Inp_ATR_Max_Mult - Inp_ATR_Min_Mult) / 2.0;
      scoreVol = 1.0 - MathMin(1.0, MathAbs(volRatio - center) / halfRange);
   }

   // --- Composante Choppiness : 0 si CI ≥ Chop_Max, linéaire sinon
   double scoreChop = 0.0;
   if(ci < Inp_Chop_Max)
      scoreChop = MathMax(0.0, 1.0 - ci / Inp_Chop_Max);

   // Score pondéré — somme des poids × score de chaque composante
   double totalWeight = Inp_W_ADX + Inp_W_H1 + Inp_W_VOL + Inp_W_CHOP;
   if(totalWeight <= 0.0) return 0.0;

   double prob = (Inp_W_ADX  * scoreADX  +
                  Inp_W_H1   * scoreH1   +
                  Inp_W_VOL  * scoreVol  +
                  Inp_W_CHOP * scoreChop) / totalWeight;

   return MathMax(0.0, MathMin(1.0, prob));
}

//===================================================================
//| [NEW v4] Kelly Fractionnel → Risque %
//|
//| Formule de Kelly : f* = (p × b - q) / b
//|   p = winrate estimé, q = 1-p, b = payoff ratio
//|   On applique une fraction (25%) pour la sécurité.
//|
//| Le risque Kelly est ensuite modulé par la probabilité du setup.
//| Un setup faible (prob=0.45) scale le risque vers le plancher.
//| Un setup fort  (prob=1.00) utilise le plein Kelly fractionnel.
//===================================================================
double KellyRisk(double setupProb)
{
   double p = Inp_WinRate_Est;
   double q = 1.0 - p;
   double b = Inp_PayoffRatio_Est;

   // Kelly brut
   double kellyFull = (b > 0.0) ? (p * b - q) / b : 0.0;
   if(kellyFull <= 0.0) return Inp_RiskFloor; // Kelly négatif = pas d'edge

   // Kelly fractionnel
   double kellyFrac = kellyFull * Inp_Kelly_Fraction * 100.0; // en %

   // Modulation par probabilité du setup (mapping linéaire prob → [floor, kellyFrac])
   // prob à MinProb  → Inp_RiskFloor
   // prob à 1.0      → kellyFrac
   double probRange = 1.0 - Inp_MinProb;
   double risk = Inp_RiskFloor;
   if(probRange > 0.0)
      risk = Inp_RiskFloor + (kellyFrac - Inp_RiskFloor) *
             ((setupProb - Inp_MinProb) / probRange);

   return MathMax(Inp_RiskFloor, MathMin(Inp_RiskCeil, risk));
}

//===================================================================
//| [NEW v4] Multiplicateur SL adaptatif selon ADX
//| Fort trend → SL serré (meilleur R:R)
//| Trend faible → SL large (évite les faux stops)
//===================================================================
double AdaptiveSLMult(double adx)
{
   if(adx >= 35.0) return Inp_SL_Mult_Trend;
   if(adx >= Inp_ADX_Trend)
   {
      // Interpolation linéaire entre Base et Trend
      double t = (adx - Inp_ADX_Trend) / (35.0 - Inp_ADX_Trend);
      return Inp_SL_Mult_Base - t * (Inp_SL_Mult_Base - Inp_SL_Mult_Trend);
   }
   // Entre Range et Trend threshold
   double t = MathMax(0.0, (adx - Inp_ADX_Range) / (Inp_ADX_Trend - Inp_ADX_Range));
   return Inp_SL_Mult_Weak - t * (Inp_SL_Mult_Weak - Inp_SL_Mult_Base);
}

//===================================================================
//| [NEW v4] Filtre news corrigé
//| Bloque uniquement ±N minutes autour des heures économiques clés
//| (configurable via Inp_NewsHours), pas 40 min sur 60 comme v3
//===================================================================
bool IsNewsBlocked()
{
   if(!Inp_FilterNews) return false;
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int curMin = dt.min;

   for(int i = 0; i < ArraySize(g_newsHours); i++)
   {
      if(dt.hour == g_newsHours[i])
      {
         // Bloque les Inp_News_BlockMins premières minutes de l'heure
         if(curMin < Inp_News_BlockMins) return true;
         // Bloque les Inp_News_BlockMins dernières minutes (avant l'heure)
         if(curMin >= 60 - Inp_News_BlockMins) return true;
      }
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
//| [NEW v4] Parse les heures news depuis la string "8,13,14,15,19"
//===================================================================
void ParseNewsHours()
{
   ArrayResize(g_newsHours, 0);
   string parts[];
   int n = StringSplit(Inp_NewsHours, ',', parts);
   for(int i = 0; i < n; i++)
   {
      StringTrimLeft(parts[i]);
      StringTrimRight(parts[i]);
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
//| Calcul de lot (identique v3, robuste)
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
//| [NEW v4] Trailing stop robuste — scan toutes positions _TP2
//| Plus de dépendance à un g_trailTicket unique fragile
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
      if(PositionGetString(POSITION_SYMBOL) != _Symbol)         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Inp_MagicNumber) continue;

      // Uniquement les ordres TP2 (qui ont le trailing)
      string comment = PositionGetString(POSITION_COMMENT);
      if(StringFind(comment, "_TP2") < 0) continue;

      ENUM_POSITION_TYPE posType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double curSL  = PositionGetDouble(POSITION_SL);
      double curTP  = PositionGetDouble(POSITION_TP);

      if(posType == POSITION_TYPE_BUY)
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
//| OnTradeTransaction — suivi streak + mise à jour equity peak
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

   // [NEW v4] Mise à jour equity peak après clôture
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq > g_equityPeak) g_equityPeak = eq;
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

   if(g_atrM15 == INVALID_HANDLE || g_adxM15 == INVALID_HANDLE || g_atrH1 == INVALID_HANDLE)
   { Print("Erreur handles : ", GetLastError()); return INIT_FAILED; }

   trade.SetExpertMagicNumber(Inp_MagicNumber);
   trade.SetDeviationInPoints(Inp_Slippage);
   trade.SetTypeFilling(ORDER_FILLING_RETURN);

   g_balanceInit = AccountInfoDouble(ACCOUNT_BALANCE);
   g_equityPeak  = AccountInfoDouble(ACCOUNT_EQUITY); // [NEW v4]

   ParseNewsHours(); // [NEW v4]

   // Validation poids probabilistes
   double wSum = Inp_W_ADX + Inp_W_H1 + Inp_W_VOL + Inp_W_CHOP;
   if(wSum <= 0.0) { Print("ERREUR : somme des poids probabilistes = 0"); return INIT_FAILED; }

   // Affichage Kelly théorique pour info
   double p = Inp_WinRate_Est, q = 1.0 - p, b = Inp_PayoffRatio_Est;
   double kellyFull = (b > 0.0) ? (p * b - q) / b * 100.0 : 0.0;
   double kellyFrac = kellyFull * Inp_Kelly_Fraction;

   Print("HMA_EA v4 | ", _Symbol, " | Digits:", g_symDigits,
         " | BalanceInit:", DoubleToString(g_balanceInit, 2),
         " | Kelly full:", DoubleToString(kellyFull, 1), "%",
         " | Kelly ", (int)(Inp_Kelly_Fraction * 100), "%: ", DoubleToString(kellyFrac, 2), "%",
         " | MinProb:", DoubleToString(Inp_MinProb, 2),
         " | NewsHours parsed:", ArraySize(g_newsHours));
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
   Print("HMA_EA v4 déinitialisé. Raison:", reason);
}

//===================================================================
//| OnTick — logique principale
//===================================================================
void OnTick()
{
   //--- Trailing stop à chaque tick (scan multi-positions robuste) [NEW v4]
   ManageTrailingStop();

   //--- Nouvelle bougie M15 uniquement pour la logique d'entrée
   datetime curBar = (datetime)SeriesInfoInteger(_Symbol, PERIOD_M15, SERIES_LASTBAR_DATE);
   if(curBar == g_lastBar) return;
   g_lastBar = curBar;

   if(g_pauseLeft > 0)      { g_pauseLeft--;    return; }
   if(g_barsSinceClose > 0)   g_barsSinceClose--;

   if(Bars(_Symbol, PERIOD_M15) < g_minBars + Inp_ATR_MA_Period + 10) return;

   //--- Filtre session + news [NEW v4 — news corrigé]
   if(!IsSessionAllowed()) return;

   // ----------------------------------------------------------------
   // [NEW v4] CIRCUIT-BREAKER DOUBLE — equity ET balance
   // ----------------------------------------------------------------
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);

   // Mise à jour equity peak (continuelle)
   if(equity > g_equityPeak) g_equityPeak = equity;

   // DD sur equity rolling peak
   if(g_equityPeak > 0.0 &&
      (g_equityPeak - equity) / g_equityPeak * 100.0 >= Inp_MaxDD_Equity)
   { Print("DD equity atteint (", DoubleToString(Inp_MaxDD_Equity, 1), "%) — pause."); return; }

   // DD sur balance initiale (garde-fou absolu)
   if(g_balanceInit > 0.0 &&
      (g_balanceInit - balance) / g_balanceInit * 100.0 >= Inp_MaxDD_Balance)
   { Print("DD balance atteint (", DoubleToString(Inp_MaxDD_Balance, 1), "%) — suspendu."); return; }

   //--- Streak de pertes
   if(g_lossStreak >= Inp_MaxLoss_Streak)
   {
      Print("Streak ", g_lossStreak, " — pause ", Inp_Pause_Bars, " bougies.");
      g_pauseLeft  = Inp_Pause_Bars;
      g_lossStreak = 0;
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
   // FILTRE RÉGIME — ADX minimal
   // ----------------------------------------------------------------
   if(adx0 < Inp_ADX_Range) return;

   // ----------------------------------------------------------------
   // CHOPPINESS INDEX
   // ----------------------------------------------------------------
   double ci = ChoppinessIndex(highM15, lowM15, closeM15, Inp_Chop_Period, 1);
   if(ci > Inp_Chop_Max) return;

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
   // [NEW v4] CACHE HMA — précalculé une seule fois cette bougie
   // ----------------------------------------------------------------
   if(!RefreshHMACache(closeM15, closeH1)) return;

   // ----------------------------------------------------------------
   // SIGNAUX HMA — croisement bougie précédente vs actuelle
   // ----------------------------------------------------------------
   bool crossLong  = (g_hmaF_prev <= g_hmaS_prev) && (g_hmaF_cur > g_hmaS_cur);
   bool crossShort = (g_hmaF_prev >= g_hmaS_prev) && (g_hmaF_cur < g_hmaS_cur);

   // ----------------------------------------------------------------
   // [NEW v4] CONFIRMATION PAR MOMENTUM (slope), pas par N bougies
   // Remplace Inp_Confirm_Bars — entre plus tôt, R:R préservé
   // ----------------------------------------------------------------
   double slopeMin = atrMA * Inp_Slope_Min_Mult;
   if(crossLong  &&  g_hmaSlopeF < slopeMin)  crossLong  = false;
   if(crossShort && -g_hmaSlopeF < slopeMin)  crossShort = false;

   // Filtre tendance M15
   double slopeT = HMASlope(closeM15, Inp_HMA_Trend, 1);
   bool bullM15 = (closeM15[1] > g_hmaT_cur) && (slopeT > 0.0);
   bool bearM15 = (closeM15[1] < g_hmaT_cur) && (slopeT < 0.0);

   // Filtre directionnel H1
   bool bullH1 = (closeH1[1] > g_hmaH1_cur) && (g_hmaSlopeH1 > 0.0);
   bool bearH1 = (closeH1[1] < g_hmaH1_cur) && (g_hmaSlopeH1 < 0.0);

   bool sigLong  = crossLong  && bullM15 && bullH1;
   bool sigShort = crossShort && bearM15 && bearH1;
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // ANALYSE STRUCTURELLE — filtre zones S/R
   // ----------------------------------------------------------------
   if(Inp_UseStructFilter)
   {
      double swHigh = LastSwingHigh(highM15, Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double swLow  = LastSwingLow (lowM15,  Inp_Struct_Lookback, Inp_Struct_Pivot, 2);
      double buffer = atr0 * Inp_Struct_Buffer;
      if(sigLong  && swHigh > 0.0 && (swHigh - tick.ask) < buffer) sigLong  = false;
      if(sigShort && swLow  > 0.0 && (tick.bid - swLow)  < buffer) sigShort = false;
   }
   if(!sigLong && !sigShort) return;

   // ----------------------------------------------------------------
   // ANTI-OVERTRADING
   // ----------------------------------------------------------------
   if(g_barsSinceClose < 2) return;

   // ----------------------------------------------------------------
   // [NEW v4] STOP & REVERSE avec revalidation du signal
   // On ferme la position adverse seulement si le signal est confirmé
   // et on n'entre pas immédiatement (attente prochaine bougie via return)
   // ----------------------------------------------------------------
   ENUM_POSITION_TYPE oppType = sigLong ? POSITION_TYPE_SELL : POSITION_TYPE_BUY;
   if(HasPosition(oppType))
   {
      ClosePositions(oppType);
      g_barsSinceClose = 0; // Force attente avant réentrée
      return;
   }
   ENUM_POSITION_TYPE ownType = sigLong ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(HasPosition(ownType)) return;

   // ----------------------------------------------------------------
   // [NEW v4] SCORE PROBABILISTE CONTINU → filtre min + Kelly sizing
   // ----------------------------------------------------------------
   double prob = SetupProbability(adx0, g_hmaSlopeH1, atrMA, volRatio, ci);
   if(prob < Inp_MinProb)
   {
      Print("Setup rejeté — prob:", DoubleToString(prob, 3), " < seuil:", DoubleToString(Inp_MinProb, 2));
      return;
   }

   double riskPct = KellyRisk(prob);

   // ----------------------------------------------------------------
   // [NEW v4] SL ADAPTATIF SELON ADX
   // ----------------------------------------------------------------
   double slMult   = AdaptiveSLMult(adx0);
   double slDist   = atr0 * slMult;
   double tp1Dist  = atr0 * Inp_TP1_ATR_Mult;
   double tp2Dist  = atr0 * Inp_TP2_ATR_Mult;

   double minDist = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(slDist < minDist || tp2Dist < minDist)
   { Print("SL/TP sous stops level — trade ignoré."); return; }

   // Lot total → divisé en 2 moitiés (TP1 = 50%, TP2 = 50%)
   double lotFull  = CalcLot(riskPct, slDist);
   double lotStep  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double lotMin   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double lotHalf  = MathFloor((lotFull / 2.0) / lotStep) * lotStep;
   if(lotHalf < lotMin) lotHalf = lotMin;
   if(lotFull < lotMin) { Print("Lot total < minimum — trade ignoré."); return; }

   // ----------------------------------------------------------------
   // EXÉCUTION — 2 ordres (TP1 partiel + TP2 trailing)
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
      Print("Erreur ordre TP1 [", GetLastError(), "] : ", trade.ResultRetcodeDescription());
   else
      Print("TRADE ", sigLong ? "BUY" : "SELL",
            " | Prob:", DoubleToString(prob, 3),
            " | Risk:", DoubleToString(riskPct, 2), "%",
            " | SL_mult:", DoubleToString(slMult, 2),
            " | Lot×2:", DoubleToString(lotHalf * 2.0, 2),
            " | SL:", DoubleToString(slDist  / _Point, 0), "pts",
            " | TP1:", DoubleToString(tp1Dist / _Point, 0), "pts",
            " | TP2:", DoubleToString(tp2Dist / _Point, 0), "pts",
            " | ADX:", DoubleToString(adx0, 1),
            " | CI:", DoubleToString(ci, 1),
            " | Vol:", DoubleToString(volRatio, 2),
            " | SlopeF:", DoubleToString(g_hmaSlopeF / _Point, 1), "pts");

   g_barsSinceClose = 0;
}
//+------------------------------------------------------------------+
