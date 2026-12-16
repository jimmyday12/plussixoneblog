# scripts/model_v2/eval/report_phase1c.R
#
# Generated tables for Phase 1c (Layer A backbone): docs/model-v2/phase1c-results.md.
# Sourced by run_shots_backtest.R (which defines the runs, backtest_path(),
# bootstrap_vs(), fmt_table(), views_table()) after report_phase1b.R (whose
# table helpers are reused). Run:
#   Rscript scripts/model_v2/eval/run_shots_backtest.R report_1c

P1C_RUNS <- c("form", "form_margin", "form_vpv", "hga_drift", "hga_scale", "hga_reset_diag",
              "rest_short", "rest_bye", "rest_cum", "rest_travel", "rest_all",
              "totals_month", "width_3", "width_5", "width_10",
              "p1c_final", "p1c_sims", "p1c_sims_wf",
              "p1c_no_form", "p1c_no_hga", "p1c_no_rest", "p1c_no_month")

load_runs_1c <- function() {
  runs <- c("combined", "p1b_final", "p1b_sims", P1C_RUNS)
  have <- runs[file.exists(vapply(runs, backtest_path, ""))]
  setNames(lapply(have, function(r) read_cache(backtest_path(r))), have)
}

# Team-level rows (each game twice) with the schedule features.
team_rows <- function(d, sch) {
  side <- function(home) d %>% transmute(game_id, season, round_number,
                                         team = if (home) home_team else away_team,
                                         resid = if (home) margin - mean_margin else mean_margin - margin)
  bind_rows(side(TRUE), side(FALSE)) %>%
    left_join(sch %>% select(game_id, team, brk, hours_rest, team_bye, post_bye, n_short3, short_travel),
              by = c("game_id", "team")) %>%
    mutate(block = paste(season, round_number))
}

# Game-level paired differences (run - base) by a game grouping, with
# round-block bootstrap intervals: total bits and mean absolute error.
paired_by_group <- function(a, b, groups, B = 2000, seed = 2027) {
  d <- inner_join(a %>% select(game_id, season, round_number, bits, abs_err),
                  b %>% select(game_id, bits_b = bits, abs_err_b = abs_err), by = "game_id") %>%
    inner_join(groups, by = "game_id") %>%
    mutate(block = paste(season, round_number), db = bits - bits_b, de = abs_err - abs_err_b)
  purrr::map_dfr(split(d, d$group), function(x) {
    blk <- x %>% group_by(block) %>% summarise(db = sum(db), de = sum(de), n = n(), .groups = "drop")
    set.seed(seed)
    bs <- replicate(B, { i <- sample.int(nrow(blk), replace = TRUE)
      c(sum(blk$db[i]) * nrow(x) / sum(blk$n[i]), sum(blk$de[i]) / sum(blk$n[i])) })
    tibble(group = x$group[1], games = nrow(x), d_bits = sum(x$db),
           bits_lo = quantile(bs[1, ], 0.05), bits_hi = quantile(bs[1, ], 0.95),
           d_mae = mean(x$de), mae_lo = quantile(bs[2, ], 0.05), mae_hi = quantile(bs[2, ], 0.95))
  })
}

