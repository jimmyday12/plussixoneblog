# scripts/model_v2/eval/report_phase1b.R
#
# Generated tables for Phase 1b (venue values, totals, distribution width):
# docs/model-v2/phase1b-results.md. Sourced by run_shots_backtest.R, which
# defines RUNS, RUNS_1B, backtest_path(), bootstrap_vs(), fmt_table() and
# views_table(). Run: Rscript scripts/model_v2/eval/run_shots_backtest.R report_1b

P1B_BOOT_RUNS <- c("vpv_venue", "vpv_state", "vpv_venue_state", "vpv_team", "vpv_home_away", "vpv_mae", "totals",
                   "var1", "dist_normal", "dist_gamma", "tcop_4", "tcop_10",
                   "p1b_final", "p1b_sims", "p1b_coherent", "1bc_xgboost", "1bc_glmnet",
                   "1b_xgboost", "1b_glmnet")

load_runs_1b <- function() {
  runs <- c("combined", names(RUNS_1B), "1bc_xgboost", "1bc_glmnet", "1b_xgboost", "1b_glmnet")
  have <- runs[file.exists(vapply(runs, backtest_path, ""))]
  setNames(lapply(have, function(r) read_cache(backtest_path(r))), have)
}

tuning_json <- function(cfg) {
  path <- v2_data_dir("tuning", paste0("shots_", cfg, ".json"))
  if (file.exists(path)) jsonlite::read_json(path, simplifyVector = TRUE) else NULL
}

# Squiggle reference lines for a view: Aggregate, Punters and the top
# `top_n` sources by total bits among those that tipped in every season of
# the view. Squiggle's own game counts (some sources skip games).
squiggle_view_reference <- function(tips, seasons, top_n = 3) {
  n_seasons <- length(seasons)
  view <- paste0(min(seasons), "-", max(seasons))
  per <- tips %>% filter(year %in% seasons, !is.na(correct)) %>%
    group_by(source, year) %>%
    summarise(games = n(), bits = sum(bits), err_n = sum(!is.na(err)),
              err_sum = sum(err, na.rm = TRUE), .groups = "drop")
  tot <- per %>% group_by(source) %>%
    summarise(n_years = n(), games = sum(games), bits = sum(bits),
              mae = sum(err_sum) / sum(err_n),
              mae_seasons = sum(err_n > 0), .groups = "drop") %>%
    filter(n_years == n_seasons)
  top <- tot %>% arrange(desc(bits)) %>% slice_head(n = top_n) %>% pull(source)
  tot %>% filter(source %in% c("Aggregate", "Punters", "PlusSixOne", top)) %>%
    arrange(desc(bits)) %>%
    mutate(view = view,
           note = paste0(if_else(source %in% top, "top 3 by bits", ""),
                         if_else(mae_seasons < n_seasons, paste0(" (MAE over ", mae_seasons, " seasons)"), ""))) %>%
    select(view, source, games, bits, mae, note)
}

