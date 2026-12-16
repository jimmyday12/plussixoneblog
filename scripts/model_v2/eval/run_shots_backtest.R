# scripts/model_v2/eval/run_shots_backtest.R
#
# Phase 1 runner: the shots-ratings model and its ablations through the
# walk-forward harness (by round), plus the comparison with v1.
#
# Run (from the repo root):
#   Rscript scripts/model_v2/eval/run_shots_backtest.R [run ...] [report]
# Runs (default: all, then report):
#   main          tuned model, 2000-2026 (2000-2016 = tuning window)
#   venue_v1      venue term (a): v1's venue-experience log ratio
#   venue_both    (a) + (b)
#   points        ratings on points instead of scoring shots
#   no_conv       no conversion layer: shots only, fixed league conversion
#   team_conv     team-level conversion (shrunk) instead of the league mean
#   combined      venue (a)+(b) and team-level conversion  (the recommended backbone)
#   temperature   main + a logit temperature fitted on 2000-2016
#   ml_tune       tune the residual layer's hyper-parameters (2000-2016)
#   xgboost       backbone + xgboost residual layer (tidymodels)
#   glmnet        backbone + glmnet residual layer (tidymodels)
#                 (backbone: ML_BACKBONE, default "combined")
# Writes per-game backtests to data_files/model_v2/backtests/shots_<run>.parquet
# (no samples; PIT/coverage per game in shots_<run>_dist.parquet) and the
# generated tables to docs/model-v2/phase1-shots-results.md.

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "eval", "tune_shots.R"))
source(here::here("scripts", "model_v2", "data", "squiggle.R"))

HELD_OUT <- 2017:2026
RECENT   <- 2021:2026
ALL      <- 2012:2026

# Backbone the residual ML layer sits on: chosen by 2000-2016 tuning loss.
ML_BACKBONE <- Sys.getenv("ML_BACKBONE", "combined")

RUNS <- list(
  main        = list(config = "main", seasons = 2000:2026, label = "Shots ratings"),
  venue_v1    = list(config = "venue_v1", seasons = ALL, label = "Shots, venue (a) v1 exp ratio"),
  venue_both  = list(config = "venue_both", seasons = ALL, label = "Shots, venue (a)+(b)"),
  points      = list(config = "points", seasons = ALL, label = "Points ratings"),
  no_conv     = list(config = "no_conv", seasons = ALL, label = "Shots only, fixed conversion"),
  team_conv   = list(config = "team_conv", seasons = ALL, label = "Shots, team conversion"),
  combined    = list(config = "combined", seasons = 2000:2026, label = "Shots, venue (a)+(b), team conversion")
)

backtest_path <- function(run, suffix = "") {
  v2_data_dir("backtests", paste0("shots_", run, suffix, ".parquet"))
}

# Summaries of each game's simulated scores, then drop the samples.
summarise_samples <- function(scored) {
  ss <- scored$score_samples
  scored$sim_home_sd   <- vapply(ss, function(s) sd(s[, 1]), 0)
  scored$sim_away_sd   <- vapply(ss, function(s) sd(s[, 2]), 0)
  scored$sim_total_sd  <- vapply(ss, function(s) sd(s[, 1] + s[, 2]), 0)
  scored$sim_margin_sd <- vapply(ss, function(s) sd(s[, 1] - s[, 2]), 0)
  scored$sim_draw      <- vapply(ss, function(s) mean(abs(s[, 1] - s[, 2]) < 0.5), 0)
  scored$sim_cor       <- vapply(ss, function(s) cor(s[, 1], s[, 2]), 0)
  scored$sim_total     <- vapply(ss, function(s) mean(s[, 1] + s[, 2]), 0)
  scored
}

save_run <- function(scored, run) {
  dist <- score_distribution_checks(scored)
  dist_flat <- dist %>% select(game_id, starts_with("pit")) %>%
    left_join(dist %>% select(game_id, cover) %>% tidyr::unnest(cover) %>%
                tidyr::pivot_wider(names_from = level,
                                   values_from = c(home, away, margin),
                                   names_glue = "cover_{.value}_{level}"),
              by = "game_id")
  out <- summarise_samples(scored) %>% select(-score_samples)
  write_cache(out, backtest_path(run))
  write_cache(dist_flat, backtest_path(run, "_dist"))
  out
}

