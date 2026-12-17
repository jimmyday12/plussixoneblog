# scripts/model_v2/eval/list_adjust_eval.R
#
# Pre-season list adjustment: tuning (2013-2016), the pre-registered rules,
# the held-out harness runs (2017-2026), the season-sim calibration, the 2027
# sanity table and the generated results file. Method, pre-registration and
# discussion: docs/model-v2/list-adjustment.md; generated tables:
# docs/model-v2/list-adjustment-results.md.
#
# Run (from the repo root), in this order:
#   Rscript scripts/model_v2/eval/models/list_adjust.R          # ΔList table (list_deltas.parquet)
#   Rscript scripts/model_v2/eval/list_adjust_eval.R tune       # beta_list for each config, 2013-2016
#   Rscript scripts/model_v2/eval/list_adjust_eval.R rules      # definition + rule LT -> tuning/list_rules.json
#   Rscript scripts/model_v2/eval/list_adjust_eval.R runs       # harness runs 2012-2026 (ls_prod, ls_a, ls_alt)
#   Rscript scripts/model_v2/eval/list_adjust_eval.R sims       # season-sim validation with / without
#   Rscript scripts/model_v2/eval/list_adjust_eval.R y2027      # 2027 per-team sanity table
#   Rscript scripts/model_v2/eval/list_adjust_eval.R decide report
#   Rscript scripts/model_v2/eval/list_adjust_eval.R diag         # ⚑ post-hoc beta sweep (then report again)
#
# Everything here keeps production unchanged: the list term is a separate
# switch (list_adj, beta_list in shots_ratings.R), off by default.