write_results_1c <- function(path = here::here("docs", "model-v2", "phase1c-results.md")) {
  source(here::here("scripts", "model_v2", "eval", "rest_analysis.R"), local = TRUE)
  runs <- load_runs_1c()
  base <- runs$p1b_final
  v1 <- read_cache(v2_data_dir("backtests", "v1_2012_2026_round.parquet")) %>%
    filter(model == "v1 Elo (preseason fix)")
  rl <- all_runs()
  labels <- tibble(run = names(runs), model = vapply(runs, function(d) d$model[1], ""),
                   config = vapply(names(runs), function(r) rl[[r]]$config %||% "", ""))

  all <- bind_rows(c(runs, list(v1 = v1)))
  views <- views_table(all)
  tips <- load_squiggle()$tips
  sq_views <- bind_rows(squiggle_view_reference(tips, HELD_OUT), squiggle_view_reference(tips, RECENT))
  ref <- squiggle_reference(tips, seasons = HELD_OUT, top_n = 3)

  # ── Selection rules (all on 2000-2016) ──
  fo <- choose_form(); hg <- choose_hga(); re <- choose_rest(); tt <- choose_totals()
  wc <- if (file.exists(WIDTH_JSON)) width_choice() else NULL
  tl <- function(...) tryCatch(tuned_loss(...), error = function(e) NA_real_)
  rules <- tibble(
    experiment = c("1 form", "1 form vs VPV", "2 home advantage", "3 rest", "4 totals profile", "5 width"),
    candidate = c(fo$config, if (isTRUE(fo$keep_vpv)) "keep vpv_state" else "form replaces vpv_state",
                  hg$config, re$config, tt$config,
                  if (!is.null(wc)) paste0("trailing ", wc$window, " seasons") else NA),
    criterion = c(sprintf("log loss %.5f vs p1b_final %.5f (needs < -%g)", min(tl(fo$config), tl("form_vpv"), na.rm = TRUE),
                          tl("p1b_final"), ADOPT_LL),
                  sprintf("form_vpv %.5f vs %s %.5f", tl("form_vpv"),
                          best_tuned(c("form", "form_margin")), tl(best_tuned(c("form", "form_margin")))),
                  sprintf("log loss %.5f vs %.5f", tl(hg$config), tl("p1b_final")),
                  sprintf("log loss %.5f vs %.5f", tl(re$config), tl("p1b_final")),
                  sprintf("score RMSE %.4f vs %.4f (needs < -%g)", tl("totals_month", "score_rmse"),
                          tl("p1b_final", "score_rmse"), ADOPT_RMSE),
                  if (!is.null(wc)) sprintf("score logdens %s vs fixed 1.095: %.5f",
                                            paste(names(wc$logdens), round(unlist(wc$logdens), 5), sep = ": ", collapse = ", "),
                                            wc$fixed_logdens) else NA),
    adopted = c(fo$adopt, if (isTRUE(fo$adopt)) !fo$keep_vpv else NA, hg$adopt, re$adopt, tt$adopt, wc$adopt %||% NA))

  # ── Bootstrap vs p1b_final and v1 ──
  boot_runs <- intersect(P1C_RUNS, names(runs))
  boot <- bind_rows(lapply(boot_runs, function(r) {
    bind_rows(
      bind_rows(bootstrap_vs(runs[[r]], base, HELD_OUT), bootstrap_vs(runs[[r]], base, RECENT),
                bootstrap_vs(runs[[r]], base, ALL)) %>% mutate(vs = "p1b_final"),
      bind_rows(bootstrap_vs(runs[[r]], v1, HELD_OUT), bootstrap_vs(runs[[r]], v1, RECENT),
                bootstrap_vs(runs[[r]], v1, ALL)) %>% mutate(vs = "v1")) %>%
      mutate(run = r, .before = 1)
  })) %>% relocate(vs, .after = run)
  boot_base <- bind_rows(lapply(c("p1b_final", "combined"), function(r) {
    bind_rows(bootstrap_vs(runs[[r]], v1, HELD_OUT), bootstrap_vs(runs[[r]], v1, RECENT),
              bootstrap_vs(runs[[r]], v1, ALL)) %>% mutate(run = r, vs = "v1", .before = 1)
  }))

  # ── Ablation table ──
  abl_runs <- intersect(c("combined", "p1b_final", P1C_RUNS), names(runs))
  abl <- purrr::map_dfr(abl_runs, function(r) {
    j <- tuning_json(rl[[r]]$config)
    s <- function(ss) summarise_scores(runs[[r]] %>% filter(season %in% ss))
    ho <- s(HELD_OUT); re_ <- s(RECENT); tu <- s(TUNE_SEASONS)
    b <- if (r == "p1b_final") NULL else bootstrap_vs(runs[[r]], base, HELD_OUT)
    br <- if (r == "p1b_final") NULL else bootstrap_vs(runs[[r]], base, RECENT)
    ov <- rl[[r]]$overrides
    ov <- if (is.function(ov)) tryCatch(ov(), error = function(e) NULL) else ov
    tibble(run = r, objective = j$objective %||% "log_loss",
           overrides = if (length(ov)) paste(names(ov), unlist(ov), sep = "=", collapse = ", ") else "",
           tune_log_loss = sprintf("%.5f", tu$log_loss), tune_score_rmse = sprintf("%.3f", tu$score_rmse),
           held_bits = ho$bits, held_mae = ho$mae, held_score_rmse = ho$score_rmse,
           recent_bits = re_$bits, recent_mae = re_$mae,
           d_bits_held = b$d_bits %||% NA, bits_lo = b$bits_lo %||% NA, bits_hi = b$bits_hi %||% NA,
           d_mae_held = b$d_mae %||% NA, mae_lo = b$mae_lo %||% NA, mae_hi = b$mae_hi %||% NA,
           d_bits_recent = br$d_bits %||% NA, d_mae_recent = br$d_mae %||% NA)
  })

  # ── Home advantage ──
  bias_runs <- intersect(c("p1b_final", "hga_drift", "hga_scale", "hga_reset_diag", "form", "form_margin", "p1c_final", "p1c_no_hga"),
                         names(runs))
  hb_held <- home_bias_table(runs, bias_runs, HELD_OUT)
  hb_tune <- home_bias_table(runs, bias_runs, TUNE_SEASONS)
  ob <- overall_bias_table(runs, intersect(c("combined", "p1b_final", "hga_drift", "hga_scale", "form",
                                              "totals_month", "p1c_final"), names(runs)))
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
  hga_path <- purrr::imap_dfr(runs[intersect(c("hga_drift", "hga_scale", "hga_reset_diag", "p1c_final"), names(runs))],
                              function(d, r) {
    if (!"hadj" %in% names(d)) return(NULL)
    d %>% filter(season %in% 2000:2026) %>% group_by(season) %>%
      summarise(hadj = mean(hadj), hscale = mean(hscale),
                home_bias = mean(pred_margin - margin), .groups = "drop") %>% mutate(run = r)
  })
  if (nrow(hga_path)) hga_path <- hga_path %>%
    tidyr::pivot_wider(names_from = run, values_from = c(hadj, hscale, home_bias))
  bias_season <- purrr::imap_dfr(runs[intersect(c("p1b_final", "hga_drift", "hga_scale", "hga_reset_diag", "p1c_final"), names(runs))],
                                 function(d, r) d %>% filter(season %in% 2000:2026) %>% group_by(season) %>%
                                   summarise(bias = mean(pred_margin - margin), .groups = "drop") %>% mutate(run = r)) %>%
    tidyr::pivot_wider(names_from = run, values_from = bias, names_prefix = "home_bias_")

  # ── Totals ──
  tot_runs <- intersect(c("p1b_final", "totals_month", "p1c_final", "p1c_no_month"), names(runs))
  month_tab <- function(ss) purrr::imap_dfr(runs[tot_runs], function(d, r) {
    d %>% filter(season %in% ss) %>% mutate(month = pmin(pmax(as.integer(format(date, "%m")), 3L), 9L)) %>%
      group_by(month) %>%
      summarise(games = n(), bias = mean(pred_home_score + pred_away_score - home_points - away_points),
                .groups = "drop") %>% mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias, names_prefix = "total_bias_")
  tot_month_all <- month_tab(ALL); tot_month_held <- month_tab(HELD_OUT); tot_month_tune <- month_tab(TUNE_SEASONS)
  tot_season <- purrr::imap_dfr(runs[tot_runs], function(d, r) {
    d %>% filter(season %in% 2000:2026) %>% group_by(season) %>%
      summarise(bias = mean(pred_home_score + pred_away_score - home_points - away_points),
                .groups = "drop") %>% mutate(run = r)
  }) %>% tidyr::pivot_wider(names_from = run, values_from = bias, names_prefix = "total_bias_")
  month_prof <- if (!is.null(tuning_json("totals_month"))) {
    pp <- tuned_params("totals_month"); pf <- if ("p1c_final" %in% names(runs)) tuned_params("p1c_final") else list()
    tibble(month = 3:9,
           totals_month = vapply(3:9, function(k) pp[[paste0("mu_m", k)]] %||% 0, 0),
           p1c_final = vapply(3:9, function(k) if ((pf$mu_season %||% "none") == "month")
             pf[[paste0("mu_m", k)]] %||% 0 else NA_real_, 0))
  } else NULL

  # ── Rest / fatigue ──
  rt <- rest_tables()
  rest_desc <- rt[setdiff(names(rt), c("residuals", "regression"))]
  sch <- sr_schedule_features()
  rest_runs <- intersect(c("p1b_final", re$config, "p1c_final"), names(runs))
  held_bucket <- purrr::imap_dfr(runs[rest_runs], function(d, r) {
    tr <- team_rows(d %>% filter(season %in% HELD_OUT), sch)
    group_mean_ci(tr %>% mutate(pred = 0), break_bucket(brk)) %>% select(-mean_pred) %>% mutate(run = r, .before = 1)
  })
  held_hours <- purrr::imap_dfr(runs[rest_runs], function(d, r) {
    tr <- team_rows(d %>% filter(season %in% HELD_OUT), sch)
    group_mean_ci(tr %>% mutate(pred = 0), hours_bucket(hours_rest)) %>% select(-mean_pred) %>% mutate(run = r, .before = 1)
  })
  held_other <- purrr::imap_dfr(runs[rest_runs], function(d, r) {
    tr <- team_rows(d %>% filter(season %in% HELD_OUT), sch) %>% filter(!is.na(brk))
    bind_rows(group_mean_ci(tr %>% mutate(pred = 0), if_else(team_bye, "after a team bye", "no team bye")),
              group_mean_ci(tr %>% mutate(pred = 0), paste0("short breaks in last 3: ", n_short3)),
              group_mean_ci(tr %>% mutate(pred = 0), if_else(short_travel, "short after interstate", "not"))) %>%
      select(-mean_pred) %>% mutate(run = r, .before = 1)
  })
  hsch <- sch %>% select(game_id, team, brk)
  game_bucket <- base %>% select(game_id, home_team, away_team) %>%
    left_join(hsch %>% rename(home_team = team, hb = brk), by = c("game_id", "home_team")) %>%
    left_join(hsch %>% rename(away_team = team, ab = brk), by = c("game_id", "away_team")) %>%
    transmute(game_id, group = as.character(break_bucket(pmin(hb, ab)))) %>%
    mutate(group = coalesce(group, "round 1 / no break"))
  game_diff <- base %>% select(game_id, home_team, away_team) %>%
    left_join(hsch %>% rename(home_team = team, hb = brk), by = c("game_id", "home_team")) %>%
    left_join(hsch %>% rename(away_team = team, ab = brk), by = c("game_id", "away_team")) %>%
    transmute(game_id, group = case_when(is.na(hb) | is.na(ab) ~ "round 1 / no break",
                                         abs(hb - ab) >= 3 ~ "|break diff| >= 3",
                                         abs(hb - ab) >= 1 ~ "|break diff| 1-2",
                                         TRUE ~ "same break"))
  paired_rest <- bind_rows(lapply(setdiff(rest_runs, "p1b_final"), function(r) {
    bind_rows(paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), base, game_bucket) %>%
                mutate(grouping = "shorter break of the two"),
              paired_by_group(runs[[r]] %>% filter(season %in% HELD_OUT), base, game_diff) %>%
                mutate(grouping = "break difference")) %>%
      mutate(run = paste(r, "- p1b_final"), .before = 1)
  }))

  # ── By season ──
  sel <- intersect(c("p1c_final", "p1b_final", "combined"), names(runs))
  by_season <- bind_rows(c(runs[sel], list(v1 = v1))) %>% filter(season %in% ALL) %>%
    mutate(run = case_when(model == v1$model[1] ~ "v1", TRUE ~ labels$run[match(model, labels$model)])) %>%
    group_by(season, run) %>% group_modify(~ summarise_scores(.x)) %>% ungroup() %>%
    select(season, run, bits, mae) %>%
    tidyr::pivot_wider(names_from = run, values_from = c(bits, mae)) %>%
    left_join(ref %>% filter(source == "Aggregate") %>% select(season, aggregate_bits = bits, aggregate_mae = mae), by = "season") %>%
    left_join(ref %>% filter(source == "Punters") %>% select(season, punters_bits = bits, punters_mae = mae), by = "season") %>%
    left_join(ref %>% filter(rank_bits == 1) %>% group_by(season) %>%
                summarise(best_bits = max(bits), best_source = first(source), .groups = "drop"), by = "season")

  # ── Calibration and distribution ──
  cal_runs <- intersect(c("combined", "p1b_final", "p1c_final"), names(runs))
  cal <- bind_rows(c(runs[cal_runs], list(v1 = v1))) %>% filter(season %in% HELD_OUT) %>%
    group_by(model) %>% group_modify(~ calibration_table(.x)) %>% ungroup()
  dist_runs <- intersect(c("p1b_final", "p1b_sims", "width_3", "width_5", "width_10",
                           "p1c_final", "p1c_sims", "p1c_sims_wf"), names(runs))
  dist <- bind_rows(dist_table(runs, dist_runs, TUNE_SEASONS, "2000-2016 (tuning)"),
                    dist_table(runs, dist_runs, HELD_OUT, "2017-2026 (held out)"),
                    dist_table(runs, dist_runs, RECENT, "2021-2026 (recent)"))
  covg <- coverage_table_1b(runs, dist_runs)
  pit <- pit_table_1b(runs, intersect(c("p1b_sims", "p1c_final", "p1c_sims", "p1c_sims_wf"), names(runs)))
  spread <- spread_table(runs, dist_runs)
  wf_path <- purrr::imap_dfr(runs[intersect(c("width_3", "width_5", "width_10", "p1c_sims_wf"), names(runs))],
                             function(d, r) d %>% filter(season %in% 2000:2026) %>% group_by(season) %>%
                               summarise(v = first(var_scale_used), .groups = "drop") %>% mutate(run = r)) %>%
    tidyr::pivot_wider(names_from = run, values_from = v, names_prefix = "var_scale_")

  # ── Tuned parameters ──
  cfgs <- c("p1b_final", "form", "form_margin", "form_vpv", "hga_drift", "hga_scale", "rest_short",
            "rest_bye", "rest_cum", "rest_travel", "rest_all", "totals_month",
            "p1c_loc", "p1c_totals", "p1c_final", "p1c_sims")
  cfgs <- cfgs[vapply(cfgs, function(c) !is.null(tuning_json(c)), TRUE)]
  pnames <- c("k", "carry", "expansion", "k_final", "mu_alpha", "mu_reset", "conv_alpha", "var_scale",
              "hga", "b_km", "b_tz", "b_rest", "v_exp", "conv_team_w", "conv_team_alpha",
              "vpv", "vpv_w", "vpv_n0", "vpv_decay", "fast", "fast_k", "fast_decay", "fast_carry",
              "hga_alpha", "hga_reset", "hga_scale_alpha", "hga_scale_reset",
              "b_short", "b_bye", "b_cum", "b_short_travel", "mu_season",
              paste0("mu_m", 3:9))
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
           n_tuned = length(j$tuned), log_loss = j$log_loss, score_rmse = j$score_rmse %||% NA,
           score_logdens = j$score_logdens %||% NA, evals = j$evals, minutes = j$minutes)
  })

  lines <- c(
    "# Phase 1c (Layer A backbone): generated results", "",
    sprintf("Generated by `scripts/model_v2/eval/run_shots_backtest.R report_1c` on %s. Walk-forward by round.", Sys.Date()),
    "Narrative and recommendation: `phase1c-layer-a.md`. Runs are defined in `RUNS_1C`; `p1b_final` is the",
    "Phase 1b backbone, `combined` the Phase 1 one, v1 = v1 Elo (preseason fix). Intervals: 90%, bootstrap by round.", "",
    fmt_table(labels, 3), "",
    "## Selection rules (2000-2016 tuning objectives)", "", fmt_table(rules, 5), "",
    "## Scorecard by view", "", fmt_table(views, 3), "",
    "## Squiggle reference lines (Squiggle's own game counts)", "", fmt_table(sq_views, 2), "",
    "## Ablations (each a separate harness run)", "",
    "`d_*_held` / `d_*_recent`: difference vs p1b_final, 2017-2026 / 2021-2026 (bits: total, positive is better; MAE: mean, negative is better).", "",
    fmt_table(abl, 3), "",
    "## Bootstrap vs p1b_final and vs v1", "", fmt_table(boot, 3), "",
    fmt_table(boot_base, 3), "",
    "## Home-margin bias by home team, 2017-2026 held out (mean predicted - actual margin, points)", "",
    fmt_table(hb_held, 2), "",
    "## Home-margin bias by home team, 2000-2016 (tuning window)", "", fmt_table(hb_tune, 2), "",
    "## Known biases at specific grounds, 2017-2026", "", fmt_table(venue_bias, 2), "",
    "## WA teams away, 2017-2026 (mean predicted - actual home margin; negative = WA team under-rated)", "",
    fmt_table(wa_away, 2), "",
    "## Overall biases (points; positive = predicted too high)", "", fmt_table(ob, 3), "",
    "## Home-margin bias by season", "", fmt_table(bias_season, 2), "",
    if (nrow(hga_path)) c("## Learned home advantage by season (shots: `hadj` additive, `hscale` multiplier)", "",
                          fmt_table(hga_path, 3), "") else NULL,
    "## Total-score bias by month (predicted - actual total; Feb counted as March, Oct as September)", "",
    "2012-2026:", "", fmt_table(tot_month_all, 2), "",
    "2017-2026 (held out):", "", fmt_table(tot_month_held, 2), "",
    "2000-2016 (tuning):", "", fmt_table(tot_month_tune, 2), "",
    if (!is.null(month_prof)) c("Month profile of mu (shots per team-game, June = 0):", "", fmt_table(month_prof, 3), "") else NULL,
    "## Total-score bias by season", "", fmt_table(tot_season, 2), "",
    "## Rest and fatigue: descriptive, 2000-2016 only (`rest_analysis.R`)", "",
    "Residual = team's actual margin - team's predicted mean margin under p1b_final with its linear rest term off (b_rest = 0).",
    "`g` is the team's own condition; `*_diff` tables key on the team's value minus the opponent's (antisymmetric).", "",
    unlist(purrr::imap(rest_desc, ~ c(paste0("### ", .y), "", fmt_table(.x, 3), ""))),
    "### Regression on home-minus-away schedule differences (home-and-away games, round-block bootstrap)", "",
    fmt_table(rt$regression, 3), "",
    "## Rest and fatigue: held out, 2017-2026", "",
    "Team-level residual (actual - predicted mean team margin) by the team's own break, per run.", "",
    fmt_table(held_bucket, 3), "", fmt_table(held_hours, 3), "", fmt_table(held_other, 3), "",
    "Paired differences vs p1b_final by game group (bits: total, positive is better; MAE: negative is better):", "",
    fmt_table(paired_rest, 3), "",
    "## By season: Phase 1c final vs p1b_final vs combined vs v1, with Squiggle reference lines", "",
    fmt_table(by_season, 2), "",
    "## Calibration, 2017-2026 (favourite's probability vs how often it won)", "", fmt_table(cal, 3), "",
    "## Distribution scores (from 4,000 samples a game)", "",
    "`crps_*`: CRPS in points; `ls_*`: -log kernel density (bw 3 points) at the actual value. `pit_margin_tails`: share of margins outside the central 90% (should be 0.10).", "",
    fmt_table(dist, 4), "",
    "## Interval coverage of simulated scores", "", fmt_table(covg, 3), "",
    "## PIT deciles, 2012-2026 (each should be 0.10)", "", fmt_table(pit, 3), "",
    "## Simulated vs actual spread", "", fmt_table(spread, 3), "",
    "## Walk-forward var_scale by season", "", fmt_table(wf_path, 3), "",
    "## Tuned parameters (2000-2016)", "", fmt_table(tuned, 4), "", fmt_table(objs, 5)
  )
  writeLines(lines, path)
  invisible(list(views = views, abl = abl, boot = boot, rules = rules, hb_held = hb_held,
                 venue_bias = venue_bias, ob = ob, tot_month_all = tot_month_all,
                 held_bucket = held_bucket, paired_rest = paired_rest, dist = dist, spread = spread,
                 covg = covg, wf_path = wf_path, hga_path = hga_path, by_season = by_season))
}