run_config <- function(run, matches, travel) {
  r <- RUNS[[run]]
  pars <- tuned_params(r$config)
  mod <- shots_ratings_model(pars, name = r$label, travel = travel)
  t0 <- Sys.time()
  s <- walk_forward(mod, matches, seasons = r$seasons, mode = "round", verbose = FALSE)
  message(run, ": ", round(as.numeric(difftime(Sys.time(), t0, units = "mins")), 1), " min")
  save_run(s, run)
}

# Logit temperature fitted on the main run's 2000-2016 walk-forward
# probabilities (by log loss), applied to a fresh harness run.
fit_temperature <- function() {
  b <- read_cache(backtest_path("main")) %>% filter(season %in% TUNE_SEASONS)
  f <- function(t) mean(log_loss(apply_temperature(b$prob_home, t), b$result))
  optimize(f, c(0.5, 2))$minimum
}

run_temperature <- function(matches, travel) {
  tt <- fit_temperature()
  pars <- modifyList(tuned_params("main"), list(temperature = tt))
  mod <- shots_ratings_model(pars, name = sprintf("Shots ratings, temperature %.3f", tt),
                             travel = travel)
  s <- walk_forward(mod, matches, seasons = ALL, mode = "round", verbose = FALSE)
  jsonlite::write_json(list(temperature = tt, fitted_on = range(TUNE_SEASONS)),
                       v2_data_dir("tuning", "shots_temperature.json"), auto_unbox = TRUE)
  save_run(s, "temperature")
}

# ── Residual ML layer ────────────────────────────────────────────────────────

ml_tune <- function(matches, travel) {
  source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))
  pars <- modifyList(tuned_params(ML_BACKBONE), list(record = TRUE))
  mod <- shots_ratings_model(pars, travel = travel, samples = FALSE)
  h <- matches %>% filter(!is.na(result), season <= max(TUNE_SEASONS)) %>% arrange(date, game_id)
  mod$predict(h, h %>% slice_tail(n = 1) %>% select(-any_of(RESULT_COLS)), list(season = 2016))
  lg <- sr_log_frame(mod$state()$state)
  out <- list(backbone = ML_BACKBONE)
  for (eng in c("xgboost", "glmnet")) {
    t <- tune_residual_layer(lg, eng, assess_seasons = 2009:2016, train_from = 2000)
    out[[eng]] <- list(best = as.list(t$best %>% select(-.config)),
                       cv_mae = t$results %>% filter(.metric == "mae") %>%
                         semi_join(t$best, by = ".config") %>% pull(mean),
                       backbone_cv_mae = t$backbone$mae)
    message(eng, ": CV MAE ", round(out[[eng]]$cv_mae, 3), " vs backbone ",
            round(t$backbone$mae, 3))
  }
  jsonlite::write_json(out, v2_data_dir("tuning", "shots_residual_ml.json"),
                       auto_unbox = TRUE, pretty = TRUE, digits = 8)
  out
}

run_ml <- function(engine, matches, travel) {
  source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))
  hp <- jsonlite::read_json(v2_data_dir("tuning", "shots_residual_ml.json"),
                            simplifyVector = TRUE)[[engine]]$best
  lab <- RUNS[[purrr::detect_index(RUNS, ~ .x$config == ML_BACKBONE)]]$label
  mod <- residual_ml_model(tuned_params(ML_BACKBONE), engine = engine, hyper = hp,
                           travel = travel, name = paste0(lab, " + ", engine, " residual"))
  s <- walk_forward(mod, matches, seasons = ALL, mode = "round", verbose = FALSE)
  save_run(s, engine)
}

# ── Comparison with v1 ───────────────────────────────────────────────────────

# Per-game differences (model - v1) in bits and absolute error, resampled by
# round (season x round blocks) with replacement. Returns the observed total
# bits difference and mean MAE difference with 90% intervals.
bootstrap_vs <- function(a, b, seasons, B = 5000, seed = 2027) {
  d <- inner_join(a %>% select(game_id, season, round_number, bits, abs_err),
                  b %>% select(game_id, bits_b = bits, abs_err_b = abs_err),
                  by = "game_id") %>%
    filter(season %in% seasons) %>%
    mutate(block = paste(season, round_number), dbits = bits - bits_b,
           dabs = abs_err - abs_err_b)
  blk <- d %>% group_by(block) %>%
    summarise(dbits = sum(dbits), dabs = sum(dabs), n = n(), .groups = "drop")
  set.seed(seed)
  boots <- replicate(B, {
    i <- sample.int(nrow(blk), replace = TRUE)
    c(sum(blk$dbits[i]) * nrow(d) / sum(blk$n[i]), sum(blk$dabs[i]) / sum(blk$n[i]))
  })
  tibble(view = paste0(min(seasons), "-", max(seasons)), games = nrow(d),
         d_bits = sum(d$dbits), bits_lo = quantile(boots[1, ], 0.05),
         bits_hi = quantile(boots[1, ], 0.95), p_bits_better = mean(boots[1, ] > 0),
         d_mae = mean(d$dabs), mae_lo = quantile(boots[2, ], 0.05),
         mae_hi = quantile(boots[2, ], 0.95), p_mae_better = mean(boots[2, ] < 0))
}

