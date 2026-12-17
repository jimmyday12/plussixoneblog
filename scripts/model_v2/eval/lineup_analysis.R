# scripts/model_v2/eval/lineup_analysis.R
#
# Phase 2 descriptive analysis on 2012-2016 only: the player-value
# parameters of the lineup features (models/lineups.R).
#
# Rule (written before any Layer B harness run): each player-game in
# 2013-2016 (2012 is burn-in) is predicted from the player's earlier games,
#   rate = (S + n0 x r) / (W + n0),  S = Σ d^j RP_j,  W = Σ d^j TOG_j,
# and scored by the TOG-weighted squared error of the realised rate
# (RP / TOG), i.e. Σ (RP - rate x TOG)^2 / TOG over player-games with TOG >= 0.1.
#   r  = the realised rate of debutants: players first seen in 2013 or later,
#        their first 10 games (Σ RP / Σ TOG), 2013-2016
#   d, n0 = the grid point with the lowest error
# Writes data_files/model_v2/tuning/lineup_values.json, which
# lu_value_params() reads.
#
# Run: Rscript scripts/model_v2/eval/lineup_analysis.R

source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

LU_ANALYSIS_SEASONS <- 2012:2016
LU_SCORE_SEASONS <- 2013:2016
LU_D_GRID <- c(0.85, 0.9, 0.93, 0.95, 0.97, 0.98, 0.99, 1)
LU_N0_GRID <- c(0.5, 1, 2, 3, 5, 8, 12, 20)

# Pre-game S and W for every played row, for retention d (date order).
lu_pregame_sums <- function(pg, d) {
  pg <- pg %>% filter(played, !is.na(rp), !is.na(tog)) %>% arrange(date, game_id)
  ids <- match(pg$pid, unique(pg$pid))
  S <- W <- numeric(max(ids))
  preS <- preW <- numeric(nrow(pg))
  gi <- split(seq_len(nrow(pg)), pg$game_id)[as.character(unique(pg$game_id))]
  for (rr in gi) {
    i <- ids[rr]
    preS[rr] <- S[i]; preW[rr] <- W[i]
    S[i] <- d * S[i] + pg$rp[rr]; W[i] <- d * W[i] + pg$tog[rr]
  }
  pg %>% mutate(S = preS, W = preW)
}

lineup_value_analysis <- function(pg = NULL) {
  pg <- pg %||% lu_player_games(LU_ANALYSIS_SEASONS)
  pg <- pg %>% filter(season %in% LU_ANALYSIS_SEASONS)
  first <- pg %>% filter(played) %>% group_by(pid) %>% summarise(first = min(date), .groups = "drop")
  deb <- pg %>% filter(played, !is.na(rp)) %>% inner_join(first, by = "pid") %>%
    filter(first >= as.Date("2013-01-01"), season %in% LU_SCORE_SEASONS) %>%
    arrange(date) %>% group_by(pid) %>% slice_head(n = 10) %>% ungroup()
  r <- sum(deb$rp) / sum(deb$tog)
  all_rate <- pg %>% filter(played, !is.na(rp), season %in% LU_SCORE_SEASONS) %>%
    summarise(rate = sum(rp) / sum(tog)) %>% pull(rate)
  grid <- purrr::map_dfr(LU_D_GRID, function(d) {
    x <- lu_pregame_sums(pg, d) %>% filter(season %in% LU_SCORE_SEASONS, tog >= 0.1)
    purrr::map_dfr(LU_N0_GRID, function(n0) {
      pred <- (x$S + n0 * r) / (x$W + n0)
      tibble(d = d, n0 = n0, wmse = sum((x$rp - pred * x$tog)^2 / x$tog) / sum(x$tog),
             n = nrow(x))
    })
  })
  best <- grid %>% slice_min(wmse, n = 1, with_ties = FALSE)
  # reference: no history at all (everyone at r) and the raw recent mean
  ref <- grid %>% filter(d == 1, n0 == max(LU_N0_GRID))
  list(chosen = list(d = best$d, n0 = best$n0, r = r),
       debutant_rate = r, debutant_games = nrow(deb), league_rate = all_rate,
       grid = grid, rule = "min TOG-weighted squared error of next-game rate, 2013-2016",
       seasons = range(LU_ANALYSIS_SEASONS))
}

# Descriptive: the lineup delta against p1c_final's margin residual,
# 2013-2016 (no choice is made from this table).
lineup_residual_table <- function(lf = load_lineup_features()) {
  b <- read_cache(v2_data_dir("backtests", "shots_p1c_final.parquet")) %>%
    filter(season %in% LU_SCORE_SEASONS) %>%
    transmute(game_id, season, resid = margin - mean_margin)
  d <- b %>% inner_join(lf, by = "game_id")
  purrr::map_dfr(c(4, 8, 16), function(nn) {
    purrr::map_dfr(c(named = "named", expected = "exp"), function(lv) {
      dl <- d[[paste0("lu_", lv, "_", nn, "_h")]] - d[[paste0("lu_", lv, "_", nn, "_a")]]
      tibble(N = nn, level = lv, games = sum(!is.na(dl)), sd_dL = sd(dl, na.rm = TRUE),
             cor_resid = cor(d$resid, dl, use = "complete"),
             slope_pts_per_rp = unname(coef(lm(d$resid ~ dl))[2]))
    })
  })
}

if (sys.nframe() == 0) {
  a <- lineup_value_analysis()
  dir.create(v2_data_dir("tuning"), showWarnings = FALSE)
  jsonlite::write_json(a, LU_VALUES_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
  print(a$grid %>% tidyr::pivot_wider(names_from = n0, values_from = wmse, id_cols = d), width = 200)
  str(a$chosen)
  cat("league rate", a$league_rate, "debutant games", a$debutant_games, "\n")
  lf <- if (Sys.getenv("LU_REFRESH", "1") == "1") load_lineup_features(refresh = TRUE) else load_lineup_features()
  print(lineup_residual_table(lf))
}
