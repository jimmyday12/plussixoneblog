# scripts/model_v2/sims/check_replay.R
#
# Phase 4 prep check: the 2026 replay through run_weekly_v2.R (written to
# data_files/model_v2/processed-data/) against the p2_prod walk-forward
# backtest. Each game's prediction is taken from the last snapshot in
# AFLM_predictions_history_2026.csv made before its date (the run at its
# round's cut-off), and from the shadow log's b1_prod and layer_a rows.
# Run: Rscript scripts/model_v2/sims/check_replay.R
source(here::here("scripts", "model_v2", "utils.R"))

check_replay <- function(out_dir = v2_data_dir("processed-data"), season = 2026) {
  h <- read_csv(file.path(out_dir, sprintf("AFLM_predictions_history_%d.csv", season)), show_col_types = FALSE,
                col_types = cols(Day = col_character(), Time = col_character(), Predicted_At = col_character(),
                                 Lineup.Source = col_character(), .default = col_guess()), guess_max = 1e5) %>%
    filter(!is.na(Probability), !is.na(Prediction)) %>%
    mutate(at = as.Date(substr(Predicted_At, 1, 10)))
  m <- read_cache(v2_data_dir("matches.parquet")) %>% filter(.data$season == !!season)
  snap <- h %>% inner_join(m %>% select(game_id, date, round_key), by = c("Game" = "game_id")) %>%
    filter(at < date) %>% group_by(Game) %>% slice_max(at, n = 1, with_ties = FALSE) %>% ungroup()
  b <- read_cache(v2_data_dir("backtests", "shots_p2_prod.parquet")) %>% filter(.data$season == !!season)
  a <- read_cache(v2_data_dir("backtests", "shots_p2_a.parquet")) %>% filter(.data$season == !!season)
  j <- snap %>% inner_join(b %>% select(game_id, prob_home, pred_margin, lineup_source), by = c("Game" = "game_id"))
  sh <- read_csv(v2_data_dir("shadow", sprintf("weekly_%d_replay.csv", season)), show_col_types = FALSE)
  shp <- sh %>% filter(config == "b1_prod") %>% inner_join(b %>% select(game_id, pb = prob_home), by = "game_id")
  sha <- sh %>% filter(config == "layer_a") %>% inner_join(a %>% select(game_id, pa = prob_home), by = "game_id")
  list(
    games = nrow(m), compared = nrow(j),
    prob_max_abs_diff = max(abs(j$Probability - round(j$prob_home, 3))),
    margin_max_abs_diff = max(abs(j$Prediction - round(j$pred_margin, 1))),
    lineup_source_agree = mean(j$Lineup.Source == j$lineup_source),
    lineup_sources = table(j$Lineup.Source),
    shadow_b1_prod_games = nrow(shp), shadow_b1_prod_max_diff = max(abs(shp$prob_home - shp$pb)),
    shadow_layer_a_games = nrow(sha), shadow_layer_a_max_diff = max(abs(sha$prob_home - sha$pa)),
    shadow_configs = sort(unique(sh$config)), shadow_errors = sum(!is.na(sh$error)))
}

if (sys.nframe() == 0) str(check_replay())
