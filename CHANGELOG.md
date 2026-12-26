# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [1.1.2] - 2026-12-26

### Added
- **LycorisNet Recommendation Engine (`v3.0`)**:
  - Replaced the flat sparse recommender with a generalized, offline-first, two-headed **Weighted Ridge** model (`LycorisNetEngine`) using pure-Dart Cholesky solving and analytical Hat-matrix LOO-CV regularization auto-tuning.
  - Added automated 6-group feature extraction (`LycorisNetFeatureExtractor`) across perspective/era, gameplay/modes, theme/atmosphere, critical/story craft, series/studio lineage, and value/context—with zero hardcoded single-user gates.
  - Added progressive complexity staging (`Stage 0 → 3`) that unlocks learned pairwise group synergies at `N ≥ 25`, plus decoupled log-hours playtime prediction (Clock Head) and exact predictive variance (`±σ`).
  - Integrated Regularized Bradley-Terry Elo rank weighting (`[1.50 .. 0.50]`), gentle recency decay, soft abandoned pseudo-labels, and frozen pre-play predictions for out-of-sample grading.
- **Top 3 Backlog Picks UI & LycorisNet Insights**:
  - Upgraded the **Backlog & Pipeline** tab to display your `#1 PICK` hero card (with pin, insights, snooze, and less-like-this actions) plus `#2 PICK` and `#3 PICK` cards.
  - Added `LycorisNetInsightsSheet` showing validation metrics, learned positive/negative taste drivers, out-of-sample gradebook, optional user-editable **Exclude Tags** list (empty by default), and model reset.
- **Extended IGDB Metadata, 9-Dim Rating Persistence & Sync**:
  - Expanded `IGDBService` APICalypse queries and added batched `fetchExtendedMetadataByIds` (50 IDs/request, 90-day Cloudflare KV cached) for themes, perspectives, game modes, keywords, studios, collections, and consensus ratings.
  - Added optional `onDimensionsSaved` callback on `HelpMeRateSheet` and wired it into `PreRankRatingSheet`, `GameIntakeScreen`, and `DossierScreen`.
  - Added additive `lycoris_net` Hive JSON box (`LycorisNetRepository`) with Last-Write-Wins export/merge integrated into `DriveSyncService`, `OfflineBackupService`, `BackupCoordinator`, and `SettingsNotifier`.
- **Unit & Integration Tests**:
  - Added `test/unit/lycoris_net_test.dart` covering linear algebra accuracy, cold start, multi-archetype generalization, avoid list filtering, Stage 3 speed/Clock Head, sync roundtrip, and out-of-sample grading.

### Fixed
- **Toast Notification Contrast & Positioning**:
  - Fixed unreadable white text on primary/error-colored `SnackBar` notifications (`Added ... to Library!`, currency update, and manual game validation errors) by using `colorScheme.onPrimary` / `colorScheme.onError` for proper contrast.
  - Switched global `snackBarTheme` behavior to `SnackBarBehavior.fixed` so toast notifications dock directly above the bottom navigation bar and smoothly push the floating **Add Game** button up above the toast instead of appearing above it.

## [1.1.1] - 2026-12-11

### Added
- **Additional Analytics Overview Cost/Hour Metrics**:
  - Added **Total Avg Cost / Hour** (`totalAverageCostPerHour`) in `AnalyticsEngine` and `OverviewTab`, dividing total overall spend (`totalInvested`, including unplayed games) by total hours played.
  - Added **Paid Only Cost / Hour** (`paidOnlyCostPerHour`) in `AnalyticsEngine` and `OverviewTab`, excluding free played games (`totalSpent <= 0`) while still counting free base games with paid DLC/additional expenses (`totalSpent > 0`).
  - Added unit tests in `test/unit/analytics_engine_test.dart` covering both new metrics.

