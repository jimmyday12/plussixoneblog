# scripts/model_v2/eval/lineup_carry_eval.R
#
# Carrying the lineup term into the season sims (docs/model-v2/list-adjustment.md
# §11). Production's game predictions use the lineup term (B1: named 22, else
# last game's 22, against the typical 22 of the last 8 games), but the season
# sims only apply it to the next round; every later game is Layer A. This
# tests carrying each team's current lineup term into its remaining games.
#
# ── Pre-registered design (fixed before any run) ─────────────────────────────
# At a sims cut-off, each team t gets b_t (shots) from its first remaining
# game: beta_lu x L_named if the named level exists, else beta_lu_exp x L_exp,
# else 0 (production's chain and coefficients; lu_n = 8). Its k-th remaining
# H&A game (k = 1 is the next one) carries weight w_k = max(0, 1 - (k - 1) / 8),
# so the term fades out over 8 games, by when the typical 22 is this season's.
# Game term = b_home w_home - b_away w_away, added to the venue term (V) as in
# sr_predict_moments(): expected shots mh += term/2 x len, ma -= term/2 x len.
# Variants (same engine, cut-offs, 4,000 sims, seeds as validate_sims()):
#   A none        Layer A in every game (= validation_ls_base, checked)
#   B next        the term in the next round's games only, weight 1
#                 (what the live weekly run does)
#   C carry       the term carried with the decay above (chain named > expected)
#   D carry_exp   C with the expected level only; at the season-start cut-off
#                 the expected 22 gets the Round 1 list check (exp_roster with
#                 the season's pre-season list: departed players replaced by a
#                 replacement-level player), i.e. what is known before teams
#                 are named
# Seasons 2017-2026, cut-offs at season start and after rounds 6, 12, 18.
# Named lineups in history are the teams that actually played (slightly
# optimistic for B and C, as in Phase 2).
# Rule (primary, season start, pooled mean log loss over top 8, top 4 and
# premiership, as rule LS):
#   "promising" (worth a 2027 shadow log)   C < B
#   "case for production sims"              C < B and the by-season bootstrap
#                                           (B = 5,000, seed 2027) 90% upper
#                                           bound of the difference < 0
# D is judged the same way against A (the pre-selection view). Brier, the other
# cut-offs and the wins MAE are reported, not used by the rule.
#
# Run: Rscript scripts/model_v2/eval/lineup_carry_eval.R [run] [report]

source(here::here("scripts", "model_v2", "eval", "list_adjust_eval.R"))

LC_DECAY_N <- 8
LC_VARIANTS <- c("none", "next", "carry", "carry_exp")

# Round-1 expected-level features with the pre-season list check, per season:
# each team's first game of the season, expected L (lu_exp_8) with exp_roster.
lc_exp_listcheck <- function(seasons, matches, pg = lu_player_games(2012:max(seasons), matches)) {
  vp <- lu_value_params()
  bind_rows(lapply(seasons, function(s) {
    ls <- list_for_season(s)
    vp$exp_roster <- split(ls$providerId, ls$team)
    g <- matches %>% filter(season == s, !is_final)
    first <- bind_rows(g %>% transmute(team = home_team, game_id, date, round_key),
                       g %>% transmute(team = away_team, game_id, date, round_key)) %>%
      group_by(team) %>% slice_min(order_by = date, n = 1, with_ties = FALSE) %>% ungroup()
    games <- matches %>% filter(game_id %in% first$game_id)
    lf <- lineup_features(pg, games, vp)
    long <- bind_rows(lf %>% transmute(game_id, side = "h", exp = lu_exp_8_h),
                      lf %>% transmute(game_id, side = "a", exp = lu_exp_8_a)) %>%
      left_join(games %>% select(game_id, home_team, away_team), by = "game_id") %>%
      transmute(game_id, team = ifelse(side == "h", home_team, away_team), exp)
    first %>% left_join(long, by = c("game_id", "team")) %>% transmute(season = s, team, exp_check = exp)
  }))
}

