# scripts/model_v2/eval/report_phase2.R
#
# Generated tables for Phase 2 (Layer B, lineups): docs/model-v2/phase2-results.md.
# Sourced by run_shots_backtest.R (runs, backtest_path(), bootstrap_vs(),
# fmt_table(), views_table()) after report_phase1b.R and report_phase1c.R
# (whose table helpers are reused). Run:
#   Rscript scripts/model_v2/eval/run_shots_backtest.R report_2

TUNE_2 <- 2013:2016
P2_RUNS <- c("p2_a", "p2_b1", "p2_b1_exp", "p2_b1_none", "p2_prod", "p2_b2", "p2_n4", "p2_n8", "p2_n16",
             "p2_wfbeta")   # p2_wfbeta: ⚑ diagnostic added after the held-out results
P2_REF_RUNS <- c("combined", "p1b_final", "p1c_final", "p1c_sims_wf")

load_runs_2 <- function() {
  runs <- c(P2_REF_RUNS, P2_RUNS)
  have <- runs[file.exists(vapply(runs, backtest_path, ""))]
  setNames(lapply(have, function(r) read_cache(backtest_path(r)) %>% filter(season %in% ALL)), have)
}

p2_views_table <- function(all) {
  v <- list(`2017-2026 (held out)` = HELD_OUT, `2021-2026 (recent)` = RECENT,
            `2013-2016 (tuning)` = TUNE_2, `2012-2026` = ALL)
  purrr::imap_dfr(v, function(s, nm) {
    all %>% filter(season %in% s) %>% group_by(model) %>% filter(all(s %in% season)) %>%
      group_modify(~ summarise_scores(.x)) %>% ungroup() %>% mutate(view = nm)
  }) %>% select(view, model, games, bits, mae, tips, log_loss, brier, any_of("score_rmse"))
}

