# Lycoris Version 1.1.1 Release Notes

**Release Date:** December 11, 2026  
**Milestone:** v1.1.1 Rankings & Search Refinement Release  
**License:** GNU Affero General Public License v3.0 (AGPL-3.0)  

---

## Overview

Lycoris **v1.1.1** is a targeted patch release upgrading the game rankings engine from sequential Elo to an order-independent **Regularized Bradley-Terry** model with **Swiss matchmaking**, hiding already-added games and DLCs from search and DLC suggestion results by default, and adding **Total Avg Cost / Hour** and **Paid Only Cost / Hour** metrics to the Analytics Overview tab.

---

## What's Changed in v1.1.1

### 1. Regularized Bradley-Terry Rankings & Swiss Matchmaking
- **Order-Independent Global Solver**:
  - Replaced sequential Elo updates in `RankingsNotifier` with a synchronous (Jacobi) Regularized Bradley-Terry solver that recomputes all ratings globally from `comparisonHistory`, ensuring final rankings do not depend on comparison order.
  - Uses personal star-rating seeding (`_seedElo`) as the regularization prior and pairs games via Swiss matchmaking.
- **Expanded Ranking Algorithm Tests**:
  - Added and updated unit tests in `test/unit/rankings_algorithm_test.dart` covering solver convergence, order-independence, and matchmaking.

---

### 2. Cleaner Search & DLC Suggestions
- **Hide In-Library Games by Default**:
  - `GameSearchScreen` now enables the **Hide games already in library** filter by default so search results focus on games not yet in your collection.
- **Filter Already-Added DLCs**:
  - `AddDlcDialog` now filters out DLCs whose title already exists in the game's `additionalExpenses` (case-insensitive, trimmed), preventing duplicate DLC suggestions.

---

### 3. Analytics Overview Cost/Hour Metrics
- **Total Avg Cost / Hour**:
  - Added a **Total Avg Cost / Hour** metric tile to the Analytics **Overview** tab (`Quick Health & Balance`) that divides your overall total spend (including unplayed backlog games) by total playtime hours.
- **Paid Only Cost / Hour**:
  - Added a **Paid Only Cost / Hour** metric tile that excludes free played games (`totalSpent == 0`), while still counting games whose base price was free if you spent money on DLCs or additional expenses.