# b_t (shots) per team at a cut-off, from its first remaining game's features.
lc_team_terms <- function(rem, lf, p, level = c("chain", "expected"), exp_check = NULL) {
  level <- match.arg(level)
  first <- bind_rows(rem %>% transmute(team = home_team, game_id, date, side = "h"),
                     rem %>% transmute(team = away_team, game_id, date, side = "a")) %>%
    arrange(date, game_id) %>% group_by(team) %>% slice(1) %>% ungroup() %>%
    left_join(lf %>% select(game_id, lu_named_8_h, lu_named_8_a, lu_exp_8_h, lu_exp_8_a), by = "game_id") %>%
    mutate(named = ifelse(side == "h", lu_named_8_h, lu_named_8_a),
           exp = ifelse(side == "h", lu_exp_8_h, lu_exp_8_a))
  if (!is.null(exp_check)) first <- first %>% left_join(exp_check %>% select(team, exp_check), by = "team") %>%
    mutate(exp = coalesce(exp_check, exp))
  be <- p$beta_lu_exp
  first %>% transmute(team, b = if (level == "chain")
    ifelse(!is.na(named), p$beta_lu * named, ifelse(!is.na(exp), be * exp, 0)) else
      ifelse(!is.na(exp), be * exp, 0))
}

# Per-game term (shots, home minus away) for the remaining games.
lc_game_terms <- function(rem, bt, variant) {
  if (variant == "none") return(numeric(nrow(rem)))
  k_of <- function(team_col) {
    long <- bind_rows(rem %>% transmute(game_id, date, team = home_team),
                      rem %>% transmute(game_id, date, team = away_team)) %>%
      arrange(date, game_id) %>% group_by(team) %>% mutate(k = row_number()) %>% ungroup()
    long$k[match(paste(rem$game_id, team_col), paste(long$game_id, long$team))]
  }
  kh <- k_of(rem$home_team); ka <- k_of(rem$away_team)
  w <- function(k) if (variant == "next") rep(1, length(k)) else pmax(0, 1 - (k - 1) / LC_DECAY_N)
  b <- function(t) coalesce(bt$b[match(t, bt$team)], 0)
  term <- b(rem$home_team) * w(kh) - b(rem$away_team) * w(ka)
  if (variant == "next") term[rem$round_key != min(rem$round_key)] <- 0
  term
}

lc_run <- function(seasons = LS_HELD, cuts = LS_SIM_CUTS, n_sims = 4000, variants = LC_VARIANTS) {
  m <- read_cache(v2_data_dir("matches.parquet"))
  p <- modifyList(SR_PARAMS, ls_prod_base())
  e <- v2_engine(modifyList(p, list(lineup = "none")), load_travel())
  lf <- load_lineup_features()
  xc <- lc_exp_listcheck(seasons, m)
  dir.create(LS_DIR, showWarnings = FALSE, recursive = TRUE)
  out <- list()
  for (s in seasons) {
    oc <- season_outcomes(m, s)
    for (done in cuts) {
      cut <- cutoff_date(m, s, done)
      e$advance(m %>% filter(!is.na(result), date < cut))
      ss <- m %>% filter(season == s)
      played <- ss %>% filter(date < cut, !is.na(result))
      rem <- ss %>% filter(!is_final, !game_id %in% played$game_id) %>% arrange(date, game_id)
      mo <- e$moments(rem, list(lineup = "none"))
      for (v in variants) {
        bt <- switch(v, none = NULL, next = , carry = lc_team_terms(rem, lf, p, "chain"),
                     carry_exp = lc_team_terms(rem, lf, p, "expected",
                                               if (done == 0) xc %>% filter(season == s) else NULL))
        term <- lc_game_terms(rem, bt, v)
        mo_next <- if (v == "none") NULL else
          tibble(game_id = rem$game_id, mh = pmax(mo$mh + term / 2 * mo$len, 1),
                 ma = pmax(mo$ma - term / 2 * mo$len, 1), ch = mo$ch, ca = mo$ca)
        r <- sims_at_cutoff(e, m, s, cut, n_sims = n_sims, mo_next = mo_next)
        out[[length(out) + 1]] <- r$summary %>% mutate(season = s, done = done, variant = v,
                                                       mean_abs_term = mean(abs(term))) %>%
          left_join(oc, by = c("season", "Team"))
      }
    }
    message("lineup carry: ", s)
  }
  v <- bind_rows(out)
  write_cache(v, file.path(LS_DIR, "sims_lineup_carry.parquet"))
  v
}

lc_scores <- function(v = read_cache(file.path(LS_DIR, "sims_lineup_carry.parquet"))) {
  bind_rows(lapply(LC_VARIANTS, function(x) event_frame(v %>% filter(variant == x)) %>% mutate(variant = x))) %>%
    filter(event %in% LS_SIM_EVENTS) %>%
    mutate(pc = pmin(pmax(p, 1e-4), 1 - 1e-4), ll = -(y * log(pc) + (1 - y) * log(1 - pc)), br = (p - y)^2)
}