source(here::here("scripts", "model_v2", "eval", "run_shots_backtest.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))
source(here::here("scripts", "model_v2", "eval", "models", "list_adjust.R"))
source(here::here("scripts", "model_v2", "sims", "validate_sims.R"))

# ── Pre-registered design (list-adjustment.md §2-3; fixed before any run) ─────
LS_TUNE_SEASONS <- 2013:2016
LS_HELD <- 2017:2026
LS_RECENT <- 2021:2026
LS_ALL <- 2012:2026
LS_DEFS <- c("best22", "change")
LS_RULES_JSON <- v2_data_dir("tuning", "list_rules.json")
LS_DIR <- v2_data_dir("list_adjust")
LS_SIM_CUTS <- c(0, 6, 12, 18)
LS_SIM_EVENTS <- c("top8", "top4", "premier")

# The fixed production config (p2_prod): what the list term is added to.
ls_prod_base <- function() jsonlite::read_json(V2_PRODUCTION_JSON, simplifyVector = TRUE)$params
ls_a_base <- function() modifyList(ls_prod_base(), list(lineup = "none"))

# Tuning: beta_list only (start 0.1, bounds -0.2 to 0.8 shots per rating
# point), every other parameter fixed at production. Walk-forward fast log
# loss, 2013-2016. ls_a_* (Layer A + list term) are diagnostics only.
beta_list_tuning <- list(beta_list = c(0.1, -0.2, 0.8))
LS_CONFIGS <- list(
  ls_best22   = list(base_params = ls_prod_base, seasons = LS_TUNE_SEASONS,
                     fixed = list(list_adj = "best22"), tune = beta_list_tuning),
  ls_change   = list(base_params = ls_prod_base, seasons = LS_TUNE_SEASONS,
                     fixed = list(list_adj = "change"), tune = beta_list_tuning),
  ls_a_best22 = list(base_params = ls_a_base, seasons = LS_TUNE_SEASONS,
                     fixed = list(list_adj = "best22"), tune = beta_list_tuning),
  ls_a_change = list(base_params = ls_a_base, seasons = LS_TUNE_SEASONS,
                     fixed = list(list_adj = "change"), tune = beta_list_tuning)
)
TUNE_CONFIGS <- c(TUNE_CONFIGS, LS_CONFIGS)

ls_prep <- function() sr_prepare(read_cache(v2_data_dir("matches.parquet")), add_lineups(load_travel()))

ls_tune <- function(prep = ls_prep(), configs = names(LS_CONFIGS)) {
  for (cfg in configs) {
    res <- tune_shots(cfg, prep)
    jsonlite::write_json(res, v2_data_dir("tuning", paste0("shots_", cfg, ".json")),
                         auto_unbox = TRUE, pretty = TRUE, digits = 8)
    message(cfg, ": beta_list ", round(res$tuned$beta_list, 4), ", 2013-16 log loss ",
            round(res$log_loss, 5), " (start ", round(res$start_loss, 5), ")")
  }
}

# Rule LD (definition): the lower tuned 2013-2016 log loss of ls_best22 / ls_change.
# Rule LT (tuning window): the chosen config's per-game log-loss gain over
# production, 2013-2016 fast walk-forward, round-block bootstrap (B = 5000,
# seed 2027): 10% quantile > 0 (boot_ll_gain(), the Phase 2 rule).
ls_rules <- function(prep = ls_prep()) {
  ll <- vapply(LS_DEFS, function(d) jsonlite::read_json(v2_data_dir("tuning", paste0("shots_ls_", d, ".json")))$log_loss, 0)
  def <- LS_DEFS[which.min(ll)]
  cfg <- paste0("ls_", def)
  rb <- p2_rows(prep, ls_prod_base(), LS_TUNE_SEASONS)
  g <- boot_ll_gain(p2_rows(prep, tuned_params(cfg), LS_TUNE_SEASONS), rb)
  alt <- setdiff(LS_DEFS, def)
  ga <- boot_ll_gain(p2_rows(prep, tuned_params(paste0("ls_", alt)), LS_TUNE_SEASONS), rb)
  ra <- p2_rows(prep, ls_a_base(), LS_TUNE_SEASONS)
  diag_a <- lapply(setNames(LS_DEFS, LS_DEFS), function(d)
    boot_ll_gain(p2_rows(prep, tuned_params(paste0("ls_a_", d)), LS_TUNE_SEASONS), ra))
  out <- list(definition = def, config = cfg, beta_list = tuned_params(cfg)$beta_list,
              ll_2013_2016 = c(as.list(ll), production = mean(rb$ll), layer_a = mean(ra$ll)),
              boot_vs_prod = g, lt_pass = g$adopt, alt = list(definition = alt, boot_vs_prod = ga),
              diag_layer_a = diag_a,
              beta_layer_a = lapply(setNames(LS_DEFS, LS_DEFS), function(d) tuned_params(paste0("ls_a_", d))$beta_list),
              rule = "LD: lower 2013-2016 log loss; LT: 10% quantile of the round-block bootstrap mean per-game log-loss gain over production (2013-2016, B = 5000) > 0",
              written = as.character(Sys.Date()))
  jsonlite::write_json(out, LS_RULES_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
  out
}
ls_rules_saved <- function() jsonlite::read_json(LS_RULES_JSON, simplifyVector = TRUE)

# ── Harness runs (2012-2026, 4,000 samples a game, the unchanged harness) ─────
#   ls_prod  production + the chosen list term (the candidate)
#   ls_a     Layer A (p2_a) + the same list term and beta: the ratings the
#            season sims use for every round after the next (diagnostic)
#   ls_alt   production + the other definition with its own tuned beta
#            (diagnostic, not a candidate)
ls_run_params <- function(run) {
  r <- ls_rules_saved()
  switch(run,
         ls_prod = tuned_params(r$config),
         ls_a = modifyList(tuned_params(r$config), list(lineup = "none")),
         ls_alt = tuned_params(paste0("ls_", r$alt$definition)),
         stop("unknown run ", run))
}
ls_harness <- function(runs = c("ls_prod", "ls_a", "ls_alt")) {
  matches <- read_cache(v2_data_dir("matches.parquet"))
  travel_lu <- add_lineups(load_travel())
  for (run in runs) {
    mod <- shots_ratings_model(ls_run_params(run), name = run, travel = travel_lu)
    t0 <- Sys.time()
    s <- walk_forward(mod, matches, seasons = LS_ALL, mode = "round", verbose = FALSE)
    message(run, ": ", round(as.numeric(difftime(Sys.time(), t0, units = "mins")), 1), " min")
    save_run(s, run)
  }
}

ls_rows <- function(run) {
  read_cache(backtest_path(run)) %>%
    mutate(ll = log_loss(prob_home, result), round_key = paste(season, round_number),
           rgroup = ls_round_group(round_number, is_final))
}
ls_round_group <- function(round_number, is_final) {
  factor(dplyr::case_when(is_final ~ "later rounds and finals",
                          round_number <= 1 ~ "Round 1 (with Opening Round)",
                          round_number <= 4 ~ "rounds 2-4",
                          round_number <= 8 ~ "rounds 5-8",
                          TRUE ~ "later rounds and finals"),
         levels = c("Round 1 (with Opening Round)", "rounds 2-4", "rounds 5-8", "later rounds and finals"))
}

# ── Season sims (2017-2026), with and without the list term ───────────────────
# Both runs use the same code, cut-offs, sims (4,000) and seeds; the only
# difference is the list term in the ratings.
ls_sims <- function(n_sims = 4000) {
  dir.create(LS_DIR, showWarnings = FALSE, recursive = TRUE)
  for (lab in c("base", "list")) {
    pp <- if (lab == "base") ls_prod_base() else ls_run_params("ls_prod")
    v <- validate_sims(LS_HELD, LS_SIM_CUTS, n_sims = n_sims, label = paste0("ls_", lab),
                       params = modifyList(SR_PARAMS, pp))
    write_cache(v, file.path(LS_DIR, sprintf("sims_%s.parquet", lab)))
  }
}

ls_sim_scores <- function() {
  rd <- function(lab) read_cache(file.path(LS_DIR, sprintf("sims_%s.parquet", lab)))
  ef <- bind_rows(event_frame(rd("base")) %>% mutate(run = "base"),
                  event_frame(rd("list")) %>% mutate(run = "list")) %>%
    filter(event %in% LS_SIM_EVENTS) %>%
    mutate(pc = pmin(pmax(p, 1e-4), 1 - 1e-4), ll = -(y * log(pc) + (1 - y) * log(1 - pc)),
           br = (p - y)^2)
  ef
}

# Rule LS (sims): pooled mean log loss over the top-8, top-4 and premiership
# events at the season-start cut-off (done = 0), 2017-2026: list <= base.
ls_sim_rule <- function(ef = ls_sim_scores()) {
  s0 <- ef %>% filter(done == 0) %>% group_by(run) %>% summarise(ll = mean(ll), brier = mean(br), .groups = "drop")
  d <- s0$ll[s0$run == "list"] - s0$ll[s0$run == "base"]
  # bootstrap by season (descriptive)
  w <- ef %>% filter(done == 0) %>% select(season, Team, event, run, ll) %>%
    tidyr::pivot_wider(names_from = run, values_from = ll) %>% mutate(g = list - base)
  bs <- w %>% group_by(season) %>% summarise(g = sum(g), n = n(), .groups = "drop")
  set.seed(2027)
  b <- replicate(5000, { i <- sample.int(nrow(bs), replace = TRUE); sum(bs$g[i]) / sum(bs$n[i]) })
  list(ll_base = s0$ll[s0$run == "base"], ll_list = s0$ll[s0$run == "list"], d_ll = d,
       d_lo = unname(quantile(b, 0.05)), d_hi = unname(quantile(b, 0.95)),
       brier_base = s0$brier[s0$run == "base"], brier_list = s0$brier[s0$run == "list"],
       pass = d <= 0)
}

# ── Decision (pre-registered, list-adjustment.md §3) ─────────────────────────
# Tier 1 (2027 shadow): LT passes, the held-out (2017-2026) bits gain over
#   p2_prod is > 0, and rule LS (sims) passes.
# Tier 2 (the case for 2028): tier 1 and the held-out per-game log-loss gain
#   over p2_prod has a one-sided 90% lower bound above 0 (boot_ll_gain on the
#   harness rows, round blocks, B = 5000, seed 2027). 2028 production then also
#   needs the 2027 shadow check (shadow_list_2027.R).
ls_decide <- function() {
  r <- ls_rules_saved()
  a <- ls_rows("ls_prod") %>% filter(season %in% LS_HELD)
  b <- ls_rows("p2_prod") %>% filter(season %in% LS_HELD)
  g <- boot_ll_gain(a, b)
  bt <- bootstrap_vs(a, b, LS_HELD)
  sr <- ls_sim_rule()
  t1 <- isTRUE(r$lt_pass) && bt$d_bits > 0 && sr$pass
  t2 <- t1 && g$adopt
  list(lt_pass = r$lt_pass, heldout_bits = bt$d_bits, heldout_mae = bt$d_mae, heldout_boot = g,
       sims = sr, tier1_shadow = t1, tier2_adopt_2028 = t2)
}

# ── 2027 sanity table ────────────────────────────────────────────────────────
# The 2027 H&A fixture (Squiggle cache) as matches rows with travel rows built
# as for finals pairs (km and time zones from home bases; no rest features),
# simulated from the start of 2027 with and without the list term.
ls_fixture_2027 <- function(history) {
  g <- read_cache(v2_raw_dir("squiggle_games_2027.parquet")) %>% filter(is_final == 0)
  bases <- team_base_table() %>% filter(2027 >= from, 2027 <= to) %>% distinct(team, .keep_all = TRUE)
  ven <- venue_table()
  rows <- g %>% transmute(game_id = as.integer(2027e6 + id), season = 2027L,
                          date = as.Date(substr(date, 1, 10)), round_number = as.integer(round),
                          round_index = as.integer(round), round_key = as.integer(2027L * 100L + round),
                          is_final = FALSE, is_grand_final = FALSE, venue,
                          home_team = canonical_team(hteam), away_team = canonical_team(ateam)) %>%
    arrange(date, game_id)
  last99 <- bind_rows(history %>% transmute(team = home_team, venue, date, game_id),
                      history %>% transmute(team = away_team, venue, date, game_id)) %>%
    arrange(team, date, game_id) %>% group_by(team) %>% slice_tail(n = 99) %>% ungroup()
  vexp <- function(t, v) vapply(seq_along(t), function(i) sum(last99$team == t[i] & last99$venue == v[i]) + 1, 0)
  rows$home_venue_exp_v1 <- vexp(rows$home_team, rows$venue)
  rows$away_venue_exp_v1 <- vexp(rows$away_team, rows$venue)
  side <- function(team) {
    b <- bases[match(team, bases$team), ]
    v <- ven[match(rows$venue, ven$venue), ]
    list(km = haversine_km(b$base_lat, b$base_lon, v$lat, v$lon),
         tz = abs(utc_offset_hours(rows$date, v$tz) - utc_offset_hours(rows$date, b$base_tz)))
  }
  hs <- side(rows$home_team); as <- side(rows$away_team)
  travel <- tibble(game_id = rows$game_id, home_km = hs$km, home_tz = hs$tz, home_rest = NA_real_,
                   away_km = as$km, away_tz = as$tz, away_rest = NA_real_)
  list(rows = rows, travel = travel)
}

ls_2027 <- function(n_sims = 10000) {
  m <- read_cache(v2_data_dir("matches.parquet"))
  hist <- m %>% filter(!is.na(result))
  fx <- ls_fixture_2027(hist %>% filter(season >= 2023))
  travel <- bind_rows(load_travel(), fx$travel)
  r <- ls_rules_saved()
  ld <- read_cache(LS_PATH) %>% filter(season == 2027)
  res <- list()
  for (lab in c("base", "list")) {
    pp <- if (lab == "base") ls_prod_base() else ls_run_params("ls_prod")
    e <- v2_engine(pp, travel)
    e$advance(hist)
    mo <- e$moments(fx$rows, list(lineup = "none"))
    st <- sr_regress(sr_grow(e$state, length(e$teams)), e$p, 2027, e$teams)
    pts <- 1 + 5 * st$conv
    rt <- tibble(team = e$teams, rating = (st$att + st$def) * pts)
    sr <- simulate_season(e, 2027, hist[0, ], fx$rows, n_sims = n_sims, history = hist %>% filter(season >= 2023))
    res[[lab]] <- sr$summary %>% select(team = Team, wins = Wins, top8 = Top.8, top4 = Top.4, premier = win_league) %>%
      left_join(rt, by = "team")
  }
  out <- res$base %>% rename_with(~ paste0(.x, "_base"), -team) %>%
    left_join(res$list %>% rename_with(~ paste0(.x, "_list"), -team), by = "team") %>%
    left_join(ld %>% select(team, dlist, dchange, best22, typical, best22_old, best_arrived, typ_kept), by = "team") %>%
    mutate(shift_pts = rating_list - rating_base, d_wins = wins_list - wins_base) %>%
    arrange(desc(shift_pts))
  dir.create(LS_DIR, showWarnings = FALSE, recursive = TRUE)
  write_cache(out, file.path(LS_DIR, "y2027.parquet"))
  out
}

# ── ⚑ Post-hoc diagnostic (added after the held-out results were seen) ────────
# Fast walk-forward bits for fixed beta_list values, both definitions, on
# production and on Layer A, 2013-2016 and 2017-2026, relative to beta = 0.
# Not a candidate and not used by any rule (list-adjustment.md §6).
ls_diag_sweep <- function(prep = ls_prep(), betas = c(-0.2, -0.1, 0, 0.1, 0.2, 0.3)) {
  bits1 <- function(prob, result) 1 + log2(ifelse(result == 1, prob, ifelse(result == 0, 1 - prob, sqrt(prob * (1 - prob)))))
  out <- list()
  for (base in c("prod", "a")) for (def in LS_DEFS) for (b in betas) {
    pp <- modifyList(if (base == "prod") ls_prod_base() else ls_a_base(), list(list_adj = def, beta_list = b))
    out[[length(out) + 1]] <- p2_rows(prep, pp, 2013:2026) %>%
      mutate(w = ifelse(season <= 2016, "2013_16", "2017_26")) %>% group_by(w) %>%
      summarise(bits = sum(bits1(prob, result)), .groups = "drop") %>% mutate(base = base, def = def, beta = b)
  }
  d <- bind_rows(out) %>% tidyr::pivot_wider(names_from = w, values_from = bits, names_prefix = "bits_") %>%
    group_by(base, def) %>% mutate(d_bits_2013_16 = bits_2013_16 - bits_2013_16[beta == 0],
                                   d_bits_2017_26 = bits_2017_26 - bits_2017_26[beta == 0]) %>% ungroup()
  dir.create(LS_DIR, showWarnings = FALSE, recursive = TRUE)
  write_cache(d, file.path(LS_DIR, "diag_beta_sweep.parquet"))
  d
}

# ── Report (docs/model-v2/list-adjustment-results.md) ────────────────────────
ls_report <- function(path = here::here("docs", "model-v2", "list-adjustment-results.md")) {
  r <- ls_rules_saved()
  dec <- ls_decide()
  runs <- c("ls_prod", "ls_a", "ls_alt", "p2_prod", "p2_a")
  rows <- lapply(setNames(runs, runs), ls_rows)
  views <- purrr::imap_dfr(list(`2013-2016 (tuning)` = LS_TUNE_SEASONS, `2017-2026 (held out)` = LS_HELD,
                                `2021-2026 (recent)` = LS_RECENT), function(s, nm)
    purrr::imap_dfr(rows, function(d, run) d %>% filter(season %in% s) %>%
                      summarise(view = nm, run = run, games = n(), bits = sum(bits), mae = mean(abs_err),
                                tips = mean(correct), log_loss = mean(ll))))
  pairs <- list(c("ls_prod", "p2_prod"), c("ls_prod", "p2_a"), c("ls_a", "p2_a"), c("ls_alt", "p2_prod"))
  boots <- purrr::map_dfr(pairs, function(pr) purrr::imap_dfr(
    list(`2013-2016` = LS_TUNE_SEASONS, `2017-2026` = LS_HELD, `2021-2026` = LS_RECENT), function(s, nm)
      bootstrap_vs(rows[[pr[1]]], rows[[pr[2]]], s) %>% mutate(run = pr[1], vs = pr[2], .before = 1)))
  groups <- purrr::map_dfr(pairs[1:3], function(pr) purrr::map_dfr(levels(rows$ls_prod$rgroup), function(gr) {
    a <- rows[[pr[1]]] %>% filter(rgroup == gr); b <- rows[[pr[2]]] %>% filter(rgroup == gr)
    bootstrap_vs(a, b, LS_HELD) %>% mutate(run = pr[1], vs = pr[2], group = gr, .before = 1) %>% select(-view)
  }))
  by_season <- rows$ls_prod %>% select(game_id, season, bits, abs_err) %>%
    inner_join(rows$p2_prod %>% select(game_id, bits_b = bits, abs_b = abs_err), by = "game_id") %>%
    group_by(season) %>% summarise(games = n(), d_bits = sum(bits - bits_b), d_mae = mean(abs_err - abs_b),
                                   .groups = "drop")
  ef <- ls_sim_scores()
  sims_tab <- ef %>% group_by(event, done, run) %>% summarise(n = n(), logloss = mean(ll), brier = mean(br), .groups = "drop") %>%
    tidyr::pivot_wider(names_from = run, values_from = c(logloss, brier)) %>%
    mutate(d_logloss = logloss_list - logloss_base, d_brier = brier_list - brier_base)
  sims_pool <- ef %>% group_by(done, run) %>% summarise(logloss = mean(ll), brier = mean(br), .groups = "drop") %>%
    tidyr::pivot_wider(names_from = run, values_from = c(logloss, brier)) %>%
    mutate(d_logloss = logloss_list - logloss_base, d_brier = brier_list - brier_base)
  y <- read_cache(file.path(LS_DIR, "y2027.parquet"))
  sw <- if (file.exists(file.path(LS_DIR, "diag_beta_sweep.parquet"))) read_cache(file.path(LS_DIR, "diag_beta_sweep.parquet")) else NULL
  ld <- read_cache(LS_PATH)
  cover <- ld %>% group_by(season) %>% summarise(clubs = n(), list_size = mean(n_list), with_history = mean(n_hist),
                                                 typical_still_listed = mean(typ_kept), best22_arrivals = mean(best_arrived),
                                                 sd_dlist = sd(dlist), sd_dchange = sd(dchange),
                                                 cor = cor(dlist, dchange), .groups = "drop")
  fb <- function(b) sprintf("%+.5f [%+.5f, %+.5f] (%+.1f bits)", b$gain, b$lo, b$hi, b$gain_bits)
  lines <- c(
    "# List adjustment: results (generated)", "",
    sprintf("Generated by `scripts/model_v2/eval/list_adjust_eval.R report` on %s. Method, pre-registration and discussion: `list-adjustment.md`.", Sys.Date()), "",
    "## Lists and ΔList coverage", "",
    "AFL lists from `fitzRoy::fetch_player_details_afl(season)` for every season 2012-2027 (no proxy needed). `typical_still_listed`: share of the players in the club's last 8 games of the previous season who are on the new list. `best22_arrivals`: players in the best 22 who were not on the club's previous list.", "",
    fmt_table(cover, 2), "",
    "## Tuning (2013-2016) and rules", "",
    fmt_table(tibble(config = c("ls_best22", "ls_change", "ls_a_best22", "ls_a_change"),
                     beta_list = vapply(c("ls_best22", "ls_change", "ls_a_best22", "ls_a_change"), function(c) tuned_params(c)$beta_list, 0),
                     log_loss_2013_16 = vapply(c("ls_best22", "ls_change", "ls_a_best22", "ls_a_change"), function(c)
                       jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", c, ".json")))$log_loss, 0)), 5), "",
    sprintf("Production 2013-2016 log loss %.5f; Layer A %.5f.", r$ll_2013_2016$production, r$ll_2013_2016$layer_a), "",
    sprintf("- Rule LD (definition): **%s** (`%s`, beta_list %.4f).", r$definition, r$config, r$beta_list),
    sprintf("- Rule LT (gain over production, 2013-2016, per game, 90%% one-sided): %s -> **%s**.", fb(r$boot_vs_prod), if (r$lt_pass) "pass" else "fail"),
    sprintf("- The other definition (%s) over production: %s.", r$alt$definition, fb(r$alt$boot_vs_prod)),
    sprintf("- Diagnostics, list term on Layer A (own beta): best22 beta %.4f, %s; change beta %.4f, %s.",
            r$beta_layer_a$best22, fb(r$diag_layer_a$best22), r$beta_layer_a$change, fb(r$diag_layer_a$change)), "",
    "## Game level", "",
    fmt_table(views, 4), "",
    "Bootstrapped differences (round blocks, 90% intervals; bits are totals, MAE is mean per game):", "",
    fmt_table(boots %>% select(run, vs, view, games, d_bits, bits_lo, bits_hi, d_mae, mae_lo, mae_hi), 3), "",
    "By round group, 2017-2026:", "",
    fmt_table(groups %>% select(run, vs, group, games, d_bits, bits_lo, bits_hi, d_mae, mae_lo, mae_hi), 3), "",
    "`ls_prod` − `p2_prod` by season:", "",
    fmt_table(by_season, 3), "",
    "## Season sims, 2017-2026", "",
    "Pooled over top 8, top 4 and premiership (base = production, list = production + list term; same sims and seeds):", "",
    fmt_table(sims_pool, 4), "",
    "By event and cut-off:", "",
    fmt_table(sims_tab, 4), "",
    sprintf("Rule LS (season start, pooled log loss): base %.4f, list %.4f, Δ %+.4f [%+.4f, %+.4f by season] -> **%s**.",
            dec$sims$ll_base, dec$sims$ll_list, dec$sims$d_ll, dec$sims$d_lo, dec$sims$d_hi, if (dec$sims$pass) "pass" else "fail"), "",
    "## Decision", "",
    sprintf("- Held out, `ls_prod` − `p2_prod`: %+.1f bits, MAE %+.3f; per-game log-loss gain %s.", dec$heldout_bits, dec$heldout_mae, fb(dec$heldout_boot)),
    sprintf("- Tier 1 (2027 shadow): **%s**. Tier 2 (case for 2028): **%s**.", if (dec$tier1_shadow) "pass" else "fail", if (dec$tier2_adopt_2028) "pass" else "fail"), "",
    if (!is.null(sw) && "d_bits_2013_16" %in% names(sw)) c(
      "## ⚑ Fixed-beta sweep (post hoc, diagnostic only)", "",
      "Fast walk-forward bits relative to beta_list = 0 (`ls_diag_sweep()`), added after the held-out results were seen; not used by any rule.", "",
      fmt_table(sw %>% select(base, def, beta, d_bits_2013_16, d_bits_2017_26), 2), "") else NULL,
    "## 2027 pre-season effect (sanity table)", "",
    "Ratings in points of margin against an average team at the start of 2027 (after the carry), wins and probabilities from 10,000 sims of the 2027 fixture from Round 1, without (`_base`) and with (`_list`) the list term.", "",
    fmt_table(y %>% transmute(team, dlist, dchange, best_arrived, rating_base, rating_list, shift_pts,
                              wins_base, wins_list, d_wins, top8_base, top8_list, premier_base, premier_list), 2))
  writeLines(lines, path)
  invisible(list(views = views, boots = boots, groups = groups, dec = dec))
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  for (x in a) {
    if (x == "tune") ls_tune()
    else if (x == "rules") str(ls_rules())
    else if (x == "runs") ls_harness()
    else if (x == "sims") ls_sims()
    else if (x == "y2027") print(ls_2027(), n = 18, width = 200)
    else if (x == "decide") str(ls_decide())
    else if (x == "diag") print(ls_diag_sweep(), n = 50)
    else if (x == "report") ls_report()
    else stop("unknown step ", x)
  }
}
