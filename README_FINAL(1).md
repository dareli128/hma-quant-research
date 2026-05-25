# HMA Systematic Trading Research
### Hull Moving Average — Système de Trading Quantitatif Adaptatif
#### Cinq versions · Recherche personnelle · Mathématiques appliquées · Finance quantitative

> Ce dépôt documente un projet de recherche personnel en trading systématique,
> conduit de manière autonome en parallèle d'études de mathématiques à
> l'Université de Douala (Cameroun). Il retrace le développement itératif
> d'un système quantitatif en cinq versions, de l'implémentation naïve d'un
> croisement de moyennes mobiles à un cadre probabiliste adaptatif intégrant
> gestion dynamique du risque, détection de régime et allocation de Kelly.
>
> Le projet a été développé en collaboration avec **Claude AI (Anthropic)**,
> utilisé comme assistant de recherche structuré tout au long du processus.

---

## Table des matières

1. [Vue d'ensemble du projet](#1-vue-densemble-du-projet)
2. [Fondements mathématiques — La Hull Moving Average](#2-fondements-mathématiques--la-hull-moving-average)
3. [Justification probabiliste](#3-justification-probabiliste)
4. [Liens avec le programme universitaire L1–L2](#4-liens-avec-le-programme-universitaire-l1l2)
5. [Architecture du système — cinq couches de décision](#5-architecture-du-système--cinq-couches-de-décision)
6. [Historique des versions — cycle de recherche itératif](#6-historique-des-versions--cycle-de-recherche-itératif)
7. [Sur le rôle de Claude AI](#7-sur-le-rôle-de-claude-ai)
8. [Lacunes identifiées — ce que la formation apporterait](#8-lacunes-identifiées--ce-que-la-formation-apporterait)
9. [Axes de recherche futurs](#9-axes-de-recherche-futurs)
10. [Technologies](#10-technologies)
11. [Structure du dépôt](#11-structure-du-dépôt)
12. [Note finale](#12-note-finale)

---

## 1. Vue d'ensemble du projet

Ce projet explore comment des outils issus des mathématiques appliquées —
moyennes mobiles pondérées, filtrage de volatilité, théorie de la décision,
estimation statistique — peuvent être combinés dans un cadre de trading
systématique cohérent.

L'objectif n'est pas de construire un système "rentable" au sens commercial.
Il est d'explorer, de modéliser, d'identifier les failles conceptuelles, et
de comprendre pourquoi elles existent. Chaque version du système est le
résultat d'une revue critique formelle de la version précédente : les problèmes
sont d'abord identifiés et documentés avant d'être corrigés.

Cette méthodologie — identifier avant de corriger — est la marque d'une
démarche de recherche, pas de développement logiciel ordinaire.

---

## 2. Fondements mathématiques — La Hull Moving Average

### 2.1 Weighted Moving Average (WMA)

La brique fondamentale du système est la **moyenne mobile pondérée (WMA)**.
Pour une série de prix `P₀, P₁, ..., P_{n-1}` (du plus récent au plus ancien),
la WMA de période `n` est définie par :

```
WMA(n) = Σᵢ₌₀ⁿ⁻¹ [ (n - i) · Pᵢ ] / Σᵢ₌₀ⁿ⁻¹ (n - i)
```

Le dénominateur vaut `n(n+1)/2`, somme des entiers de 1 à n.

Le poids attribué à l'observation la plus récente est `n`, celui de la plus
ancienne est `1`. La WMA est donc une **combinaison linéaire convexe** des
prix, à poids décroissants vers le passé.

Implémentation dans le projet (extrait v1) :

```mql5
double WMA(const double &src[], int period, int startIdx)
{
   double weightSum = 0.0, sum = 0.0;
   for(int i = 0; i < period; i++)
   {
      double w = (double)(period - i);   // poids linéaire décroissant
      sum       += src[startIdx + i] * w;
      weightSum += w;
   }
   return sum / weightSum;
}
```

### 2.2 Construction de la Hull Moving Average

La **Hull Moving Average** (Alan Hull, 2005) résout un problème structurel des
moyennes mobiles classiques : le compromis entre **réactivité** et
**lissage**. Une moyenne mobile courte réagit vite mais est bruitée ; une
moyenne longue est lisse mais retardée.

Hull propose de **supprimer le retard** en exploitant la différence entre deux
WMA de périodes différentes, puis en appliquant une WMA finale sur le résultat.

La formule complète est :

```
Étape 1 : Raw(k) = 2 · WMA(n/2, k) − WMA(n, k)    pour k = 0, ..., ⌊√n⌋−1
Étape 2 : HMA(n) = WMA(⌊√n⌋, Raw)
```

La série `Raw(k)` est appelée "série brute désalinée" dans la littérature. Elle
amplifie le signal de tendance récent en doublant la WMA courte et en
soustrayant la WMA longue. La WMA finale sur `⌊√n⌋` points lisse ensuite le
résultat.

Implémentation dans le projet (identique v1 à v5) :

```mql5
double HMA(const double &price[], int period, int shift)
{
   int sqrtP = (int)MathMax(2.0, MathSqrt((double)period));
   int halfP = (int)MathMax(1, period / 2);

   double raw[]; ArrayResize(raw, sqrtP);
   for(int k = 0; k < sqrtP; k++)
   {
      int off = shift + k;
      raw[k] = 2.0 * WMA(price, halfP, off) - WMA(price, period, off);
   }
   return WMA(raw, sqrtP, 0);
}
```

### 2.3 Propriétés analytiques notables

**Réduction du retard de phase.** La WMA classique de période n introduit un
retard de `(n-1)/2` bougies. La construction HMA réduit ce retard à
approximativement `⌊√n⌋/2` bougies — soit une réduction d'un facteur
proportionnel à `√n`.

**Dérivée discrète (slope).** La pente de la HMA à l'instant t est :

```
Slope(t) = HMA(t) − HMA(t−1)
```

C'est une approximation de la dérivée première discrète du processus lissé.
Dans le projet, cette quantité est utilisée comme indicateur de momentum :
une pente positive indique que la tendance s'accélère, une pente négative
qu'elle ralentit ou s'inverse.

**Trois périodes, trois rôles.** Le système utilise trois HMA simultanées :

| HMA | Période | Rôle |
|---|---|---|
| HMA Fast | 9 | Détection du croisement de signal |
| HMA Slow | 21 | Référence du croisement |
| HMA Trend | 55 | Filtre de tendance structurelle |

Les périodes 9, 21 et 55 sont des nombres de Fibonacci — propriété exploitée
empiriquement en analyse technique pour sa récurrence dans les structures de
marché.

---

## 3. Justification probabiliste

### 3.1 Le croisement HMA comme estimateur de changement de régime

Un croisement `HMA_Fast > HMA_Slow` est interprété comme un signal que la
dynamique de prix récente est supérieure à la dynamique de plus long terme.
Sur le plan probabiliste, c'est un test de la forme :

```
H₀ : tendance nulle ou négative
H₁ : tendance haussière
```

La statistique de test est implicitement `HMA_Fast(t) − HMA_Slow(t)`, et le
seuil de rejet est zéro. Ce test n'est pas un test statistique formalisé —
c'est précisément l'une des limitations conceptuelles majeures du système.

### 3.2 L'ATR comme mesure de dispersion conditionnelle

L'**Average True Range (ATR)** est une mesure de la volatilité réalisée du
processus de prix. Le "True Range" à l'instant t est défini par :

```
TR(t) = max[ H(t)−L(t),  |H(t)−C(t−1)|,  |L(t)−C(t−1)| ]
```

où H, L, C désignent respectivement le plus haut, le plus bas et le cours de
clôture. L'ATR est la moyenne mobile de TR sur une fenêtre glissante.

Dans le projet, l'ATR remplit deux fonctions :

**Calibration du Stop Loss et du Take Profit** : le SL est placé à
`ATR × k_SL` et le TP à `ATR × k_TP`, garantissant que les distances sont
proportionnelles à la volatilité effective du marché. C'est un mécanisme
d'**hétéroscédasticité adaptative** : on ajuste les paramètres de l'ordre en
fonction de la variance conditionnelle observée.

**Filtre de volatilité encadrée** : à partir de v2, le système exige
`ATR_min × ATR_MA ≤ ATR₀ ≤ ATR_max × ATR_MA`, où ATR_MA est la moyenne
de l'ATR sur 20 périodes. Ce filtre rejette les marchés "morts" (vol trop
faible → spread relatif prohibitif) et les marchés "explosifs" (vol trop
haute → stops impossibles à placer).

### 3.3 L'ADX comme indicateur de régime directionnel

L'**Average Directional Index (ADX)** mesure la force de la tendance,
indépendamment de sa direction. Il est défini à partir des mouvements
directionnels :

```
DM+ = max(H(t)−H(t−1), 0)    si  H(t)−H(t−1) > L(t−1)−L(t)
DM− = max(L(t−1)−L(t), 0)    sinon

ADX = SMA[ |DI+ − DI−| / (DI+ + DI−) ]  × 100
```

Un ADX > 25 indique conventionnellement un marché en tendance. En dessous
de 20, le marché est considéré en range — contexte défavorable pour un
système suiveur de tendance.

### 3.4 Le score probabiliste continu (v4–v5)

À partir de la v4, le système abandonne les filtres binaires au profit d'un
score probabiliste continu :

```
P(setup) = [w_ADX · s_ADX + w_H1 · s_H1 + w_vol · s_vol + w_CI · s_CI] / Σwᵢ
```

Chaque composante `sᵢ ∈ [0,1]` est une fonction continue de l'indicateur
correspondant. Ce score est une **espérance de qualité du setup** pondérée
par des coefficients empiriques. Un trade n'est ouvert que si
`P(setup) ≥ P_min`.

### 3.5 Le critère de Kelly fractionnel (v4–v5)

La taille de position optimale selon le critère de Kelly est :

```
f* = (b·p − q) / b
```

où `p` est la probabilité de gain estimée, `q = 1−p`, et `b = gain_moyen /
perte_moyenne` est le ratio de gain. Dans le projet, une fraction de 25%
de Kelly est appliquée (Kelly fractionnel) pour réduire la variance :

```
f_appliqué = 0.25 × f*
```

À partir de la v5, les paramètres `p` et `b` sont calculés dynamiquement
sur les 30 derniers trades, via un buffer circulaire mis à jour à chaque
fermeture de position. Le critère de Kelly devient ainsi un estimateur
adaptatif, recalibré en continu par les données récentes.

---

## 4. Liens avec le programme universitaire L1–L2

Le développement de ce projet a mobilisé directement plusieurs des concepts
enseignés en L1 et L2 Mathématiques à l'Université de Douala.

### MAT111 / MAT112 — Algèbre 1 et Algèbre linéaire

La WMA est une **combinaison linéaire convexe** d'observations. Les propriétés
de linéarité, de décomposition en base pondérée et d'application linéaire de
ℝⁿ dans ℝ sont implicitement mobilisées à chaque calcul de HMA. La construction
de la série brute `Raw(k) = 2·WMA(n/2) − WMA(n)` est une opération dans un
espace vectoriel de dimension finie.

Les formes bilinéaires et hermitiennes (MAT214) trouveront leur prolongement
naturel dans la modélisation des covariances entre actifs financiers.

### MAT121 / MAT122 — Analyse 1 et 2 (Calcul différentiel)

La pente de la HMA `Slope(t) = HMA(t) − HMA(t−1)` est une **dérivée discrète
de premier ordre**. La détection d'un maximum ou d'un minimum local de la HMA
Trend correspond à l'annulation de cette dérivée discrète — principe central
en analyse réelle.

Le filtre ATR exploite des **moyennes glissantes sur fenêtre bornée**, relevant
du calcul intégral discret. Les multiplicateurs adaptatifs en v4–v5 introduisent
une dépendance fonctionnelle continue entre la taille du stop-loss et l'ADX —
une fonction réelle de variable réelle dérivable par morceaux.

### MAT132 — Calcul intégral et équations différentielles ordinaires

Le lissage exponentiel et les moyennes mobiles sont des approximations
discrètes de convolutions continues `f * g`. La convergence de la moyenne
mobile glissante vers une intégrale de Riemann sur fenêtre bornée est un
résultat direct de l'analyse de Riemann, appliqué à des processus discrets.

### MAT142 / MAT243 — Probabilités et Statistiques

C'est ici que le lien est le plus direct.

Le filtrage des marchés par l'ATR et l'ADX correspond à une **estimation de
la distribution conditionnelle** des rendements. La volatilité ATR est une
estimateur de l'**écart-type conditionnel** du processus. Le score probabiliste
du setup est une tentative de modéliser `P(victoire | contexte de marché)` —
une probabilité conditionnelle au sens de Bayes.

Le critère de Kelly est un résultat de la **théorie de l'information** (Shannon)
appliqué à l'optimisation du logarithme de la richesse espérée. Sa dérivation
formelle utilise le calcul des variations et l'espérance mathématique.

### MAT223 / MAT233 — Analyse 3 et Calcul différentiel sur Rⁿ

Les notions d'**espaces métriques** (MAT223 — Analyse 3) interviennent dans
la compréhension des propriétés de convergence des estimateurs glissants.
La question "la HMA(t) converge-t-elle vers quelque chose quand n → ∞ ?" est
une question d'analyse dans un espace métrique de fonctions.

Le **calcul différentiel sur Rⁿ** (MAT233) est mobilisé dès lors qu'on
cherche à optimiser simultanément plusieurs paramètres du système (périodes
HMA, multiplicateurs ATR, seuil de probabilité) — problème de minimisation
d'une fonction de perte sur Rⁿ.

---

## 5. Architecture du système — cinq couches de décision

```
┌──────────────────────────────────────────────────────────────┐
│  COUCHE 1 — Détection de régime de marché                    │
│  ADX · Choppiness Index · Volatilité ATR encadrée            │
│  → Répond à la question : "Est-ce un marché en tendance ?"   │
├──────────────────────────────────────────────────────────────┤
│  COUCHE 2 — Confirmation de tendance multi-timeframe         │
│  Croisement HMA Fast/Slow (M15) · Pente HMA Trend (M15)      │
│  Alignement directionnel HMA H1                              │
│  → "La tendance est-elle alignée sur plusieurs horizons ?"   │
├──────────────────────────────────────────────────────────────┤
│  COUCHE 3 — Filtrage de volatilité et de spread              │
│  Ratio ATR courant / ATR moyen · Spread adaptatif par session│
│  → "Les conditions d'exécution sont-elles acceptables ?"     │
├──────────────────────────────────────────────────────────────┤
│  COUCHE 4 — Score probabiliste et seuil d'entrée             │
│  P(setup) = combinaison pondérée des 4 composantes           │
│  → "La probabilité de succès est-elle suffisante ?"          │
├──────────────────────────────────────────────────────────────┤
│  COUCHE 5 — Allocation du risque et exécution                │
│  Kelly fractionnel adaptatif · SL/TP adaptatifs selon ADX    │
│  Double ordre TP partiel + Trailing · Circuit-breaker equity  │
│  → "Combien risquer, et comment gérer la position ?"         │
└──────────────────────────────────────────────────────────────┘
```

Un trade n'est ouvert que lorsque les cinq couches retournent simultanément
des conditions valides. Chaque couche est un filtre indépendant conçu pour
réduire l'exposition aux configurations de marché défavorables.

---

## 6. Historique des versions — cycle de recherche itératif

La méthodologie centrale du projet est la suivante : **chaque version est
précédée d'une critique formelle complète de la version précédente.** Les
failles sont identifiées, documentées, puis corrigées. Aucune nouvelle
implémentation ne commence avant que le diagnostic soit complet.

---

### Version 1 — Fondation : signal pur, sans protection

**Concepts implémentés**
- WMA et HMA construites manuellement en MQL5
- Croisement HMA Fast / HMA Slow avec filtre de tendance HMA Trend
- Filtre de volatilité ATR binaire (`ATR₀ > ATR_MA`)
- Sizing fractionnel du capital fixe (1% par trade)
- Stop & Reverse immédiat

**Signaux** :
```
Long  : HMA_Fast(t−1) ≤ HMA_Slow(t−1)  ET  HMA_Fast(t) > HMA_Slow(t)
        ET  Close(t) > HMA_Trend(t)
Short : symétrique
```

**Failles identifiées après révision**
- Filtre ATR binaire sans plafond : entre en marché lors de pics de volatilité
  extrêmes (ouvertures asiatiques, news)
- Pas de filtre de régime directionnel (ADX manquant)
- Pas de confirmation multi-bougie : sensible au repainting et aux faux croisements
- Pas de protection contre les séries de pertes
- Stop & Reverse immédiat sans délai de confirmation
- `ORDER_FILLING_FOK` incompatible avec de nombreux brokers réels

---

### Version 2 — Robustesse : régime, filtres, money management

**Nouvelles fonctionnalités**

*Filtre de régime ADX* : le trading n'est autorisé que si `ADX > 20`.
Formellement, l'ADX mesure `E[|DI+ − DI−|] / E[DI+ + DI−]` lissé — une
mesure normalisée de la directionnalité du mouvement.

*Volatilité encadrée* : remplacement du filtre binaire par une fourchette :
```
ATR_MA × Mult_min  ≤  ATR₀  ≤  ATR_MA × Mult_max
```

*Confirmation multi-timeframe H1* : un filtre directionnel sur H1 est ajouté.
La HMA H1 et sa pente doivent être alignées avec le signal M15.

*Money management* : introduction d'un drawdown maximum sur balance initiale
et d'un circuit-breaker sur série de pertes (`lossStreak`).

*Calcul de lot fiabilisé* : utilisation de `SYMBOL_TRADE_TICK_VALUE` et
`SYMBOL_TRADE_TICK_SIZE` pour un sizing précis multi-symboles.

*Anti-overtrading* : délai entre la fermeture d'une position et l'entrée en
sens contraire.

*Filtre horaire et spread adaptatif* : spread toléré différencié selon la
liquidité de session.

---

### Version 3 — Structure de marché : niveaux Support/Résistance

**Nouvelles fonctionnalités**

*Détection structurelle des Swing Highs et Swing Lows* : le système identifie
les derniers pivots significatifs sur une fenêtre de `Lookback` bougies.
Un trade Long n'est pas pris si le prix est trop proche d'une résistance
structurelle (Swing High récent).

*Filtre Choppiness Index* : le CI mesure si le marché est en tendance (`CI < 38.2`)
ou en range (`CI > 61.8`). Sa formule est :
```
CI = 100 · log₁₀(Σ ATR / (High_max − Low_min)) / log₁₀(n)
```
Cette expression est issue de la théorie de la dimension fractale de Mandelbrot
appliquée aux marchés financiers.

*Double Take Profit partiel* : l'ordre est scindé en deux moitiés — TP1 à
`ATR × 2.0` (50% de la position) et TP2 à `ATR × 3.5` avec trailing stop
adaptatif sur la seconde moitié.

---

### Version 4 — Score probabiliste et Kelly adaptatif

**Nouvelles fonctionnalités**

*Score probabiliste continu* : remplacement du scoring binaire (0/1/2/3) par
un estimateur continu `P(setup) ∈ [0,1]`. Chaque composante contribue
graduellement selon sa valeur, pondérée par un coefficient empirique.

*Kelly fractionnel* : introduction du critère de Kelly pour le sizing.
La fraction de 25% est choisie pour maintenir la variance du portefeuille
à un niveau acceptable tout en maximisant la croissance géométrique.

*Stop-loss adaptatif selon ADX* : le multiplicateur ATR du SL est une
fonction continue de l'ADX, interpolée linéairement entre trois régimes.

*Circuit-breaker sur equity peak* : le drawdown est mesuré sur le pic
d'equity flottant (pas la balance initiale).

*Cache HMA* : toutes les valeurs HMA sont précalculées une fois par bougie
via `RefreshHMACache()`, évitant les recalculs redondants de WMA.

---

### Version 5 — Corrections formelles et Kelly glissant

**Corrections de bugs documentés**

| Bug identifié | Nature | Correction |
|---|---|---|
| `barsSinceEntry` jamais incrémenté | Logique | Compteur à incrémentation correcte |
| Filtre news bloquait mauvaise plage horaire | Logique | N min avant/après heure clé |
| Slopes HMA recalculés hors cache | Performance | Différences directes sur valeurs cachées |
| `lotHalf < lotMin` doublait le risque | Risque | Annulation si `lotFull < 2 × lotMin` |
| `equityPeak` mis à jour en deux endroits | Cohérence | Point unique dans `OnTick` |
| Filtres durs ADX/CI en doublon avec score | Architecture | Filtres durs supprimés |

**Kelly glissant** : les paramètres `p` et `b` du critère de Kelly sont
calculés sur les 30 derniers trades réels via un buffer circulaire,
remplaçant définitivement les constantes statiques.

---

## 7. Sur le rôle de Claude AI

Ce projet a été développé en collaboration active avec **Claude AI (Anthropic)**,
utilisé tout au long du travail comme assistant de recherche et de développement
structuré. Cette collaboration mérite une description précise.

### Ce que Claude AI a apporté

**Conception architecturale** — proposition de structures modulaires en couches
de décision, identification des redondances, suggestions de refactorisation
entre chaque version.

**Revue critique structurée** — à chaque transition de version, une critique
complète a été demandée et obtenue : bugs logiques, faiblesses conceptuelles,
défauts de gestion du risque et inefficacités ont été systématiquement
identifiés avant toute nouvelle implémentation. Cette discipline d'itération
est au cœur de la méthodologie du projet.

**Explication conceptuelle** — clarification des fondements mathématiques
des concepts utilisés (critère de Kelly, Choppiness Index, normalisation ATR,
scoring probabiliste, dérivée discrète de la HMA) et de leurs limites
théoriques.

**Évaluation honnête** — lorsqu'interrogé sur les performances attendues,
Claude a systématiquement fourni des estimations calibrées et sobres, ancrées
dans un raisonnement mathématique, jamais dans des projections optimistes.

### Ce que cette collaboration a révélé

L'expérience a mis en évidence une contrainte fondamentale et instructive :
**l'assistance par IA amplifie les connaissances existantes, mais ne peut pas
se substituer aux fondements manquants.**

Lorsque la base mathématique d'un concept était partiellement maîtrisée,
Claude pouvait l'étendre, le formaliser et l'implémenter efficacement.
Lorsque le fondement était absent, la collaboration produisait des solutions
structurellement correctes mais mathématiquement superficielles : le code
compilait, mais le modèle sous-jacent n'était pas statistiquement validé,
les paramètres étaient heuristiques, et l'interprétation probabiliste
revendiquée était approximative.

> **Claude AI est un levier de recherche puissant pour quelqu'un disposant
> de fondements mathématiques solides. Sans ces fondements, c'est une machine
> d'approximation sophistiquée.**

Cette conviction, construite par l'expérience, est l'une des raisons
principales motivant la poursuite d'études avancées en mathématiques
appliquées et ingénierie financière.

---

## 8. Lacunes identifiées — ce que la formation apporterait

Le développement de ce projet a permis d'identifier avec précision les
frontières de ce qui peut être construit sans formation théorique rigoureuse.
Ces lacunes ne sont pas abstraites : elles ont une localisation exacte dans
le code et une conséquence directe sur la robustesse du système.

### 8.1 Calibration statistique du score probabiliste

Les poids `w_ADX = 0.35`, `w_H1 = 0.30`, `w_vol = 0.20`, `w_CI = 0.15`
ont été fixés par raisonnement heuristique. Une calibration rigoureuse
supposerait une **régression logistique** sur un jeu de données labellisé
(caractéristiques du setup → victoire/défaite) :

```
P(Y=1 | X) = σ(β₀ + β₁·ADX + β₂·slopeH1 + β₃·volRatio + β₄·CI)
```

où `σ` est la fonction sigmoïde. Cette procédure requiert la maîtrise de
l'apprentissage statistique, de la régression logistique et de la
validation croisée temporelle.

### 8.2 Validation walk-forward

Le système n'a pas été testé selon une procédure walk-forward : optimisation
des paramètres sur une période in-sample, puis évaluation sur une période
out-of-sample glissante. Sans cette validation, le risque de surapprentissage
(**overfitting**) n'est pas contrôlé — les paramètres pourraient être
parfaitement adaptés à des données passées sans généraliser.

### 8.3 Analyse Monte Carlo du drawdown

La robustesse des estimations de drawdown n'a pas été évaluée par simulation.
Une analyse Monte Carlo supposerait de générer des milliers de trajectoires
simulées à partir de la distribution empirique des rendements, et d'analyser
la distribution des drawdowns maximaux. Cela requiert la maîtrise de la
simulation stochastique et de l'analyse distributionnelle.

### 8.4 Modélisation de la volatilité stochastique

L'ATR utilisé dans le système est un estimateur naïf de la volatilité réalisée.
Une modélisation rigoureuse de la dynamique de la volatilité (modèle GARCH,
volatilité stochastique de Heston, processus d'Ornstein-Uhlenbeck) requiert
le calcul stochastique, les processus d'Itô et la théorie des équations
différentielles stochastiques.

### 8.5 Optimisation multi-paramètres

La sélection des paramètres (périodes HMA, multiplicateurs ATR, seuil de
probabilité, fraction Kelly) est manuelle. Une optimisation systématique
dans un espace de paramètres continu supposerait des méthodes de descente
de gradient, d'optimisation bayésienne, ou de recherche par grille avec
contrôle statistique du biais — thèmes relevant de l'optimisation et de
l'apprentissage statistique.

### 8.6 Détection de régime par modèles probabilistes

La détection de régime (tendance vs range) est actuellement réalisée par
des seuils fixes sur ADX et Choppiness Index. Une approche rigoureuse
utiliserait des **modèles de Markov cachés (HMM)** : l'état du marché
(tendance, range, retournement) est une variable latente, et les
observations (prix, volumes) en sont les réalisations conditionnelles.
Cette approche requiert les modèles graphiques probabilistes et l'algorithme
de Baum-Welch.

### Tableau de synthèse

| Lacune | Domaine théorique requis | Formation concernée |
|---|---|---|
| Calibration des poids du score | Régression logistique, apprentissage statistique | L3 / M1 Statistiques |
| Validation walk-forward | Validation croisée temporelle, biais-variance | M1 Machine Learning |
| Robustesse Monte Carlo | Simulation stochastique, loi des grands nombres | L3 Probabilités |
| Modèles de volatilité | Calcul stochastique, processus d'Itô | M1 Finance mathématique |
| Optimisation multi-paramètres | Optimisation convexe, méthodes gradient | L3 / M1 Optimisation |
| Détection de régime HMM | Modèles graphiques, algorithme EM | M1 Statistiques avancées |
| Kelly dynamique bayésien | Inférence bayésienne, estimation MAP | M1 Probabilités avancées |

---

## 9. Axes de recherche futurs

Les extensions suivantes sont identifiées comme étapes naturelles, chacune
nécessitant des fondements théoriques non encore acquis :

- **Validation walk-forward automatisée** — optimisation in-sample / évaluation
  out-of-sample sur fenêtre glissante
- **Tests Monte Carlo** — robustesse du drawdown maximal sur distributions
  de trajectoires simulées
- **Régression logistique pour la calibration du score** — remplacement des
  poids heuristiques par des coefficients estimés sur données
- **Modèle GARCH pour la volatilité** — remplacement de l'ATR par un modèle
  de volatilité conditionnelle
- **Modèles de Markov cachés pour la détection de régime** — état de tendance
  comme variable latente
- **Optimisation bayésienne des hyperparamètres** — exploration efficace de
  l'espace de paramètres
- **Extension multi-instruments** — diversification et gestion de portefeuille
  au sens de Markowitz

---

## 10. Technologies

| Technologie | Rôle |
|---|---|
| **MQL5** | Langage de programmation Expert Advisor (MetaTrader 5) |
| **MetaTrader 5** | Environnement de backtesting et d'exécution |
| **Claude AI (Anthropic)** | Assistant de recherche et de développement structuré |
| **Mathématiques L1–L2** | Algèbre linéaire, analyse réelle, probabilités, calcul différentiel |
| **Finance quantitative** | Critère de Kelly, ATR, ADX, HMA, Choppiness Index |

---

## 11. Structure du dépôt

```
hma-quant-research/
├── HMA_EA.mq5            # v1 — Signal pur, fondation
├── HMA_EA_v2.mq5         # v2 — Régime, filtres, money management
├── HMA_EA_v3.mq5         # v3 — Structure de marché, TP partiel
├── HMA_EA_v4.mq5         # v4 — Score probabiliste, Kelly adaptatif
├── HMA_EA_v5.mq5         # v5 — Corrections formelles, Kelly glissant
└── README.md             # Ce document
```

---

## 12. Note finale

Ce dépôt documente un processus de recherche et d'apprentissage personnel,
conduit de manière autonome avec l'intelligence artificielle comme partenaire
de réflexion structuré.

Le projet a été techniquement instructif. Plus important encore, il a été
**intellectuellement clarificateur** : il a identifié avec précision les
connaissances mathématiques manquantes et les domaines théoriques où une
formation formelle aurait le plus grand effet de levier.

Ce n'est pas un produit fini. C'est la démonstration d'une disposition à
la recherche — la capacité à identifier des problèmes, à itérer de manière
critique, à utiliser les outils disponibles avec rigueur, et à reconnaître
la frontière entre ce qui peut être approximé et ce qui doit être compris.

L'objectif de poursuivre des études avancées en mathématiques appliquées et
ingénierie financière est précisément de **reculer cette frontière**.

---

*Recherche conduite de manière indépendante — Douala, Cameroun, 2024–2025.*
*Assistance IA : Claude AI (Anthropic) — collaborateur de recherche et de
développement tout au long du projet.*

*Kouemo Nzeulong Darel — Étudiant en L2 Mathématiques, Université de Douala.*