fmt_table <- function(df, digits = 3) {
  df <- df %>% mutate(across(where(is.numeric), ~ round(.x, digits)))
  hdr <- paste0("| ", paste(names(df), collapse = " | "), " |")
  sep <- paste0("|", paste(rep("---", ncol(df)), collapse = "|"), "|")
  rows <- apply(df, 1, function(r) paste0("| ", paste(trimws(r), collapse = " | "), " |"))
  paste(c(hdr, sep, rows), collapse = "\n")
}

views_table <- function(all) {
  v <- list(`2012-2026` = ALL, `2017-2026 (held out)` = HELD_OUT, `2021-2026 (recent)` = RECENT,
            `2000-2016 (tuning)` = TUNE_SEASONS)
  purrr::imap_dfr(v, function(s, nm) {
    all %>% filter(season %in% s) %>% group_by(model) %>%
      filter(all(s %in% season)) %>%
      group_modify(~ summarise_scores(.x)) %>% ungroup() %>% mutate(view = nm)
  }) %>% select(view, model, games, bits, mae, tips, log_loss, brier, rmse_margin,
                any_of("score_rmse"))
}

load_runs <- function() {
  runs <- c(names(RUNS), "temperature", "xgboost", "glmnet")
  have <- runs[file.exists(vapply(runs, backtest_path, ""))]
  setNames(lapply(have, function(r) read_cache(backtest_path(r))), have)
}