### Changed
- **Regularized Bradley-Terry Rankings & Swiss Matchmaking**:
  - Replaced sequential Elo updates in `RankingsNotifier` with a synchronous (Jacobi) Regularized Bradley-Terry solver (`_recomputeRatings`) that recomputes all ratings globally from `comparisonHistory` so rankings are 100% order-independent.
  - Preserved personal-rating seeding (`_seedElo`) as the regularization prior and paired it with Swiss matchmaking for balanced comparisons.
  - Expanded unit test coverage in `test/unit/rankings_algorithm_test.dart` for order-independence, convergence, and matchmaking behavior.
- **Hide Already-Added Games & DLCs by Default**:
  - Enabled **Hide games already in library** (`_hideInLibrary = true`) by default on `GameSearchScreen`.
  - Filtered out already-added DLCs (case-insensitive trimmed title match against `additionalExpenses`) from IGDB DLC suggestions in `AddDlcDialog`.

## [1.1.0] - 2026-11-25

### Added
- **Customizable Home Tabs & Reordering**:
  - Ability to reorder library tabs in any sequence with interactive drag-and-drop using `ReorderableListView`.
  - Mix and match default status tabs and custom user categories freely.
  - Ability to toggle visibility to hide or show main status tabs (`All`, `Playing`, `Backlog`, `Completed`, `Mastered`, `Abandoned`, `Wishlist`). Built-in tabs cannot be permanently deleted, only hidden, with a safeguard requiring at least one tab to remain visible at all times.
  - Ability to create, rename, and delete custom user category tabs (e.g., *Favorites*, *Co-op*, *Speedrun*).
  - Quick "Reset to Defaults" option to restore standard tab order and visibility while retaining custom categories and their assignments.
- **Dedicated Settings Page for Tab & Category Management**:
  - Added a dedicated "Customize Tabs & Categories" management screen accessible from the Settings page.
- **Dedicated Category Assignment in Game Screens**:
  - Added a separate, dedicated "Categories" multi-chip selector on the Game Dossier screen, Edit Game modal, Game Intake screen, and Manual Game modal instead of overloading the status dropdown.
  - Deleting a custom category automatically cleans up the category reference across all games in the library.
- **Permanent Local Cover Artwork Storage**:
  - Stored game cover artworks permanently in local app storage for reliable offline display.
- **Bi-Directional Library Sorting**:
  - Added up/down arrow indicators next to each option in the library sort menu (`Updated Date`, `Playtime (Hours)`, `ROI (Cost/Hr)`, `Rating`, `Spend`, `Title`).
  - Clicking a sort option once sorts in ascending (up arrow) order; clicking the currently active option again toggles to descending (down arrow) order.
- **Analytics Dashboard Redesign (Tabbed Intelligence Engine)**:
  - Overhauled analytics into a modular 4-tab sliding pill interface (`Playtime & Habits`, `Rating & Joy`, `Backlog & Pipeline`, `Superlatives`).
  - **Playtime & Habits**: Added median vs. average playtime with outlier distortion indicator, 5-tier campaign commitment buckets (<5h, 5–20h, 20–50h, 50–100h, 100+h), and genre playtime & satisfaction alignment.
  - **Rating & Joy**: Implemented *The Golden Quadrant* using a dynamic median-adaptive mathematical model (*Timeless Masterpieces*, *Sweet & Short Gems*, *Time Traps*, *Early Drops*) and a Joy-Per-Dollar (Happiness ROI) leaderboard. All items link directly to game dossiers.
  - **Backlog & Pipeline**: Added status lifecycle funnel (`Backlog` ➔ `Playing` ➔ `Completed` ➔ `Mastered`), Abandoned Hours & Sunk Capital Tax, and a "Play Next" backlog quick-win recommender.
  - **Superlatives & Accolades**: Created the Personal Gaming Hall of Fame with tappable award cards (*The Infinite Value*, *The Black Hole*, *The Money Pit*, *The Golden Freebie*, *The Masterpiece*, *The DLC Collector*).
- **IGDB Official DLC & Expansion Integration**:
  - Added `fetchGameDlcs` in `IGDBService` querying official DLCs and expansions (`parent_game = igdbId` with fallback to parent entity arrays).
  - Built `AddDlcDialog` on the Game Dossier screen featuring an official DLC suggestion carousel with category tags (*Expansion*, *DLC / Addon*, *Season Pass*), release dates, cover art, one-tap title autofill, and instant search filtering.
