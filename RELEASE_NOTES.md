# Lycoris Version 1.1.2 Release Notes

**Release Date:** December 26, 2026  
**Milestone:** v1.1.2 LycorisNet Recommendation Engine Release  
**License:** GNU Affero General Public License v3.0 (AGPL-3.0)  

---

## Overview

Lycoris **v1.1.2** introduces **LycorisNet**, a generalized, offline-first, continuously self-improving backlog recommendation engine that learns directly from your ratings, playtime, Bradley-Terry rankings, 9-dimension rating breakdowns, and extended IGDB metadata—with zero hardcoded taste biases.

---

## What's Changed in v1.1.2

### 1. LycorisNet Recommendation Engine
- **Two-Headed Heart & Clock Model**:
  - Predicts both expected enjoyment (`1.0–10.0`, displayed in `0.5`-star steps with uncertainty band `±σ`) and estimated playtime (`~Xh` mapped to Lycoris playtime buckets).
- **Generalized, Self-Improving Architecture**:
  - Starts from neutral priors and adapts to *your* library across 6 automated feature groups (Perspective & Era, Gameplay & Modes, Theme & Atmosphere, Critical & Story Craft, Series & Studio, Value & Library Fit).
  - Scales model complexity automatically as your library grows (Stages `0 → 3`), from cold-start consensus priors to pooled groups, personalized linear weights, and learned pairwise group synergies (`N ≥ 25`).
  - Uses closed-form **Weighted Ridge regression** (pure Dart Cholesky solver) with analytical **Hat-matrix LOO-CV** to auto-tune regularization `λ`, plus rank weighting from your Regularized Bradley-Terry Elo order and gentle recency decay.
- **Out-of-Sample Self-Evaluation**:
  - Freezes pre-play predictions when games move from `Backlog` to `Playing` and grades them against your actual rating and playtime once completed, mastered, or abandoned.

---

### 2. Top 3 Backlog Picks & Feedback Controls
- **Live Top 3 Queue**:
  - The **Backlog & Pipeline** tab now highlights your **`#1 PICK`** hero card alongside **`#2 PICK`** and **`#3 PICK`** cards directly below.
- **Actionable Controls**:
  - Pin or unpin your `#1 PICK`, jump straight into **Start Playing Next** (freezing the prediction), **Snooze** a game for 14 days without skewing taste weights, or tap **Less Like This** to nudge similar tags down.
- **LycorisNet Insights Sheet**:
  - Inspect self-improvement metrics (`LOO MAE`, `Within ±0.5`, `Ridge λ`, `Spearman` rank correlation, and pre-play `MAE`), view your learned positive drivers and soft aversions, review the out-of-sample gradebook, manage an optional **Exclude Tags** list (empty by default), or reset the learned model.

---

### 3. Richer Signals & Full Sync Support
- **Extended IGDB Metadata**:
  - Expanded IGDB queries and added batched metadata fetching (50 IDs per request, cached 90 days via Cloudflare KV) for themes, perspectives, game modes, curated keywords, studios, collections, and critic/community ratings.
- **Persisted 9-Dimension Ratings**:
  - Individual scores from **Help Me Rate** are now saved locally and fed into LycorisNet alongside the rounded star rating.
- **Backup & Google Drive Sync**:
  - Added an additive `lycoris_net` Hive box included in Google Drive and offline JSON backups with Last-Write-Wins merging.

---

### 4. Toast Notification Fixes
- **Improved Contrast**:
  - Fixed unreadable white text on the **"Game added"** (as well as currency update and validation error) toast notifications by applying proper high-contrast `onPrimary` / `onError` foreground colors.
- **Better Placement with Floating Add Game Button**:
  - Toast notifications now appear directly above the bottom navigation bar and smoothly push the floating **Add Game** button upward when displayed.