home_bias_table <- function(runs, which, seasons) {
  purrr::imap_dfr(runs[which], function(d, r) {
    d %>% filter(season %in% seasons) %>% group_by(home_team) %>%
      summarise(games = n(), bias = mean(pred_margin - margin), .groups = "drop") %>%
      mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias) %>%
    arrange(desc(.data[[which[1]]]))
}

overall_bias_table <- function(runs, which) {
  purrr::imap_dfr(runs[which], function(d, r) {
    purrr::imap_dfr(list(`2000-2016` = TUNE_SEASONS, `2012-2016` = 2012:2016,
                         `2017-2026` = HELD_OUT, `2021-2026` = RECENT), function(s, nm) {
      x <- d %>% filter(season %in% s)
      if (!nrow(x)) return(NULL)
      tibble(run = r, view = nm, games = nrow(x),
             home_margin_bias = mean(x$pred_margin - x$margin),
             total_bias = mean(x$pred_home_score + x$pred_away_score - x$home_points - x$away_points),
             score_rmse = sqrt(mean(c(x$home_score_err, x$away_score_err)^2)),
             # spread of the per-home-team bias (RMS over teams, games-weighted)
             team_bias_rms = x %>% group_by(home_team) %>%
               summarise(b = mean(pred_margin - margin), n = n(), .groups = "drop") %>%
               with(sqrt(weighted.mean((b - weighted.mean(b, n))^2, n))))
    })
  })
}

dist_table <- function(runs, which, seasons, nm) {
  purrr::imap_dfr(runs[which], function(d, r) {
    if (!"crps_margin" %in% names(d)) return(NULL)
    dd <- read_cache(backtest_path(r, "_dist"))
    x <- d %>% filter(season %in% seasons) %>% left_join(dd, by = "game_id")
    tibble(run = r, view = nm, games = nrow(x), log_loss = mean(x$log_loss),
           crps_margin = mean(x$crps_margin), crps_total = mean(x$crps_total),
           ls_margin = mean(x$ls_margin), ls_total = mean(x$ls_total),
           cov50_margin = mean(x$cover_margin_0.5), cov80_margin = mean(x$cover_margin_0.8),
           cov95_margin = mean(x$cover_margin_0.95),
           cov50_total = mean(x$cover_total_0.5), cov95_total = mean(x$cover_total_0.95),
           pit_margin_tails = mean(x$pit_margin < 0.05 | x$pit_margin > 0.95))
  })
}

coverage_table_1b <- function(runs, which) {
  purrr::imap_dfr(runs[which], function(d, r) {
    dd <- read_cache(backtest_path(r, "_dist")) %>% inner_join(d %>% select(game_id, season), by = "game_id")
    d2 <- d %>% select(game_id, starts_with("cover_total_"))
    dd <- dd %>% left_join(d2, by = "game_id")
    purrr::imap_dfr(list(`2017-2026` = HELD_OUT, `2012-2026` = ALL), function(s, nm) {
      x <- dd %>% filter(season %in% s)
      purrr::map_dfr(c(0.5, 0.8, 0.95), function(l) {
        g <- function(w) mean(x[[paste0("cover_", w, "_", l)]])
        tibble(run = r, view = nm, level = l, home = g("home"), away = g("away"),
               margin = g("margin"), total = if (paste0("cover_total_", l) %in% names(x)) g("total") else NA)
      })
    })
  })
}

pit_table_1b <- function(runs, which) {
  purrr::imap_dfr(runs[which], function(d, r) {
    read_cache(backtest_path(r, "_dist")) %>%
      inner_join(d %>% select(game_id, season, any_of("pit_total")), by = "game_id") %>%
      filter(season %in% ALL) %>%
      select(game_id, pit_home, pit_margin, any_of("pit_total")) %>%
      tidyr::pivot_longer(starts_with("pit_"), names_to = "what", values_to = "pit") %>%
      mutate(decile = cut(pit, seq(0, 1, 0.1), include.lowest = TRUE)) %>%
      count(what, decile) %>% group_by(what) %>% mutate(share = n / sum(n)) %>% ungroup() %>%
      mutate(col = paste0(r, ":", sub("pit_", "", what))) %>%
      select(decile, col, share)
  }) %>% tidyr::pivot_wider(names_from = col, values_from = share)
}

spread_table <- function(runs, which) {
  purrr::imap_dfr(runs[which], function(d, r) {
    d %>% filter(season %in% ALL) %>%
      mutate(period = if_else(season %in% HELD_OUT, "2017-2026", "2012-2016")) %>%
      group_by(period) %>%
      summarise(games = n(),
                sim_total_sd = sqrt(mean(sim_total_sd^2)),
                actual_total_sd = sd(home_points + away_points - sim_total),
                sim_margin_sd = sqrt(mean(sim_margin_sd^2)),
                actual_margin_sd = sqrt(mean((margin - mean_margin)^2)),
                sim_score_cor = mean(sim_cor),
                actual_score_cor = cor(home_points - pred_home_score, away_points - pred_away_score),
                sim_draw_rate = mean(sim_draw), actual_draw_rate = mean(result == 0.5),
                .groups = "drop") %>% mutate(run = r, .before = 1)
  })
}

write_results_1b <- function(path = here::here("docs", "model-v2", "phase1b-results.md")) {
  runs <- load_runs_1b()
  v1 <- read_cache(v2_data_dir("backtests", "v1_2012_2026_round.parquet")) %>%
    filter(model == "v1 Elo (preseason fix)")
  comb <- runs$combined
  labels <- tibble(run = names(runs), model = vapply(runs, function(d) d$model[1], ""))

  all <- bind_rows(c(runs, list(v1 = v1)))
  views <- views_table(all)

  tips <- load_squiggle()$tips
  sq_views <- bind_rows(squiggle_view_reference(tips, HELD_OUT), squiggle_view_reference(tips, RECENT))
  ref <- squiggle_reference(tips, seasons = HELD_OUT, top_n = 3)

  boot_runs <- intersect(P1B_BOOT_RUNS, names(runs))
  boot <- bind_rows(lapply(boot_runs, function(r) {
    bind_rows(
      bind_rows(bootstrap_vs(runs[[r]], comb, HELD_OUT), bootstrap_vs(runs[[r]], comb, RECENT),
                bootstrap_vs(runs[[r]], comb, ALL)) %>% mutate(vs = "Phase 1 combined"),
      bind_rows(bootstrap_vs(runs[[r]], v1, HELD_OUT), bootstrap_vs(runs[[r]], v1, RECENT),
                bootstrap_vs(runs[[r]], v1, ALL)) %>% mutate(vs = "v1")) %>%
      mutate(run = r, .before = 1)
  })) %>% relocate(vs, .after = run)
  ml_pairs <- list(`1bc_xgboost` = "p1b_coherent", `1bc_glmnet` = "p1b_coherent",
                   `1b_xgboost` = "p1b_final", `1b_glmnet` = "p1b_final")
  boot_ml <- bind_rows(lapply(intersect(names(ml_pairs), names(runs)), function(r) {
    bb <- ml_pairs[[r]]
    bind_rows(bootstrap_vs(runs[[r]], runs[[bb]], HELD_OUT),
              bootstrap_vs(runs[[r]], runs[[bb]], RECENT),
              bootstrap_vs(runs[[r]], runs[[bb]], ALL)) %>%
      mutate(run = paste(r, "-", bb), .before = 1)
  }))

  # Ablation table: one row per run, with its tuning-window objective
  abl_runs <- intersect(c("combined", "vpv_venue", "vpv_state", "vpv_venue_state", "vpv_team", "vpv_home_away", "vpv_mae",
                          "totals", "var1", "dist_normal", "dist_gamma", "tcop_4", "tcop_10",
                          "p1b_final", "p1b_sims", "p1b_coherent"), names(runs))
  cfg_of <- function(r) c(RUNS, RUNS_1B)[[r]]$config
  abl <- purrr::map_dfr(abl_runs, function(r) {
    j <- tuning_json(cfg_of(r))
    s <- function(x, ss) summarise_scores(x %>% filter(season %in% ss))
    ho <- s(runs[[r]], HELD_OUT); re <- s(runs[[r]], RECENT); tu <- s(runs[[r]], TUNE_SEASONS)
    b <- if (r == "combined") NULL else bootstrap_vs(runs[[r]], comb, HELD_OUT)
    tibble(run = r, objective = j$objective %||% "log_loss",
           tune_log_loss = tu$log_loss, tune_score_rmse = tu$score_rmse,
           held_bits = ho$bits, held_mae = ho$mae, held_score_rmse = ho$score_rmse,
           recent_bits = re$bits, recent_mae = re$mae,
           d_bits_vs_comb = b$d_bits %||% NA, ci_lo = b$bits_lo %||% NA, ci_hi = b$bits_hi %||% NA,
           d_mae_vs_comb = b$d_mae %||% NA, mae_lo = b$mae_lo %||% NA, mae_hi = b$mae_hi %||% NA)
  })

  bias_runs <- intersect(c("combined", "vpv_venue", "vpv_venue_state", "vpv_state", "vpv_team", "vpv_home_away", "vpv_mae",
                           "p1b_final", "p1b_coherent"),
                         names(runs))
  hb_held <- home_bias_table(runs, bias_runs, HELD_OUT)
  hb_tune <- home_bias_table(runs, bias_runs, TUNE_SEASONS)
  ob <- overall_bias_table(runs, intersect(c("combined", "vpv_state", "vpv_team", "vpv_mae", "totals",
                                              "p1b_final", "p1b_coherent"), names(runs)))
  venue_bias <- purrr::imap_dfr(runs[bias_runs], function(d, r) {
    d %>% filter(season %in% HELD_OUT,
                 (home_team %in% c("West Coast", "Fremantle") & venue == "Perth Stadium") |
                   (home_team == "Geelong" & venue == "Kardinia Park") |
                   (home_team == "Carlton")) %>%
      mutate(group = case_when(home_team == "Carlton" ~ "Carlton (all home games)",
                               TRUE ~ paste(home_team, "at", venue))) %>%
      group_by(group) %>% summarise(games = n(), bias = mean(pred_margin - margin), .groups = "drop") %>%
      mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias)

  tot_runs <- intersect(c("combined", "totals", "p1b_final"), names(runs))
  tot_season <- purrr::imap_dfr(runs[tot_runs], function(d, r) {
    d %>% filter(season %in% 2000:2026) %>% group_by(season) %>%
      summarise(bias = mean(pred_home_score + pred_away_score - home_points - away_points),
                .groups = "drop") %>% mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias, names_prefix = "total_bias_") %>%
    left_join(comb %>% group_by(season) %>%
                summarise(actual_total = mean(home_points + away_points), .groups = "drop"),
              by = "season")
  tot_month <- purrr::imap_dfr(runs[tot_runs], function(d, r) {
    d %>% filter(season %in% ALL) %>% mutate(month = as.integer(format(date, "%m"))) %>%
      group_by(month) %>%
      summarise(games = n(), bias = mean(pred_home_score + pred_away_score - home_points - away_points),
                .groups = "drop") %>% mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias, names_prefix = "total_bias_")

  cal_runs <- intersect(c("combined", "p1b_final", "p1b_coherent"), names(runs))
  cal <- bind_rows(c(runs[cal_runs], list(v1 = v1))) %>% filter(season %in% HELD_OUT) %>%
    group_by(model) %>% group_modify(~ calibration_table(.x)) %>% ungroup()

  dist_runs <- intersect(c("combined", "var1", "dist_normal", "dist_gamma", "tcop_4", "tcop_10",
                           "p1b_final", "p1b_sims", "p1b_coherent"), names(runs))
  dist <- bind_rows(dist_table(runs, dist_runs, TUNE_SEASONS, "2000-2016 (tuning)"),
                    dist_table(runs, dist_runs, HELD_OUT, "2017-2026 (held out)"))
  covg <- coverage_table_1b(runs, dist_runs)
  pit <- pit_table_1b(runs, intersect(c("combined", "p1b_final", "p1b_coherent"), names(runs)))
  spread <- spread_table(runs, dist_runs)

  rec <- runs$p1b_final
  by_season <- all %>% filter(season %in% ALL,
                              model %in% c(comb$model[1], rec$model[1], v1$model[1])) %>%
    group_by(season, model) %>% group_modify(~ summarise_scores(.x)) %>% ungroup() %>%
    mutate(model = case_when(model == comb$model[1] ~ "combined",
                             model == v1$model[1] ~ "v1", TRUE ~ "p1b")) %>%
    select(season, model, bits, mae) %>%
    tidyr::pivot_wider(names_from = model, values_from = c(bits, mae)) %>%
    left_join(ref %>% filter(source == "Aggregate") %>% select(season, aggregate_bits = bits, aggregate_mae = mae), by = "season") %>%
    left_join(ref %>% filter(source == "Punters") %>% select(season, punters_bits = bits, punters_mae = mae), by = "season") %>%
    left_join(ref %>% filter(rank_bits == 1) %>% group_by(season) %>%
                summarise(best_bits = max(bits), best_source = first(source), .groups = "drop"), by = "season")

  cfgs <- c("combined", "vpv_venue", "vpv_state", "vpv_venue_state", "vpv_mae", "totals",
            "tails_gamma", "tails_invgamma", "dist_normal", "dist_gamma", "dist_invgamma",
            "vpv_team", "vpv_home_away", "p1b_totals", "p1b_final", "p1b_sims", "p1b_coherent")
  cfgs <- cfgs[vapply(cfgs, function(c) !is.null(tuning_json(c)), TRUE)]
  pnames <- c("k", "carry", "expansion", "mu_alpha", "mu_reset", "conv_alpha", "var_scale", "stretch",
              "k_final", "hga", "b_km", "b_tz", "b_rest", "v_exp", "conv_team_w", "conv_team_alpha",
              "vpv", "vpv_w", "vpv_n0", "vpv_decay", "tail_mix", "tail_shape")
  tuned <- purrr::map_dfc(setNames(cfgs, cfgs), function(cfg) {
    p <- tuned_params(cfg)
    vapply(pnames, function(n) {
      v <- p[[n]] %||% SR_PARAMS[[n]]
      if (is.numeric(v)) format(signif(v, 4)) else as.character(v)
    }, "")
  }) %>% mutate(param = pnames, .before = 1)
  objs <- purrr::map_dfr(cfgs, function(cfg) {
    j <- tuning_json(cfg)
    tibble(config = cfg, base = if (length(j$base)) j$base else "", objective = j$objective %||% "log_loss",
           tuned = paste(names(j$tuned), collapse = ", "),
           log_loss = j$log_loss, score_rmse = j$score_rmse %||% NA,
           score_logdens = j$score_logdens %||% NA, evals = j$evals, minutes = j$minutes)
  })

  lines <- c(
    "# Phase 1b (venue values, totals, distribution): generated results", "",
    sprintf("Generated by `scripts/model_v2/eval/run_shots_backtest.R report_1b` on %s. Walk-forward by round.", Sys.Date()),
    "Narrative and recommendation: `phase1b-venue-values.md`. Run names are defined in `RUNS_1B`;",
    "`combined` is the Phase 1 recommended backbone (`tuned_params(\"combined\")`), v1 = v1 Elo (preseason fix).", "",
    fmt_table(labels, 3), "",
    "## Scorecard by view", "", fmt_table(views, 3), "",
    "## Squiggle reference lines (Squiggle's own game counts)", "", fmt_table(sq_views, 2), "",
    "## Ablations (each a separate harness run; tuning objective on 2000-2016)", "",
    "`d_*_vs_comb`: held-out 2017-2026 difference vs Phase 1 combined, bootstrap by round, 90% interval.", "",
    fmt_table(abl, 3), "",
    "## Bootstrap vs Phase 1 combined and vs v1 (per-game differences, resampled by round, 90% intervals)", "",
    "`d_bits` = total bits difference over the view; `d_mae` = MAE difference (negative is better).", "",
    fmt_table(boot, 3), "",
    "## Residual ML layer on the Phase 1b backbones vs the backbone (bootstrap, 90% intervals)", "",
    fmt_table(boot_ml, 3), "",
    "## Home-margin bias by home team, 2017-2026 held out (mean predicted - actual margin, points)", "",
    fmt_table(hb_held, 2), "",
    "## Home-margin bias by home team, 2000-2016 (tuning window)", "", fmt_table(hb_tune, 2), "",
    "## Known biases at specific grounds, 2017-2026", "", fmt_table(venue_bias, 2), "",
    "## Overall biases (points; positive = predicted too high)", "",
    "`team_bias_rms`: games-weighted RMS spread of the per-home-team bias around its mean.", "",
    fmt_table(ob, 3), "",
    "## Total-score bias by season (predicted - actual total)", "", fmt_table(tot_season, 2), "",
    "## Total-score bias by month, 2012-2026", "", fmt_table(tot_month, 2), "",
    "## By season: Phase 1b final vs combined vs v1, with Squiggle reference lines", "",
    fmt_table(by_season, 2), "",
    "## Calibration, 2017-2026 (favourite's probability vs how often it won)", "", fmt_table(cal, 3), "",
    "## Distribution scores (from 4,000 samples a game)", "",
    "`crps_*`: CRPS in points; `ls_*`: -log kernel density (bw 3 points) at the actual value; lower is better for both. `pit_margin_tails`: share of margins outside the central 90% (should be 0.10).", "",
    fmt_table(dist, 4), "",
    "## Interval coverage of simulated scores", "", fmt_table(covg, 3), "",
    "## PIT deciles, 2012-2026 (each should be 0.10)", "", fmt_table(pit, 3), "",
    "## Simulated vs actual spread", "",
    "`actual_*_sd` is the RMS of (actual - predicted mean); `sim_*_sd` is the RMS of the per-game simulated SDs.", "",
    fmt_table(spread, 3), "",
    "## Tuned parameters (2000-2016)", "", fmt_table(tuned, 4), "",
    fmt_table(objs, 5)
  )
  for (ml in c(ML_1BC_JSON, ML_1B_JSON)) if (file.exists(ml)) {
    j <- jsonlite::read_json(ml, simplifyVector = TRUE)
    lines <- c(lines, "", paste0("## Residual ML layer on ", j$backbone,
                                 ": tuned hyper-parameters (season CV within 2000-2016)"), "",
               fmt_table(purrr::imap_dfr(j[setdiff(names(j), "backbone")], ~ tibble(engine = .y,
                 hyper = paste(names(.x$best), signif(unlist(.x$best), 4), sep = "=", collapse = ", "),
                 cv_mae = .x$cv_mae, backbone_cv_mae = .x$backbone_cv_mae)), 3))
  }
  writeLines(lines, path)
  invisible(list(views = views, boot = boot, abl = abl, hb_held = hb_held, ob = ob, dist = dist))
}