- **Base Game Search Filtering**:
  - Filtered out DLCs, updates, packs, and child/edition entries (`parent_game = null & version_parent = null`) by default in `IGDBService.searchGames` so original base games are always discoverable even for titles with many add-ons.
  - Added compact icon-only filter buttons directly next to the `SearchBar` on `GameSearchScreen` to toggle **Base games only** (enabled by default) and **Hide games already in library** (filtering by `igdbId`), with separate cache namespaces for filtered and unfiltered queries.
- **Game Rankings Enhancements**:
  - **Share Rankings**: Added a Share action to the Rankings `AppBar` that captures the full rankings page (Top 5 showcase and all remaining ranked games) as a high-resolution PNG image and opens the native share sheet.
  - Displayed playtime (`TimeNormalizer.format`) and user personal star rating in the Top 5 podium slots (#1–#3) and sub-tier cards (#4–#5).
  - Displayed personal star ratings on list tiles across all remaining ranks (#6+).
  - Introduced `PreRankRatingSheet`: a mandatory pre-ranking rating flow that prompts users to rate any unrated completed games before comparison sessions begin, establishing an accurate baseline.
  - Implemented dynamic initial Elo seeding based on user personal rating: $\text{initialElo} = 800.0 + (\text{personalRating} \times 80.0)$.
  - Accelerated K-factor calibration ($K=64 \rightarrow 48 \rightarrow 32 \rightarrow 20$) for rapid ladder placement of newly added games.
- Global `snackBarTheme` in `main.dart` enforcing floating, rounded dark slate notification capsules across the app.

### Changed
- **Rankings Calibration & Matchmaking**:
  - Fixed premature session termination where "Rank New Games" abruptly cut off after 3 comparisons regardless of the planned total.
  - Removed artificial 400-point Elo distance restriction for uncalibrated games, allowing newcomers to challenge higher or lower tiers.
  - Anchored new game matchmaking against established, calibrated library games instead of clustering uncalibrated titles against each other.
  - Added dampening to rating losses on calibrated games when facing uncalibrated newcomers to protect established leaderboard integrity.
  - Retained uncalibrated games in `newUnrankedGames` until completing at least 3 comparisons so the ranking prompt is never lost on early exit.
- **Anti-Bias & Anti-Manipulation Updates**:
  - In "Help Me Choose": Removed `<game> takes the lead` and `Evenly matched` ticker text, and updated the action button to simply `"Continue"`.
  - In "Help Me Rate": Removed the live numerical average rating ticker from the top card (replaced with rated dimensions count) and removed the score from the `"Apply Rating"` button to prevent artificial score manipulation.
- Minimized Cloudflare proxy connection status message to `"Proxy operational"` and replaced the green alert container with the Spider Lily Crimson / dark slate theme.
- Standardized all toast notifications (SnackBars) in Settings to floating capsules, eliminating raw green (`LycorisColors.success`), blue (`info`), amber (`warning`), and solid red (`error`) blocks.
- Updated developer API credential lock icon and update button highlight from rogue green (`#10B981`) to `colorScheme.primary`.

### Removed
- Removed the `"CONVERSION BENCHMARK (BASE: 1 USD)"` matrix box from the Settings Display Currency & FX Rates card.
- Removed the `"Offline-first gaming library & investment ROI tracker"` footer subtitle from the Settings screen.

---

## [1.0.0] - 2026-10-24

### Added
- **Dual Display Modes**:
  - The Shelf: visual 3:4 aspect ratio game box art grid with dynamic gradient vignettes and storefront brand badges.
  - The List: high-density tabular view displaying storefront, logged hours, itemized expenditure, rating, and real-time $/hr rate.
- **Financial ROI Engine**:
  - Continuous cost-per-hour calculation (`Total Investment ÷ Total Hours`).
  - Clean `$X.XX/hr` rate headers surfaced next to game titles.
  - Backlog capital valuation calculating total unplayed currency investment.
- **Itemized Expenses & DLC Tracking**:
  - Multi-storefront composite ownership keys (`${igdbId}_${storefront}`) for independent tracking of multi-platform copies.
  - Granular expense logging for expansions, season passes, cosmetics, and microtransactions.
  - Dynamic total investment and $/hr recalculation upon expense modification.
- **Normalizers**:
  - 3-Mode Playtime Normalizer supporting Hours+Minutes (e.g., `14h 30m`), Decimal Hours (e.g., `14.5 hrs`), and Pure Minutes (e.g., `870 mins`) with zero precision loss.
  - Multi-Currency Normalizer supporting purchases in native currencies (USD, EUR, GBP, INR, JPY, CAD, AUD, etc.) with automatic normalization into Primary Display Currency.
- **Rankings & Decision Engine**:
  - Canonical cross-platform game aggregation to eliminate duplicate storefront entries during ranking.
  - Head-to-Head pairwise comparison tournament (*Game A vs. Game B*) generating objective personal tier lists (*God Tier, S, A, B, C, D*).
  - Interactive Top 5 Showcase podium view.
  - "Help Me Choose" assistant evaluating time commitment, gameplay intensity, mood, narrative depth, and visual style to resolve backlog paralysis.
- **10-Star Multidimensional Rating Assistant**:
  - "Help Me Rate" modal evaluating games across 9 dimensions: mechanics, narrative, visuals, audio, pacing, innovation, replayability, stability, and emotional impact.
  - Automatic arithmetic mean calculation with 0.5-star rounding quantization.
- **Game Intake**:
  - Online IGDB v4 catalog search across 300,000+ titles with cover art caching.
  - Offline Manual Entry modal for unlisted titles, retro ROMs, and homebrew.
  - Intake wizard for configuring initial spend, storefront, currency, and play status.
- **Analytics Dashboard**:
  - Storefront capital distribution donut chart.
  - Best ROI mileage leaderboards and highest-cost investment metrics.
  - Playtime time sink rankings and status breakdown.
- **Data Sovereignty & Synchronization**:
  - 100% offline-first local persistence powered by Hive NoSQL.
  - Google Drive cloud synchronization using restricted `drive.file` scope.
  - Last-Write-Wins (LWW) conflict resolution using ISO-8601 timestamps.
  - Local JSON vault export and import via system file pickers.
  - Automated 2-stage rotating offline local backups (`lycoris_backup_current.json` and `lycoris_backup_previous.json`) with Android Storage Access Framework (SAF) folder integration.
  - Zero telemetry, zero analytics trackers, and zero third-party advertising SDKs.
- **Automated GitHub Updates & In-App Installer**:
  - In-app update checker querying `update.json` on raw GitHub with fallback to GitHub Releases API (`/releases/latest`).
  - Silent launch check with 24-hour deferral reminder support.
  - On-demand "Check for Updates" trigger in Settings.
  - Dio chunked APK streaming to disk with animated progress bar.
  - Native Android package installation via `FileProvider`.
- **In-App Legal Documentation & Developer Showcase**:
  - Native in-app markdown viewer (`MarkdownViewerScreen`) rendering offline Terms of Service (`docs/terms.md`), Privacy Policy (`docs/privacy.md`), and Release Notes (`RELEASE_NOTES.md`).
  - Developer showcase link (`https://ytfl.github.io/`) in Settings About & Legal hub.
- **Edge Infrastructure**:
  - Cloudflare Worker proxy for anonymous IGDB APICalypse v4 queries and edge caching of Twitch OAuth tokens.
  - Configurable proxy URL toggle in Settings.
- **Community & Documentation**:
  - Comprehensive documentation suite: [RELEASE_NOTES.md](RELEASE_NOTES.md), [CONTRIBUTING.md](CONTRIBUTING.md), [README.md](README.md).
  - Standardized GitHub issue templates and PR template.

[1.1.1]: https://github.com/YTFL/Lycoris-Game-Tracker/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/YTFL/Lycoris-Game-Tracker/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/YTFL/Lycoris-Game-Tracker/releases/tag/v1.0.0