lc_compare <- function(ef, a, b, done = 0) {
  w <- ef %>% filter(.data$done == !!done, variant %in% c(a, b)) %>% select(season, Team, event, variant, ll) %>%
    tidyr::pivot_wider(names_from = variant, values_from = ll) %>% mutate(g = .data[[a]] - .data[[b]])
  bs <- w %>% group_by(season) %>% summarise(g = sum(g), n = n(), .groups = "drop")
  set.seed(2027)
  bb <- replicate(5000, { i <- sample.int(nrow(bs), replace = TRUE); sum(bs$g[i]) / sum(bs$n[i]) })
  list(a = a, b = b, ll_a = mean(w[[a]]), ll_b = mean(w[[b]]), d = mean(w$g),
       lo = unname(quantile(bb, 0.05)), hi = unname(quantile(bb, 0.95)))
}

lc_decide <- function(ef = lc_scores()) {
  cb <- lc_compare(ef, "carry", "next"); da <- lc_compare(ef, "carry_exp", "none")
  list(carry_vs_next = cb, carry_exp_vs_none = da,
       next_vs_none = lc_compare(ef, "next", "none"), carry_vs_none = lc_compare(ef, "carry", "none"),
       carry_promising = cb$d < 0, carry_case = cb$d < 0 && cb$hi < 0,
       carry_exp_promising = da$d < 0, carry_exp_case = da$d < 0 && da$hi < 0)
}

lc_report <- function(path = here::here("docs", "model-v2", "lineup-carry-results.md")) {
  v <- read_cache(file.path(LS_DIR, "sims_lineup_carry.parquet"))
  ef <- lc_scores(v)
  base <- read_cache(file.path(LS_DIR, "sims_base.parquet"))
  chk <- v %>% filter(variant == "none") %>% inner_join(base, by = c("season", "done", "Team"))
  repro <- max(abs(chk$Top.8.x - chk$Top.8.y), abs(chk$win_league.x - chk$win_league.y))
  d <- lc_decide(ef)
  pool <- ef %>% group_by(done, variant) %>% summarise(logloss = mean(ll), brier = mean(br), .groups = "drop") %>%
    mutate(variant = factor(variant, LC_VARIANTS)) %>% arrange(done, variant)
  ev <- ef %>% filter(done == 0) %>% group_by(event, variant) %>%
    summarise(logloss = mean(ll), brier = mean(br), .groups = "drop") %>%
    tidyr::pivot_wider(names_from = variant, values_from = c(logloss, brier))
  wins <- v %>% group_by(done, variant) %>% summarise(wins_mae = mean(abs(Wins - act_wins)),
                                                      mean_abs_term_shots = mean(mean_abs_term), .groups = "drop") %>%
    mutate(variant = factor(variant, LC_VARIANTS)) %>% arrange(done, variant)
  fc <- function(x) sprintf("%s %.4f vs %s %.4f: Δ %+.4f [%+.4f, %+.4f]", x$a, x$ll_a, x$b, x$ll_b, x$d, x$lo, x$hi)
  lines <- c("# Lineup term carried into the season sims: results (generated)", "",
             sprintf("Generated by `scripts/model_v2/eval/lineup_carry_eval.R report` on %s. Design and discussion: `list-adjustment.md` §11.", Sys.Date()), "",
             sprintf("Variant `none` reproduces the stored production sims validation: max |Δp| = %.3g.", repro), "",
             "## Rule (season start, pooled log loss over top 8, top 4, premiership; by-season bootstrap 90%)", "",
             paste("-", fc(d$carry_vs_next), "->", if (d$carry_case) "**case for production sims**" else if (d$carry_promising) "**promising**" else "**fails**"),
             paste("-", fc(d$carry_exp_vs_none), "->", if (d$carry_exp_case) "**case for production sims**" else if (d$carry_exp_promising) "**promising**" else "**fails**"),
             paste("- (reported)", fc(d$next_vs_none)),
             paste("- (reported)", fc(d$carry_vs_none)), "",
             "## Pooled log loss and Brier by cut-off", "", fmt_table(pool, 4), "",
             "## Season start, by event", "", fmt_table(ev, 4), "",
             "## Mean wins error and size of the term", "", fmt_table(wins, 3))
  writeLines(lines, path)
  invisible(d)
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  if (!length(a)) a <- c("run", "report")
  if ("run" %in% a) lc_run()
  if ("report" %in% a) str(lc_report())
}
