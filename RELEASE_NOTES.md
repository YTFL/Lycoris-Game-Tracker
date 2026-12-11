# Lycoris Version 1.1.1 Release Notes

**Release Date:** December 11, 2026  
**Milestone:** v1.1.1 Rankings & Search Refinement Release  
**License:** GNU Affero General Public License v3.0 (AGPL-3.0)  

---

## Overview

Lycoris **v1.1.1** is a targeted patch release upgrading the game rankings engine from sequential Elo to an order-independent **Regularized Bradley-Terry** model with **Swiss matchmaking**, and hiding already-added games and DLCs from search and DLC suggestion results by default.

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