write_results_2 <- function(path = here::here("docs", "model-v2", "phase2-results.md")) {
  source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"), local = TRUE)
  runs <- load_runs_2()
  v1 <- read_cache(v2_data_dir("backtests", "v1_2012_2026_round.parquet")) %>%
    filter(model == "v1 Elo (preseason fix)")
  rl <- all_runs()
  labels <- tibble(run = names(runs), model = vapply(runs, function(d) d$model[1], ""))
  rules <- p2_rules()
  b2j <- jsonlite::read_json(P2_B2_JSON, simplifyVector = TRUE)
  b2r <- choose_b2()
  lv <- jsonlite::read_json(LU_VALUES_JSON, simplifyVector = TRUE)
  lf <- load_lineup_features()
  n <- rules$lu_n
  lfd <- lf %>% transmute(game_id, dL = .data[[paste0("lu_named_", n, "_h")]] - .data[[paste0("lu_named_", n, "_a")]],
                          dL_exp = .data[[paste0("lu_exp_", n, "_h")]] - .data[[paste0("lu_exp_", n, "_a")]])

  all <- bind_rows(c(runs, list(v1 = v1 %>% filter(season %in% ALL))))
  views <- p2_views_table(all)
  tips <- load_squiggle()$tips
  sq_views <- bind_rows(squiggle_view_reference(tips, HELD_OUT), squiggle_view_reference(tips, RECENT))
  ref <- squiggle_reference(tips, seasons = HELD_OUT, top_n = 3)

  # ── Selection rules ──
  fb <- function(b) sprintf("%+.5f [%+.5f, %+.5f] nats/game (%+.1f bits)", b$gain, b$lo, b$hi, b$gain_bits)
  rules_tbl <- tibble(
    rule = c("value parameters (2012-2016 player-level)", "typical-22 window N",
             "F: form with lineups (p2_b1_form vs p2_b1_noform)", "F: form without lineups (p1c_final vs fast = none)",
             "L: B1 vs Layer A (2013-2016)", "level (ii): expected lineup", "level (iii): no lineup",
             "B2 vs its base (harness, 2014-2016)", "B1 vs Layer A (harness, 2014-2016)", "shipped Layer B"),
    result = c(sprintf("d = %.2f, n0 = %g, r = %.2f", lv$chosen$d, lv$chosen$n0, lv$chosen$r),
               sprintf("N = %d (2013-2016 log loss: %s)", n, paste(sprintf("N%d %.5f", LU_N_GRID,
                 vapply(paste0("p2_n", LU_N_GRID), tuned_loss, 0)), collapse = ", ")),
               fb(rules$boot_form_b1), fb(rules$boot_form_a), fb(rules$boot_b1_vs_a),
               sprintf("log loss %.5f (expected) vs %.5f (none)", rules$ll_2013_2016$b1_expected, rules$ll_2013_2016$b1_none),
               sprintf("B1 backbone with no lineup %.5f vs Layer A %.5f", rules$ll_2013_2016$b1_none, rules$ll_2013_2016$layer_a),
               fb(b2r$b2), fb(b2r$b1_harness), b2r$ship),
    adopted = c("", "", rules$b1_form, rules$a_form, rules$adopt_b1, rules$level2, rules$level3,
                b2r$b2$adopt, b2r$b1_harness$adopt, ""))

  # ── Bootstraps ──
  bvs <- function(r, base, nm) bind_rows(bootstrap_vs(runs[[r]], base, HELD_OUT), bootstrap_vs(runs[[r]], base, RECENT),
                                         bootstrap_vs(runs[[r]], base, ALL), bootstrap_vs(runs[[r]], base, TUNE_2)) %>%
    mutate(run = r, vs = nm, .before = 1)
  boot_runs <- intersect(setdiff(P2_RUNS, "p2_b1_none"), names(runs))
  boot <- bind_rows(lapply(boot_runs, function(r) bind_rows(
    if (r != "p2_a") bvs(r, runs$p2_a, "p2_a"), bvs(r, runs$p1c_final, "p1c_final"),
    bvs(r, runs$p1b_final, "p1b_final"), bvs(r, v1, "v1"))))
  boot_ref <- bind_rows(bvs("p1c_final", v1, "v1"), bvs("p1b_final", v1, "v1"), bvs("p1c_sims_wf", v1, "v1"))

  # ── Fallback levels ──
  lvl_runs <- intersect(c("p2_b1", "p2_b1_exp", "p2_b1_none", "p2_prod", "p2_a"), names(runs))
  levels <- purrr::map_dfr(lvl_runs, function(r) {
    s <- function(ss) summarise_scores(runs[[r]] %>% filter(season %in% ss))
    ho <- s(HELD_OUT); re <- s(RECENT); tu <- s(TUNE_2)
    b <- bootstrap_vs(runs[[r]], runs$p2_a, HELD_OUT); br <- bootstrap_vs(runs[[r]], runs$p2_a, RECENT)
    tibble(run = r, level = c(p2_b1 = "(i) named", p2_b1_exp = "(ii) expected", p2_b1_none = "(iii) none, B1 backbone",
                              p2_prod = "chain (i) > (ii) > (iii)", p2_a = "Layer A")[[r]],
           tune_bits = tu$bits, held_bits = ho$bits, held_mae = ho$mae, recent_bits = re$bits, recent_mae = re$mae,
           d_bits_held = if (r == "p2_a") NA else b$d_bits, lo = if (r == "p2_a") NA else b$bits_lo,
           hi = if (r == "p2_a") NA else b$bits_hi, d_mae_held = if (r == "p2_a") NA else b$d_mae,
           d_bits_recent = if (r == "p2_a") NA else br$d_bits, d_mae_recent = if (r == "p2_a") NA else br$d_mae)
  })
  src <- if ("lineup_source" %in% names(runs$p2_prod %||% tibble())) runs$p2_prod %>%
    mutate(view = if_else(season %in% HELD_OUT, "2017-2026", "2012-2016")) %>% count(view, lineup_source) else NULL
  same_none <- if (all(c("p2_b1_none", "p2_a") %in% names(runs)))
    identical(runs$p2_b1_none %>% arrange(game_id) %>% pull(prob_home), runs$p2_a %>% arrange(game_id) %>% pull(prob_home)) else NA

  # ── Ablations ──
  abl <- purrr::map_dfr(intersect(c(P2_REF_RUNS, P2_RUNS), names(runs)), function(r) {
    s <- function(ss) summarise_scores(runs[[r]] %>% filter(season %in% ss))
    ho <- s(HELD_OUT); re <- s(RECENT); tu <- s(TUNE_2)
    b <- if (r == "p2_a") NULL else bootstrap_vs(runs[[r]], runs$p2_a, HELD_OUT)
    br <- if (r == "p2_a") NULL else bootstrap_vs(runs[[r]], runs$p2_a, RECENT)
    cfg <- rl[[r]]$config %||% (if (r == "p2_wfbeta") "⚑ diagnostic" else "")
    cfg <- if (is.function(cfg)) cfg() else cfg
    tibble(run = r, config = cfg, tune_bits = tu$bits, tune_log_loss = sprintf("%.5f", tu$log_loss),
           held_bits = ho$bits, held_mae = ho$mae, held_score_rmse = ho$score_rmse,
           recent_bits = re$bits, recent_mae = re$mae,
           d_bits_held = b$d_bits %||% NA, bits_lo = b$bits_lo %||% NA, bits_hi = b$bits_hi %||% NA,
           d_mae_held = b$d_mae %||% NA, d_bits_recent = br$d_bits %||% NA, d_mae_recent = br$d_mae %||% NA)
  })

  # ── By size of |L_home - L_away| ──
  grp_L <- lfd %>% transmute(game_id, group = as.character(cut(abs(dL), c(-Inf, 4, 8, 12, Inf),
                                                   labels = c("|dL| < 4", "4-8", "8-12", "12+")))) %>%
    mutate(group = coalesce(group, "no lineup"))
  by_L <- bind_rows(lapply(intersect(c("p2_b1", "p2_b2", "p2_prod"), names(runs)), function(r) bind_rows(
    paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), runs$p2_a, grp_L) %>% mutate(view = "2017-2026", vs = "p2_a"),
    paired_by_group(runs[[r]] %>% filter(season %in% RECENT), runs$p2_a, grp_L) %>% mutate(view = "2021-2026", vs = "p2_a"),
    paired_by_group(runs[[r]] %>% filter(season %in% TUNE_2), runs$p2_a, grp_L) %>% mutate(view = "2013-2016", vs = "p2_a"),
    paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), runs$p1c_final, grp_L) %>% mutate(view = "2017-2026", vs = "p1c_final")) %>%
    mutate(run = r, .before = 1))) %>% relocate(view, vs, .after = run)

  # ── Round 1 and early rounds ──
  rk <- runs$p2_a %>% transmute(game_id, group = case_when(
    round_number <= 1 & !is_final ~ "first round (R0-R1)", round_number <= 4 & !is_final ~ "rounds 2-4",
    round_number <= 8 & !is_final ~ "rounds 5-8", TRUE ~ "later rounds and finals"))
  early <- bind_rows(lapply(intersect(c("p2_b1", "p2_b1_exp", "p2_b2", "p2_prod"), names(runs)), function(r) bind_rows(
    paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), runs$p2_a, rk) %>% mutate(view = "2017-2026", vs = "p2_a"),
    paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), runs$p1c_final, rk) %>% mutate(view = "2017-2026", vs = "p1c_final"),
    paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), v1, rk) %>% mutate(view = "2017-2026", vs = "v1"),
    paired_by_group(runs[[r]] %>% filter(season %in% TUNE_2), runs$p2_a, rk) %>% mutate(view = "2013-2016", vs = "p2_a")) %>%
    mutate(run = r, .before = 1))) %>% relocate(view, vs, .after = run)
  early_lvl <- runs$p2_b1 %>% inner_join(rk, by = "game_id") %>% filter(season %in% HELD_OUT) %>%
    left_join(lfd, by = "game_id") %>% group_by(group) %>%
    summarise(games = n(), sd_dL = sd(dL, na.rm = TRUE), mean_abs_lu_term_pts = mean(abs(lu_term)) * 3.6,
              .groups = "drop")

  # ── Home bias at the known grounds ──
  bias_runs <- intersect(c("p1b_final", "p1c_final", "p2_a", "p2_b1", "p2_b1_exp", "p2_b2"), names(runs))
  venue_bias <- purrr::imap_dfr(runs[bias_runs], function(d, r) {
    d %>% filter(season %in% HELD_OUT,
                 (home_team %in% c("West Coast", "Fremantle") & venue == "Perth Stadium") |
                   (home_team == "Geelong" & venue == "Kardinia Park") | home_team == "Carlton") %>%
      mutate(group = case_when(home_team == "Carlton" ~ "Carlton (all home games)",
                               TRUE ~ paste(home_team, "at", venue))) %>%
      group_by(group) %>% summarise(games = n(), bias = mean(pred_margin - margin), .groups = "drop") %>%
      mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias)
  wa_away <- purrr::imap_dfr(runs[bias_runs], function(d, r) {
    d %>% filter(season %in% HELD_OUT, away_team %in% c("West Coast", "Fremantle")) %>%
      group_by(group = paste(away_team, "away")) %>%
      summarise(games = n(), bias = mean(pred_margin - margin), .groups = "drop") %>% mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias)
  hb_held <- home_bias_table(runs, bias_runs, HELD_OUT)

  # ── By season ──
  sel <- intersect(c("p2_b1", "p2_b2", "p2_prod", "p2_a", "p1c_final", "p1b_final", "combined"), names(runs))
  by_season <- bind_rows(c(runs[sel], list(v1 = v1))) %>% filter(season %in% ALL) %>%
    mutate(run = case_when(model == v1$model[1] ~ "v1", TRUE ~ labels$run[match(model, labels$model)])) %>%
    group_by(season, run) %>% group_modify(~ summarise_scores(.x)) %>% ungroup() %>%
    select(season, run, bits, mae) %>%
    tidyr::pivot_wider(names_from = run, values_from = c(bits, mae)) %>%
    left_join(ref %>% filter(source == "Aggregate") %>% select(season, aggregate_bits = bits, aggregate_mae = mae), by = "season") %>%
    left_join(ref %>% filter(source == "Punters") %>% select(season, punters_bits = bits), by = "season") %>%
    left_join(ref %>% filter(rank_bits == 1) %>% group_by(season) %>%
                summarise(best_bits = max(bits), best_source = first(source), .groups = "drop"), by = "season")

  # ── Diagnostic ⚑ (descriptive, no choice is made from it): realised slope of
  #    Layer A's margin residual on dL by season, against the slope B1 applies
  slope <- runs$p2_a %>% select(game_id, season, margin, mean_margin) %>% inner_join(lfd, by = "game_id") %>%
    inner_join(runs$p2_b1 %>% select(game_id, lu_term, bits_b1 = bits), by = "game_id") %>%
    inner_join(runs$p2_a %>% select(game_id, bits_a = bits), by = "game_id") %>%
    mutate(resid = margin - mean_margin) %>%
    group_by(season) %>%
    summarise(games = n(), sd_dL = sd(dL, na.rm = TRUE),
              slope_pts_per_rp = unname(coef(lm(resid ~ dL))[2]),
              applied_pts_per_rp = unname(coef(lm(I(lu_term) ~ 0 + dL))[1]) * 3.6,
              cor = cor(resid, dL, use = "complete"), d_bits_b1 = sum(bits_b1 - bits_a), .groups = "drop")

  wfb <- if (file.exists(v2_data_dir("tuning", "shots_p2_wfbeta.json"))) {
    j <- jsonlite::read_json(v2_data_dir("tuning", "shots_p2_wfbeta.json"), simplifyVector = TRUE)
    tibble(season = as.integer(names(j$beta_by_season)), beta_lu = unlist(j$beta_by_season)) %>%
      left_join(slope %>% select(season, slope_pts_per_rp, d_bits_b1), by = "season") %>%
      left_join(runs$p2_wfbeta %>% inner_join(runs$p2_a %>% select(game_id, bits_a = bits), by = "game_id") %>%
                  group_by(season) %>% summarise(d_bits_wfbeta = sum(bits - bits_a), .groups = "drop"), by = "season")
  } else NULL

  # ── Calibration and distribution ──
  cal_runs <- intersect(c("p1c_final", "p2_a", "p2_b1", "p2_b2", "p2_prod"), names(runs))
  cal <- bind_rows(c(runs[cal_runs], list(v1 = v1))) %>% filter(season %in% HELD_OUT) %>%
    group_by(model) %>% group_modify(~ calibration_table(.x)) %>% ungroup()
  dist_runs <- intersect(c("p1c_sims_wf", "p2_a", "p2_b1", "p2_b1_exp", "p2_prod", "p2_b2"), names(runs))
  dist <- bind_rows(dist_table(runs, dist_runs, TUNE_2, "2013-2016 (tuning)"),
                    dist_table(runs, dist_runs, HELD_OUT, "2017-2026 (held out)"),
                    dist_table(runs, dist_runs, RECENT, "2021-2026 (recent)"))
  covg <- coverage_table_1b(runs, dist_runs)
  pit <- pit_table_1b(runs, intersect(c("p2_a", "p2_b1", "p2_b2"), names(runs)))
  spread <- spread_table(runs, dist_runs)

  # ── Tuned parameters and the value analysis ──
  cfgs <- c("p1c_final", "p2_n4", "p2_n8", "p2_n16", "p2_b1_form", "p2_b1_noform", "p2_b1_exp")
  cfgs <- cfgs[vapply(cfgs, function(c) !is.null(tuning_json(c)), TRUE)]
  pnames <- c("lineup", "lu_n", "beta_lu", "beta_lu_exp", "fast", "fast_k", "fast_decay", "fast_carry",
              "k", "carry", "hga", "vpv", "vpv_w", "var_scale", "b_short_travel", "mu_season")
  tuned <- purrr::map_dfc(setNames(cfgs, cfgs), function(cfg) {
    p <- tuned_params(cfg)
    vapply(pnames, function(nm) { v <- p[[nm]] %||% SR_PARAMS[[nm]]
      if (is.numeric(v)) format(signif(v, 4)) else as.character(v) }, "")
  }) %>% mutate(param = pnames, .before = 1)
  objs <- purrr::map_dfr(cfgs, function(cfg) {
    j <- tuning_json(cfg)
    tibble(config = cfg, base = if (length(j$base)) j$base else "", seasons = paste(j$seasons, collapse = "-"),
           n_tuned = length(j$tuned), log_loss = j$log_loss, start_loss = j$start_loss %||% NA, evals = j$evals)
  })
  vgrid <- tibble::as_tibble(lv$grid) %>% tidyr::pivot_wider(names_from = n0, values_from = wmse, id_cols = d,
                                                             names_prefix = "n0=")
  source(here::here("scripts", "model_v2", "eval", "lineup_analysis.R"), local = TRUE)
  lres <- lineup_residual_table(lf)
  b2_tbl <- purrr::map_dfr(c("xgboost", "glmnet"), function(e) tibble(engine = e,
    hyper = paste(names(b2j[[e]]$best), signif(unlist(b2j[[e]]$best), 4), sep = "=", collapse = ", "),
    cv_mae = b2j[[e]]$cv_mae, backbone_cv_mae = b2j[[e]]$backbone_cv_mae))

  lines <- c(
    "# Phase 2 (Layer B, lineups): generated results", "",
    sprintf("Generated by `scripts/model_v2/eval/run_shots_backtest.R report_2` on %s. Walk-forward by round.", Sys.Date()),
    "Narrative and recommendation: `phase2-layer-b.md`. Runs are defined in `RUNS_2` (2012-2026, walk-forward width",
    "`width_wf = 10`). `p2_a` is the Layer A backbone chosen by rule F; `p1c_final`, `p1b_final` and `combined` are",
    "the Phase 1 runs; v1 = v1 Elo (preseason fix). 2012 is burn-in for player values, 2013-2016 the tuning window.",
    "Intervals: 90%, bootstrap by round (B = 5,000).", "",
    fmt_table(labels, 3), "",
    "## Selection rules (2013-2016)", "",
    "Gains are per-game log loss (nats; positive = the candidate is better), with the round-block bootstrap 10%-90% range; adopted if the 10% bound is above 0.", "",
    fmt_table(rules_tbl, 5), "",
    "## Scorecard by view", "", fmt_table(views, 3), "",
    "## Squiggle reference lines (Squiggle's own game counts)", "", fmt_table(sq_views, 2), "",
    "## Fallback levels", "",
    "Each level is its own harness run; differences are against `p2_a` (Layer A). The history always uses the lineups that played; only the predicted round's lineup changes.", "",
    fmt_table(levels, 3), "",
    sprintf("Level (iii) run identical to Layer A (`p2_b1_none` vs `p2_a`, every prob_home): %s.", same_none), "",
    if (!is.null(src)) c("Lineup source used by the production chain (`p2_prod`):", "", fmt_table(src, 0), "") else NULL,
    "## Bootstrap: per-game bits and absolute error", "",
    "`d_bits`: total bits difference over the view (run - vs; positive is better). `d_mae`: mean absolute-error difference (negative is better).", "",
    fmt_table(boot, 3), "", fmt_table(boot_ref, 3), "",
    "## Ablations (each a separate harness run)", "",
    "`d_*`: difference vs `p2_a`. `p2_n*` are lineups on top of `p1c_final` unchanged (form kept), beta alone tuned, by typical-22 window.", "",
    fmt_table(abl, 3), "",
    "## By size of |L_home - L_away| (named level, rating points)", "",
    "Paired differences (run - vs) by game group: bits total, MAE mean.", "", fmt_table(by_L, 3), "",
    "## Round 1 and early rounds", "",
    "\"first round\" is Round 1 (with the Opening Round, Round 0, from 2024).", "",
    fmt_table(early, 3), "", "Size of the lineup term by group, held out (`p2_b1`; points = shots x 3.6):", "",
    fmt_table(early_lvl, 3), "",
    "## Home-margin bias at the known grounds, 2017-2026 (mean predicted - actual, points)", "",
    fmt_table(venue_bias, 2), "", fmt_table(wa_away, 2), "",
    "### By home team, 2017-2026", "", fmt_table(hb_held, 2), "",
    "## By season, with Squiggle reference lines", "", fmt_table(by_season, 2), "",
    "## Diagnostic ⚑: realised lineup slope by season", "",
    "Descriptive only, added after the held-out results were seen; nothing was chosen from it. `slope_pts_per_rp`: regression of `p2_a`'s margin residual on dL (named, rating points). `applied_pts_per_rp`: what B1 applies (beta x 3.6 points per shot, approximately).", "",
    fmt_table(slope, 3), "",
    if (!is.null(wfb)) c("### ⚑ Walk-forward beta (`p2_wfbeta`, diagnostic)", "",
      "B1 with beta re-fitted at each season start on the trailing four seasons (2012 on), fast-path log loss. Added after the held-out results were seen; not a candidate. `d_bits_*`: vs `p2_a` that season.", "",
      fmt_table(wfb, 3), "") else NULL,
    "## Calibration, 2017-2026 (favourite's probability vs how often it won)", "", fmt_table(cal, 3), "",
    "## Distribution scores (4,000 samples a game)", "", fmt_table(dist, 4), "",
    "## Interval coverage of simulated scores", "", fmt_table(covg, 3), "",
    "## PIT deciles, 2012-2026 (each should be 0.10)", "", fmt_table(pit, 3), "",
    "## Simulated vs actual spread", "", fmt_table(spread, 3), "",
    "## Player values: 2012-2016 analysis (`lineup_analysis.R`)", "",
    sprintf("Replacement rate r = %.2f rating points per full game (debutants' first 10 games, %d player-games, 2013-2016; league rate %.2f). Chosen: d = %.2f, n0 = %g.",
            lv$chosen$r, lv$debutant_games, lv$league_rate, lv$chosen$d, lv$chosen$n0), "",
    "TOG-weighted squared error of the next-game rate, 2013-2016:", "", fmt_table(vgrid, 2), "",
    "Lineup delta against `p1c_final`'s margin residual, 2013-2016 (descriptive):", "", fmt_table(lres, 3), "",
    "## B2: residual layer tuning (season CV, assess 2014-2016)", "", fmt_table(b2_tbl, 3), "",
    sprintf("Engine used: %s. Features: %s.", b2j$engine, paste(c("exp_margin", "dL", "dtop5", "dkey", "druck", "dmid", "dgen",
                                                                 "nchg_h", "nchg_a", "ndeb_h", "ndeb_a"), collapse = ", ")), "",
    "## Tuned parameters (2013-2016)", "", fmt_table(tuned, 4), "", fmt_table(objs, 5)
  )
  writeLines(lines, path)
  invisible(list(views = views, boot = boot, levels = levels, abl = abl, by_L = by_L, early = early,
                 venue_bias = venue_bias, by_season = by_season, slope = slope, rules = rules_tbl,
                 cal = cal, dist = dist, covg = covg, src = src))
}