write_results <- function(path = here::here("docs", "model-v2", "phase1-shots-results.md")) {
  runs <- load_runs()
  v1 <- read_cache(v2_data_dir("backtests", "v1_2012_2026_round.parquet")) %>%
    filter(model == "v1 Elo (preseason fix)")
  all <- bind_rows(c(runs, list(v1 = v1)))
  main <- runs$main
  final <- runs$combined %||% main   # the recommended backbone

  views <- views_table(all)

  boot <- bind_rows(lapply(names(runs), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], v1, HELD_OUT), bootstrap_vs(runs[[r]], v1, RECENT),
              bootstrap_vs(runs[[r]], v1, ALL)) %>% mutate(model = runs[[r]]$model[1], .before = 1)
  }))
  boot_main_vs <- bind_rows(lapply(setdiff(names(runs), "main"), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], main, HELD_OUT), bootstrap_vs(runs[[r]], main, RECENT)) %>%
      mutate(model = paste(runs[[r]]$model[1], "- main"), .before = 1)
  }))

  boot_ml <- bind_rows(lapply(intersect(c("xgboost", "glmnet"), names(runs)), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], final, HELD_OUT), bootstrap_vs(runs[[r]], final, RECENT)) %>%
      mutate(model = paste(r, "residual layer - its backbone"), .before = 1)
  }))

  by_season <- all %>% filter(season %in% ALL, model %in% c(main$model[1], final$model[1], v1$model[1])) %>%
    group_by(season, model) %>% group_modify(~ summarise_scores(.x)) %>% ungroup() %>%
    select(season, model, bits, mae) %>%
    tidyr::pivot_wider(names_from = model, values_from = c(bits, mae))
  tips <- load_squiggle()$tips
  ref <- squiggle_reference(tips, seasons = HELD_OUT)
  by_season <- by_season %>%
    left_join(ref %>% filter(source == "Aggregate") %>% select(season, aggregate_bits = bits, aggregate_mae = mae), by = "season") %>%
    left_join(ref %>% filter(source == "Punters") %>% select(season, punters_bits = bits, punters_mae = mae), by = "season") %>%
    left_join(ref %>% filter(rank_bits == 1) %>% group_by(season) %>%
                summarise(best_bits = max(bits), best_source = first(source), .groups = "drop"), by = "season") %>%
    left_join(ref %>% group_by(season) %>% summarise(best_mae = min(mae, na.rm = TRUE), .groups = "drop"), by = "season")
  # Where the main model would have ranked on Squiggle (bits), held-out seasons
  rank_tbl <- final %>% filter(season %in% HELD_OUT) %>% group_by(season) %>%
    summarise(bits = sum(bits), mae = mean(abs_err), .groups = "drop") %>%
    left_join(tips %>% filter(year %in% HELD_OUT, !is.na(correct)) %>%
                group_by(season = year, source) %>% summarise(b = sum(bits), e = mean(err), .groups = "drop") %>%
                group_by(season) %>% summarise(sources = n(), bits_vec = list(b), mae_vec = list(e), .groups = "drop"),
              by = "season") %>%
    mutate(rank_bits = purrr::map2_int(bits, bits_vec, ~ 1L + sum(.y > .x)),
           rank_mae = purrr::map2_int(mae, mae_vec, ~ 1L + sum(.y < .x, na.rm = TRUE))) %>%
    select(season, bits, mae, rank_bits, rank_mae, sources)

  ref_tot <- ref %>% filter(source %in% c("Aggregate", "Punters", "PlusSixOne")) %>%
    group_by(source) %>% filter(n() == length(HELD_OUT)) %>%
    summarise(mae_seasons = sum(!is.na(mae)), mae = weighted.mean(mae, games, na.rm = TRUE),
              games = sum(games), bits = sum(bits), .groups = "drop")

  calib <- function(d, s) d %>% filter(season %in% s) %>% group_by(model) %>%
    group_modify(~ calibration_table(.x)) %>% ungroup()
  cal <- calib(bind_rows(main, final, runs$temperature, v1), HELD_OUT)

  covg <- purrr::imap_dfr(runs, function(d, r) {
    dd <- read_cache(backtest_path(r, "_dist")) %>%
      inner_join(d %>% select(game_id, season, model), by = "game_id")
    purrr::imap_dfr(list(`2017-2026` = HELD_OUT, `2012-2026` = ALL), function(s, nm) {
      x <- dd %>% filter(season %in% s)
      tibble(model = d$model[1], view = nm, level = c(0.5, 0.8, 0.95),
             home = c(mean(x$cover_home_0.5), mean(x$cover_home_0.8), mean(x$cover_home_0.95)),
             away = c(mean(x$cover_away_0.5), mean(x$cover_away_0.8), mean(x$cover_away_0.95)),
             margin = c(mean(x$cover_margin_0.5), mean(x$cover_margin_0.8), mean(x$cover_margin_0.95)))
    })
  })
  final_run <- names(runs)[vapply(runs, function(d) identical(d$model[1], final$model[1]), TRUE)][1]
  pit <- read_cache(backtest_path(final_run, "_dist")) %>%
    inner_join(final %>% select(game_id, season), by = "game_id") %>%
    filter(season %in% ALL) %>%
    tidyr::pivot_longer(starts_with("pit_"), names_to = "what", values_to = "pit") %>%
    mutate(decile = cut(pit, seq(0, 1, 0.1), include.lowest = TRUE)) %>%
    count(what, decile) %>% group_by(what) %>% mutate(share = n / sum(n)) %>% ungroup() %>%
    select(-n) %>% tidyr::pivot_wider(names_from = what, values_from = share)

  sim_vs_actual <- function(d) d %>% filter(season %in% ALL) %>%
    mutate(period = if_else(season %in% HELD_OUT, "2017-2026", "2012-2016")) %>%
    group_by(model, period) %>%
    summarise(games = n(),
              sim_total_sd = sqrt(mean(sim_total_sd^2)),
              actual_total_sd = sd(home_points + away_points - sim_total),
              sim_margin_sd = sqrt(mean(sim_margin_sd^2)),
              actual_margin_sd = sqrt(mean((margin - mean_margin)^2)),
              sim_home_sd = sqrt(mean(sim_home_sd^2)),
              actual_home_sd = sqrt(mean((home_points - pred_home_score)^2)),
              sim_score_cor = mean(sim_cor),
              actual_score_cor = cor(home_points - pred_home_score, away_points - pred_away_score),
              sim_draw_rate = mean(sim_draw), actual_draw_rate = mean(result == 0.5),
              .groups = "drop")
  sva <- bind_rows(lapply(runs[intersect(names(runs), c("main", "combined", "points", "no_conv"))], sim_vs_actual))

  cfgs <- unique(purrr::map_chr(RUNS, "config"))
  cfgs <- cfgs[file.exists(v2_data_dir("tuning", paste0("shots_", cfgs, ".json")))]
  tuned <- purrr::map_dfr(cfgs, function(cfg) {
    p <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")), simplifyVector = TRUE)
    tibble(config = cfg, param = names(p$tuned), value = unlist(p$tuned),
           loss_2000_2016 = p$log_loss)
  }) %>% tidyr::pivot_wider(names_from = config, values_from = value, id_cols = param)
  losses <- purrr::map_dfr(cfgs, function(cfg) {
    p <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")), simplifyVector = TRUE)
    tibble(config = cfg, start_loss = p$start_loss, tuned_loss = p$log_loss, evals = p$evals,
           minutes = p$minutes)
  })

  lines <- c(
    "# Phase 1 shots-ratings model: generated results",
    "",
    sprintf("Generated by `scripts/model_v2/eval/run_shots_backtest.R` on %s. Walk-forward by round.", Sys.Date()),
    "Narrative and recommendation: `phase1-shots-model.md`. v1 = v1 Elo (preseason fix).",
    "",
    "## Scorecard by view", "", fmt_table(views, 3), "",
    "## Bootstrap vs v1 (per-game differences, resampled by round, 90% intervals)", "",
    "`d_bits` = total bits difference over the view (model - v1); `d_mae` = MAE difference (negative is better).", "",
    fmt_table(boot, 3), "",
    "## Ablations vs the main model (bootstrap, 90% intervals)", "",
    fmt_table(boot_main_vs, 3), "",
    "## Residual ML layer vs its backbone (bootstrap, 90% intervals)", "",
    fmt_table(boot_ml, 3), "",
    "## By season: main and combined vs v1, with Squiggle reference lines", "",
    fmt_table(by_season, 2), "",
    "## Squiggle reference totals, 2017-2026", "", fmt_table(ref_tot, 2), "",
    paste0("## Where ", final$model[1], " would have ranked on Squiggle (held-out seasons)"), "",
    "Rank among every Squiggle source that season (Squiggle's own game counts; ours are all games).", "",
    fmt_table(rank_tbl, 2), "",
    "## Calibration, 2017-2026 (favourite's probability vs how often it won)", "",
    fmt_table(cal, 3), "",
    "## Interval coverage of simulated scores", "", fmt_table(covg, 3), "",
    paste0("## PIT deciles, ", final$model[1], ", 2012-2026 (each should be 0.10)"), "", fmt_table(pit, 3), "",
    "## Simulated vs actual spread", "",
    "`actual_*_sd` is the RMS of (actual - predicted mean); `sim_*_sd` is the RMS of the per-game simulated SDs.", "",
    fmt_table(sva, 3), "",
    "## Tuned parameters (2000-2016 walk-forward log loss)", "", fmt_table(tuned, 4), "",
    fmt_table(losses, 5)
  )
  ml <- v2_data_dir("tuning", "shots_residual_ml.json")
  if (file.exists(ml)) {
    j <- jsonlite::read_json(ml, simplifyVector = TRUE)
    lines <- c(lines, "", "## Residual ML layer: tuned hyper-parameters (season CV within 2000-2016)", "",
               paste0("Backbone: `", j$backbone, "`."), "",
               fmt_table(purrr::imap_dfr(j[setdiff(names(j), "backbone")], ~ tibble(engine = .y,
                 hyper = paste(names(.x$best), signif(unlist(.x$best), 4), sep = "=", collapse = ", "),
                 cv_mae = .x$cv_mae, backbone_cv_mae = .x$backbone_cv_mae)), 3))
  }
  writeLines(lines, path)
  invisible(list(views = views, boot = boot, boot_main_vs = boot_main_vs))
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  if (!length(args)) args <- c(names(RUNS), "temperature", "ml_tune", "xgboost", "glmnet", "report")
  matches <- read_cache(v2_data_dir("matches.parquet"))
  travel <- load_travel()
  for (a in args) {
    if (a %in% names(RUNS)) run_config(a, matches, travel)
    else if (a == "temperature") run_temperature(matches, travel)
    else if (a == "ml_tune") ml_tune(matches, travel)
    else if (a %in% c("xgboost", "glmnet")) run_ml(a, matches, travel)
    else if (a == "report") { r <- write_results(); print(r$views, n = 100, width = 200) }
    else stop("unknown run ", a)
  }
}
