# scripts/model_v2/refresh_v2_data.R
#
# Keeps the v2 caches current during a season, so the pre-registered 2027
# shadow scoring (eval/shadow_2027.R run / decide) has the season's games,
# player stats, lineups and lineup features. Append-only for past seasons:
#
#   1. Squiggle game list for the season (round numbers, kick-off times).
#   2. matches.parquet / team_games.parquet rebuilt from the live pipeline's
#      AFLM.rds (read only). Written only if every game already in the cache
#      is unchanged, so the backtests' inputs can't move.
#   3. Player stats and lineups for the season (refreshed). Seasons up to
#      2026, the backtest seasons, are never re-fetched.
#   4. Lineup features for the season's completed games that aren't in
#      lineup_features.parquet yet, computed walk-forward from every player
#      game before each round (lineup_features()) and appended. Existing rows
#      are never recomputed.
#
# Run: Rscript scripts/model_v2/refresh_v2_data.R [season]   (default: the
# season of the fixture in AFLM.rds). Prints what changed; errors in steps
# 1, 3 and 4 are reported and skipped, never fatal.

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "data", "matches.R"))
source(here::here("scripts", "model_v2", "data", "squiggle.R"))
source(here::here("scripts", "model_v2", "data", "player_stats.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

LAST_BACKTEST_SEASON <- 2026

# Rows of `old` that changed in `new` (by key), comparing the columns of `old`.
changed_rows <- function(old, new, key) {
  j <- match(old[[key]], new[[key]])
  if (anyNA(j)) return(old[[key]][is.na(j)])
  bad <- rep(FALSE, nrow(old))
  for (cn in setdiff(names(old), key)) {
    a <- old[[cn]]; b <- new[[cn]][j]
    same <- (is.na(a) & is.na(b)) | (!is.na(a) & !is.na(b) & a == b)
    bad <- bad | !coalesce(same, FALSE)
  }
  old[[key]][bad]
}

refresh_matches <- function() {
  old_m <- read_cache(v2_data_dir("matches.parquet"))
  d <- build_match_data(write = FALSE)
  bad <- changed_rows(old_m, d$matches, "game_id")
  if (length(bad)) stop("matches.parquet: ", length(bad), " existing games would change (e.g. ",
                        paste(head(bad, 5), collapse = ", "), "); not written")
  old_tg <- read_cache(v2_data_dir("team_games.parquet")) %>% mutate(k = paste(game_id, team))
  bad_tg <- changed_rows(old_tg, d$team_games %>% mutate(k = paste(game_id, team)), "k")
  if (length(bad_tg)) stop("team_games.parquet: ", length(bad_tg), " existing rows would change; not written")
  new_ids <- setdiff(d$matches$game_id, old_m$game_id)
  if (length(new_ids)) {
    write_cache(d$matches, v2_data_dir("matches.parquet"))
    write_cache(d$team_games, v2_data_dir("team_games.parquet"))
  }
  new_ids
}

refresh_lineup_features <- function(season) {
  lf_old <- read_cache(LU_FEATURES_PATH)
  m <- read_cache(v2_data_dir("matches.parquet"))
  games <- m %>% filter(.data$season == !!season, !game_id %in% lf_old$game_id)
  if (!nrow(games)) return(integer(0))
  pg <- lu_player_games(2012:season, m)
  lf_new <- lineup_features(pg, games)
  write_cache(bind_rows(lf_old, lf_new %>% filter(!game_id %in% lf_old$game_id)), LU_FEATURES_PATH)
  lf_new$game_id
}

refresh_v2_data <- function(season) {
  step <- function(name, expr) tryCatch(expr, error = function(e) {
    message(name, " skipped: ", conditionMessage(e)); NULL })
  out <- list(season = season)
  step("squiggle games", fetch_squiggle_games(season, refresh = TRUE))
  out$new_matches <- length(step("matches", refresh_matches()))
  if (season > LAST_BACKTEST_SEASON) {
    ps <- step("player stats", fetch_player_stats_afl_season(season, refresh = TRUE))
    lu <- step("lineups", fetch_lineups_afl_season(season, refresh = TRUE))
    out$player_rows <- NROW(ps); out$lineup_rows <- NROW(lu)
    out$new_lineup_features <- length(step("lineup features", refresh_lineup_features(season)))
  } else message("season ", season, " is a backtest season: player data and lineup features not refreshed")
  out
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  season <- if (length(a)) as.integer(a[1]) else {
    x <- readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))
    if (NROW(x$predictions)) max(x$predictions$Season) else max(x$results$Season)
  }
  str(refresh_v2_data(season))
}
