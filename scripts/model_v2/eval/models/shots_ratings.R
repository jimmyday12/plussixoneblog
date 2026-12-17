# scripts/model_v2/eval/models/shots_ratings.R
#
# Phase 1, Layer A: scoring-shot attack/defence ratings (MoSSBODS-style).
#
# ── Ratings ──────────────────────────────────────────────────────────────────
# Each team has an attack rating A and a defence rating D, in scoring shots
# per (full-length) game. Higher is better for both. For home team h v away
# team a:
#   E_h = mu + A_h - D_a + V/2        E_a = mu + A_a - D_h - V/2
# mu is the league mean shots per team-game (an exponentially weighted
# average, updated after every game) and V is the venue/travel term in
# shots (see venue_term()) plus, if hga_alpha > 0, an adaptive home
# advantage h_t: after each game h_t += hga_alpha x (e_h - e_a), so the
# home-ground effect can drift (it has fallen from ~9 to ~6 points a game
# since 2000). After each game, with e = actual - expected:
#   A_h += K e_h,  D_a -= K e_h,  A_a += K e_a,  D_h -= K e_a
# then A and D are re-centred on the active teams, so the level lives in mu
# only. K = k, times k_final in finals. Between seasons, A and D shrink
# toward 0 by `carry`; this happens before a season's first prediction (not
# when its first result is processed, which was v1's preseason quirk).
# Every team starts at 0 in `start_season`; teams in `expansion_teams`
# (Gold Coast 2011, GWS 2012) start at -expansion for both A and D.
#
# 2020 was played with 16-minute quarters (announced before Round 1), so
# 2020 games carry a length factor of 0.8: expectations are multiplied by it
# and results divided by it before updating.
#
# ── Scores ───────────────────────────────────────────────────────────────────
# Points = shots + 5 x goals. Conversion c = league goals/shots (EW average)
# plus, optionally, conv_team_w x (team attack conversion form + opponent
# defence conversion-conceded form). Default conv_team_w = 0: league mean.
# Expected points = E x (1 + 5c).
#
# ── Distribution ─────────────────────────────────────────────────────────────
# Shots ~ negative binomial(mean E, size r), joined by a Gaussian copula with
# correlation rho (the shared game-level term; it can be negative, and in
# the AFL it is: possession is shared). Goals | shots ~ binomial(shots, c).
# r and rho are fitted walk-forward from the model's own pre-game residuals
# with exponentially decaying weights (disp_decay per game). The probability
# is P(margin > 0) + 0.5 P(draw) and the margin is the median, both from the
# samples. For tuning, an analytic normal approximation with the same first
# two moments is used (sr_fast_backtest), because it is ~100x faster.
#
# Ablation switches: unit = "points" (ratings and a bivariate normal on
# points), conv_layer = FALSE (shots only, points = shots x fixed league
# points-per-shot), venue = "v1" / "travel" / "both", temperature.
#
# ── Phase 1b additions (all off by default, so Phase 1 reproduces) ───────────
# Venue Performance Values (vpv = "venue" / "state" / "venue_state"): each
# team has a value at each venue (or state), the shrunk, decayed mean of its
# base shot-margin residual there (actual - expected, *before* the VPV term,
# signed from that team's side):
#   u = S / (N + vpv_n0)        S, N: sums of residuals and games there,
#                               both x vpv_decay at each season rollover
# "home_away" keys the value on the nominal home/away label instead of the
# ground: each team has a home value (its base residual as the home team)
# and an away value (as the away team), i.e. a shrunk per-team home
# advantage and away penalty. "team" (a diagnostic) pools every venue into one value per team: a shrunk
# residual "form" term with no venue in it. "venue_state" shrinks a venue
# value toward the team's state value instead of 0: u_v = (S_v + n0 u_s) / (N_v + n0), u_s = S_s / (N_s + n0). The term
# added to V is vpv_w x (u_home - u_away). A team with no games at a venue
# (a new venue, a new team) has u = 0. Ratings update on the full residual,
# VPVs on the base residual, so the VPV estimates the effect itself.
# Totals: mu_reset moves mu at each season rollover toward the season just
# finished (mu += mu_reset x (season mean - mu)); mu_alpha, mu_reset and
# conv_alpha are tuned on score RMSE (tune_shots.R), not log loss.
# Tails: tail_mix = "gamma" / "invgamma" multiplies the latent (copula)
# deviations of both teams by sqrt(G), a shared game-level draw with
# E[G] = 1 (G ~ Gamma(k, k), or (k - 1) / Gamma(k, 1), which gives t-like
# tails): the shot variance is unchanged on average but the margin is
# sharper in the middle and fatter in the tails. tail_mix = "t_copula"
# replaces the Gaussian copula with a t copula (df = tail_shape): the NB
# marginals are unchanged, only the joint tails. The fast path integrates
# the normal approximation over G for the mixtures; for the t copula it
# keeps the normal approximation (harness only).
# ── Phase 2 (Layer B) ──
# Lineup adjustment at prediction time only: V += beta_lu x (L_home - L_away),
# L from models/lineups.R (named team minus the typical 22 of the last lu_n
# games, rating points). The columns come in on the travel table
# (add_lineups()); without them, or with lineup = "none", nothing changes.
# Each game degrades named -> expected -> none when a level is missing
# (sr_lineup_term), and any error gives "none". The pass (ratings) never
# sees L: Layer A is earned with the lineups that actually played.
# ── Pre-season list adjustment ──
# list_adj = "best22" / "change": at each season rollover, after the carry,
# every team's A and D move by beta_list x ΔList / 2, ΔList = value of its
# best 22 from the new season's list minus its typical 22 late last season
# ("best22") or minus the best 22 of last season's list ("change"); rating
# points, centred over the season's clubs (models/list_adjust.R). Applied in the pass
# and at prediction time by sr_list_shift(), so both see the same ratings.
# Off (list_adj = "none" or beta_list = 0) the ratings are untouched.
# Margin stretch: at prediction time only, the expected shot margin is
# multiplied by `stretch` and the expected total kept (the pass, and so the
# ratings, are unchanged). On 2000-2016 the actual margin regresses on the
# predicted one with slope ~1.07: the means are a little compressed, which
# is what the narrow log-loss-tuned var_scale was making up for.

source(here::here("scripts", "model_v2", "utils.R"))

SR_PARAMS <- list(
  unit          = "shots",   # "shots" or "points"
  start_season  = 1990,
  k             = 0.10,
  k_final       = 1,
  carry         = 0.70,
  expansion     = 3,         # A and D start at -expansion for expansion teams
  expansion_teams = c("Gold Coast", "GWS"),
  mu_alpha      = 0.01,      # EW rate for the league mean (per game)
  conv_alpha    = 0.005,     # EW rate for league conversion
  venue         = "travel",  # "v1", "travel" or "both"
  v_exp         = 0,         # x log(home venue exp / away venue exp)
  hga           = 1.5,       # nominal home team, shots
  b_km          = 0,         # per 1000 km travelled (away minus home)
  b_tz          = 0,         # per hour of time zones crossed (away minus home)
  b_rest        = 0,         # per day of rest (home minus away, capped +-7)
  hga_alpha     = 0,         # EW rate of the adaptive home advantage (0 = fixed)
  conv_layer    = TRUE,
  conv_fixed    = 0.53,      # conv_layer = FALSE: fixed conversion
  conv_team_w   = 0,
  conv_team_alpha = 0.02,
  dist          = "nb",      # "nb" or "normal" (points unit is always normal)
  disp_decay    = 0.997,
  var_scale     = 1,         # multiplies the fitted shot (or points) variance
  temperature   = 1,
  n_samples     = 4000,
  seed          = 2027,
  form_alpha    = 0.3,       # EW rate of the per-team residual "form" (ML layer only)
  record        = FALSE,     # keep a per-game log of pre-game features
  # Phase 1b (defaults reproduce Phase 1)
  vpv           = "none",    # "none", "venue", "state", "venue_state", "home_away" or "team"
  vpv_w         = 0,         # weight of (u_home - u_away) in V
  vpv_n0        = 8,         # shrinkage, pseudo-games at a value of 0
  vpv_decay     = 0.8,       # S and N multiplied by this at each season rollover
  mu_reset      = 0,         # share of mu reset to last season's mean at rollover
  tail_mix      = "none",    # "none", "gamma", "invgamma" or "t_copula"
  tail_shape    = 10,        # gamma / invgamma shape k, or t-copula df
  tail_nodes    = 64,        # quadrature nodes over G for the fast path
  stretch       = 1,         # x expected shot margin at prediction (total kept)
  # Phase 1c (defaults reproduce Phase 1b)
  fast          = "none",    # two-timescale "form": "none", "attdef" or "margin"
  fast_k        = 0,         # learning rate of the fast component (per game)
  fast_decay    = 1,         # its retention each time the team plays
  fast_carry    = 0,         # its season carry
  hga_reset     = 0,         # season reset of the adaptive home advantage
  hga_scale_alpha = 0,       # learning rate of a multiplier on the venue term
  hga_scale_reset = 0,       # season reset of that multiplier
  short_hours   = 144,       # a break shorter than this (hours) is "short"
  b_short       = 0,         # shots, team effect of a short break (home minus away)
  b_bye         = 0,         # team effect of a 10+ day break
  b_cum         = 0,         # per short break in the team's last three (capped diff +-2)
  b_short_travel = 0,        # short break after an interstate game
  mu_season     = "none",    # "none" or "month": within-season profile of mu
  mu_m3 = 0, mu_m4 = 0, mu_m5 = 0, mu_m6 = 0, mu_m7 = 0, mu_m8 = 0, mu_m9 = 0,
  width_wf      = 0,         # >0: var_scale re-fitted each season on this many trailing seasons
  # Phase 2, Layer B (defaults reproduce Phase 1c)
  lineup        = "none",    # prediction-time lineup level: "none", "named" or "expected"
  beta_lu       = 0,         # shots per rating point of (L_home - L_away), named lineups
  beta_lu_exp   = NA,        # the same for the expected-lineup level (NA: beta_lu)
  lu_n          = 8,         # typical-22 window (games); lineup columns lu_*_<n>_h/_a
  lu_cap        = Inf,       # |L_home - L_away| is clamped to this (rating points)
  # Pre-season list adjustment (defaults reproduce Phase 2; list-adjustment.md)
  list_adj      = "none",    # "none", "best22" or "change": shift ratings at the season rollover
  beta_list     = 0,         # shots of margin per rating point of the club's ΔList
  list_delta    = NULL       # named vector "season|team" -> ΔList (NULL: the cached
                             # list_deltas.parquet, loaded when list_adj != "none")
)

sr_params <- function(...) modifyList(SR_PARAMS, list(...))

game_length <- function(season) ifelse(season == 2020, 0.8, 1)

# ── Features ─────────────────────────────────────────────────────────────────
# Pre-game features from the match rows (results not needed) and the
# schedule-only columns of team_games.parquet.

load_travel <- function(tg = NULL, matches = NULL) {
  tg <- tg %||% read_cache(v2_data_dir("team_games.parquet"))
  sch <- sr_schedule_features(tg, matches)
  side <- function(home, pre) {
    tg %>% filter(is_home == home) %>%
      select(game_id, team, km = travel_km, tz = tz_crossed, rest = days_rest) %>%
      left_join(sch %>% select(game_id, team, all_of(SR_SCHEDULE_COLS)), by = c("game_id", "team")) %>%
      select(-team) %>% rename_with(~ paste0(pre, .x), -game_id)
  }
  full_join(side(TRUE, "home_"), side(FALSE, "away_"), by = "game_id")
}

# ── Phase 1c: schedule (rest / fatigue) features ─────────────────────────────
# One row per team-game, built from the fixture only: dates, kick-off times,
# round order and venue states (team_games' `interstate`). No result column
# is read, so a game's features are known when the fixture is.
#   brk          days since the team's previous game this season (NA for its
#                first game, and for the 2020 restart after the suspension)
#   hours_rest   the same break in hours, from the kick-off times (start_utc)
#   short        brk <= 6
#   post_bye     brk 10-29 (a team bye, a league-wide break, or a finals week off)
#   team_bye     the team had no game in the previous home-and-away round
#   n_short3     breaks <= 6 days among the team's last three breaks (this one
#                and the two before it)
#   days2        days from the team's game before last to this one (brk + previous brk)
#   prev_interstate  the team's previous game this season was interstate
#   short_travel short and prev_interstate
SR_SCHEDULE_COLS <- c("brk", "hours_rest", "short", "post_bye", "team_bye", "n_short3",
                      "days2", "prev_interstate", "short_travel")

sr_schedule_features <- function(tg = NULL, matches = NULL) {
  tg <- tg %||% read_cache(v2_data_dir("team_games.parquet"))
  start <- if ("start_utc" %in% names(tg)) tg %>% distinct(game_id, start_utc) else {
    matches <- matches %||% read_cache(v2_data_dir("matches.parquet"))
    matches %>% select(game_id, start_utc)
  }
  tg %>%
    select(game_id, season, date, round_index, is_final, team, interstate, days_rest) %>%
    left_join(start, by = "game_id") %>%
    arrange(team, date, game_id) %>%
    group_by(team, season) %>%
    mutate(
      brk = if_else(!is.na(days_rest) & days_rest <= 30, as.numeric(days_rest), NA_real_),
      hours_rest = if_else(is.na(brk), NA_real_,
                           as.numeric(difftime(start_utc, lag(start_utc), units = "hours"))),
      short = !is.na(brk) & brk <= 6,
      post_bye = !is.na(brk) & brk >= 10,
      team_bye = !is.na(brk) & !is_final & (round_index - lag(round_index)) > 1,
      n_short3 = as.integer(short) + as.integer(coalesce(lag(short), FALSE)) +
        as.integer(coalesce(lag(short, 2), FALSE)),
      days2 = brk + lag(brk),
      prev_interstate = coalesce(lag(interstate), FALSE),
      short_travel = short & prev_interstate
    ) %>%
    ungroup() %>%
    mutate(team_bye = coalesce(team_bye, FALSE)) %>%
    select(game_id, season, date, team, all_of(SR_SCHEDULE_COLS))
}

# Venue and state index for the VPVs: a fixed list from venues.csv, so the
# indices don't depend on which games a run sees. A venue missing from the
# list gets index 0 (no VPV).
.sr_venues <- new.env()
sr_venue_lookup <- function() {
  if (is.null(.sr_venues$v)) {
    v <- read.csv(v2_data_dir("venues.csv"), stringsAsFactors = FALSE)
    v <- v[order(v$venue), c("venue", "state")]
    .sr_venues$v <- list(venue = v$venue, state = v$state,
                         states = sort(unique(v$state)))
  }
  .sr_venues$v
}

# d: rows of matches.parquet (with or without results). Returns a list of
# plain vectors, ordered as d.
sr_features <- function(d, travel, team_index) {
  t <- travel[match(d$game_id, travel$game_id), ]
  z <- function(x) ifelse(is.na(x), 0, x)
  has <- function(col) col %in% names(d)
  num <- function(col) if (has(col)) as.numeric(d[[col]]) else rep(NA_real_, nrow(d))
  rest_diff <- pmin(pmax(z(t$home_rest) - z(t$away_rest), -7), 7)
  rest_diff[is.na(t$home_rest) | is.na(t$away_rest)] <- 0
  vl <- sr_venue_lookup()
  vi <- match(d$venue, vl$venue)
  si <- match(vl$state[vi], vl$states)
  vi[is.na(vi)] <- 0L; si[is.na(si)] <- 0L
  tv <- function(col) if (col %in% names(t)) t[[col]] else rep(NA, nrow(d))
  lgl <- function(col) as.numeric(coalesce(as.logical(tv(col)), FALSE))
  mon <- as.integer(format(as.Date(d$date), "%m"))
  list(
    # Phase 1c schedule features (fixture only; 0 / NA-safe for round 1)
    hrs_h = as.numeric(tv("home_hours_rest")), hrs_a = as.numeric(tv("away_hours_rest")),
    bye_h = lgl("home_post_bye"), bye_a = lgl("away_post_bye"),
    ns3_h = z(as.numeric(tv("home_n_short3"))), ns3_a = z(as.numeric(tv("away_n_short3"))),
    stv_h = lgl("home_short_travel"), stv_a = lgl("away_short_travel"),
    month = pmin(pmax(mon, 3L), 9L),
    n = nrow(d),
    game_id = d$game_id, season = d$season, round_key = d$round_key,
    is_final = d$is_final, date = d$date,
    h = team_index(d$home_team), a = team_index(d$away_team),
    len = game_length(d$season),
    vexp = log(pmax(z(num("home_venue_exp_v1")), 1) / pmax(z(num("away_venue_exp_v1")), 1)),
    km = (z(t$away_km) - z(t$home_km)) / 1000,
    tz = z(t$away_tz) - z(t$home_tz),
    rest = rest_diff, vi = vi, si = si,
    hs = num("home_goals") + num("home_behinds"),
    as = num("away_goals") + num("away_behinds"),
    hg = num("home_goals"), ag = num("away_goals"),
    hp = num("home_points"), ap = num("away_points"),
    # Phase 2: lineup features (NULL without lineup columns on the travel table)
    lu = if (any(startsWith(names(t), "lu_"))) as.data.frame(t[, startsWith(names(t), "lu_"), drop = FALSE]) else NULL
  )
}

# Phase 2 lineup term, in shots (home minus away), for fixtures f[i]. The
# level used per game is "named", "expected" or "none" (missing data or an
# error both fall through to the next level).
sr_lineup_term <- function(f, p, i = seq_len(f$n)) {
  n <- length(i)
  lvl <- p$lineup %||% "none"
  none <- list(term = numeric(n), source = rep("none", n), dL = rep(NA_real_, n))
  if (lvl == "none" || is.null(f$lu)) return(none)
  tryCatch({
    get <- function(level) {
      h <- f$lu[[paste0("lu_", level, "_", p$lu_n, "_h")]]
      a <- f$lu[[paste0("lu_", level, "_", p$lu_n, "_a")]]
      if (is.null(h) || is.null(a)) rep(NA_real_, n) else as.numeric(h[i]) - as.numeric(a[i])
    }
    cap <- p$lu_cap %||% Inf
    clamp <- function(x) pmin(pmax(x, -cap), cap)
    dn <- clamp(if (lvl == "named") get("named") else rep(NA_real_, n))
    de <- clamp(get("exp"))
    be <- if (is.na(p$beta_lu_exp %||% NA)) p$beta_lu else p$beta_lu_exp
    src <- ifelse(!is.na(dn), "named", ifelse(!is.na(de), "expected", "none"))
    term <- ifelse(!is.na(dn), p$beta_lu * dn, ifelse(!is.na(de), be * de, 0))
    if (any(!is.finite(term))) stop("non-finite lineup term")
    list(term = term, source = src, dL = ifelse(!is.na(dn), dn, de))
  }, error = function(e) none)
}

venue_term <- function(f, p, i = seq_len(f$n)) {
  v <- p$hga + p$b_km * f$km[i] + p$b_tz * f$tz[i] + p$b_rest * f$rest[i] + rest_term(f, p, i)
  switch(p$venue,
         v1 = p$hga + p$v_exp * f$vexp[i],
         travel = v,
         both = v + p$v_exp * f$vexp[i],
         stop("unknown venue option ", p$venue))
}

# Phase 1c rest / fatigue terms, in shots, home minus away. Each coefficient
# is the effect on a team of its own condition (negative = it hurts). A
# missing break (a team's first game of the season) counts as not short.
rest_term <- function(f, p, i = seq_len(f$n)) {
  out <- numeric(length(i))
  if (is.null(f$hrs_h)) return(out)
  if ((p$b_short %||% 0) != 0) {
    sh <- coalesce(f$hrs_h[i] < p$short_hours, FALSE)
    sa <- coalesce(f$hrs_a[i] < p$short_hours, FALSE)
    out <- out + p$b_short * (sh - sa)
  }
  if ((p$b_bye %||% 0) != 0) out <- out + p$b_bye * (f$bye_h[i] - f$bye_a[i])
  if ((p$b_cum %||% 0) != 0) out <- out + p$b_cum * pmin(pmax(f$ns3_h[i] - f$ns3_a[i], -2), 2)
  if ((p$b_short_travel %||% 0) != 0) out <- out + p$b_short_travel * (f$stv_h[i] - f$stv_a[i])
  out
}

# Within-season profile of the league mean (shots per team-game), by month
# (February counts as March, October as September). 0 when mu_season = "none".
mu_profile <- function(f, p, i = seq_len(f$n)) {
  if ((p$mu_season %||% "none") == "none") return(numeric(length(i)))
  prof <- c(p$mu_m3, p$mu_m4, p$mu_m5, p$mu_m6, p$mu_m7, p$mu_m8, p$mu_m9)
  prof[f$month[i] - 2L]
}

# ── State and the sequential pass ────────────────────────────────────────────

sr_new_state <- function(n_teams) {
  vl <- sr_venue_lookup()
  nv <- length(vl$venue); ns <- length(vl$states)
  list(att = numeric(n_teams), def = numeric(n_teams),
       # VPV sums (residual) and counts, team x venue and team x state
       Sv = matrix(0, n_teams, nv), Nv = matrix(0, n_teams, nv),
       Ss = matrix(0, n_teams, ns), Ns = matrix(0, n_teams, ns),
       mu_sum = 0, mu_cnt = 0,
       catt = numeric(n_teams), cdef = numeric(n_teams),
       fatt = numeric(n_teams), fdef = numeric(n_teams),
       seen = logical(n_teams), last = rep(-Inf, n_teams),
       mu = NA_real_, conv = NA_real_, season = NA_real_, hadj = 0,
       # EW moments of pre-game residuals (game scale)
       W = 0, SE = 0, SE2 = 0, SR2 = 0, SRR = 0,
       n_games = 0L, log = list(),
       # Phase 1c: fast ("form") components, home-advantage season sums and
       # scale, and the walk-forward width log
       gatt = numeric(n_teams), gdef = numeric(n_teams), gm = numeric(n_teams),
       hg_sum = 0, hg_cnt = 0, hscale = 1, hs_sxy = 0, hs_sxx = 0,
       wlog = matrix(NA_real_, 0, length(SR_WLOG_COLS), dimnames = list(NULL, SR_WLOG_COLS)),
       vs_wf = NA_real_)
}

# Per-game pieces of the score distribution as a function of var_scale
# (pass-time, pre-game state), for the walk-forward width (width_wf > 0).
SR_WLOG_COLS <- c("season", "mh", "ma", "ch", "ca", "rho", "SR2", "SE", "SE2", "hp", "ap")

# Mean negative log density of the (home, away) points under the
# moment-matched bivariate normal, for var_scale vs, from width-log rows.
sr_wlog_logdens <- function(w, vs) {
  ex <- vs * w[, "SR2"] - w[, "SE"]
  q <- ifelse(ex > 0, ex / w[, "SE2"], 0)
  mh <- w[, "mh"]; ma <- w[, "ma"]; ch <- w[, "ch"]; ca <- w[, "ca"]
  vsh <- mh + mh^2 * q; vsa <- ma + ma^2 * q
  ah <- 1 + 5 * ch; aa <- 1 + 5 * ca
  vh <- ah^2 * vsh + 25 * ch * (1 - ch) * mh
  va <- aa^2 * vsa + 25 * ca * (1 - ca) * ma
  cv <- ah * aa * w[, "rho"] * sqrt(vsh * vsa)
  eh <- w[, "hp"] - ah * mh; ea <- w[, "ap"] - aa * ma
  det <- vh * va - cv^2
  qf <- (va * eh^2 - 2 * cv * eh * ea + vh * ea^2) / det
  mean(0.5 * qf + log(2 * pi) + 0.5 * log(det))
}

# var_scale for `season`, fitted on the width log of the `L` seasons before it.
sr_width_fit <- function(wlog, season, L, lo = 0.5, hi = 2) {
  w <- wlog[wlog[, "season"] >= season - L & wlog[, "season"] < season, , drop = FALSE]
  w <- w[stats::complete.cases(w), , drop = FALSE]
  if (nrow(w) < 50) return(NA_real_)
  stats::optimize(function(v) sr_wlog_logdens(w, v), c(lo, hi), tol = 1e-4)$minimum
}

# Columns recorded per processed game when params$record is TRUE: the
# pre-game backbone view of the game (all known before it started) plus its
# result. Used as training data by the residual ML layer (residual_ml.R).
SR_LOG_COLS <- c("game_id", "season", "round_key", "is_final", "len",
                 "mh", "ma", "conv", "V", "att_h", "def_h", "att_a", "def_a",
                 "form_att_h", "form_def_h", "form_att_a", "form_def_a",
                 "km", "tz", "rest", "vexp", "exp_margin", "margin", "vpv")

sr_grow <- function(st, n_teams) {
  k <- n_teams - length(st$att)
  if (k > 0) {
    st$att <- c(st$att, numeric(k)); st$def <- c(st$def, numeric(k))
    st$catt <- c(st$catt, numeric(k)); st$cdef <- c(st$cdef, numeric(k))
    st$fatt <- c(st$fatt, numeric(k)); st$fdef <- c(st$fdef, numeric(k))
    st$seen <- c(st$seen, logical(k)); st$last <- c(st$last, rep(-Inf, k))
    for (nm in c("gatt", "gdef", "gm")) st[[nm]] <- c(st[[nm]] %||% numeric(0), numeric(k))
    for (nm in c("Sv", "Nv", "Ss", "Ns"))
      st[[nm]] <- rbind(st[[nm]], matrix(0, k, ncol(st[[nm]])))
  }
  st
}

# Season rollover of the Phase 1b state: VPV decay and the mu reset. Used
# by the pass (when a new season's first game is processed) and at predict
# time (sr_regress), so both see the same numbers.
sr_rollover_1b <- function(st, p) {
  if (p$vpv != "none" && p$vpv_decay != 1) {
    d <- p$vpv_decay
    st$Sv <- st$Sv * d; st$Nv <- st$Nv * d; st$Ss <- st$Ss * d; st$Ns <- st$Ns * d
  }
  if (p$mu_reset != 0 && st$mu_cnt > 0)
    st$mu <- st$mu + p$mu_reset * (st$mu_sum / st$mu_cnt - st$mu)
  st$mu_sum <- 0; st$mu_cnt <- 0
  st
}

# Season rollover of the Phase 1c state, into `season`. The pass does the
# same inline (sr_process), and a test checks the two agree.
sr_rollover_1c <- function(st, p, season) {
  if (p$fast != "none") {
    st$gatt <- st$gatt * p$fast_carry; st$gdef <- st$gdef * p$fast_carry
    st$gm <- st$gm * p$fast_carry
  }
  if (p$hga_reset != 0 && (st$hg_cnt %||% 0) > 0)
    st$hadj <- st$hadj + p$hga_reset * (st$hg_sum / st$hg_cnt - st$hadj)
  st$hg_sum <- 0; st$hg_cnt <- 0
  if (p$hga_scale_reset != 0 && (st$hs_sxx %||% 0) > 0)
    st$hscale <- st$hscale + p$hga_scale_reset * (st$hs_sxy / st$hs_sxx - st$hscale)
  st$hs_sxy <- 0; st$hs_sxx <- 0
  if (p$width_wf > 0) st$vs_wf <- sr_width_fit(st$wlog, season, p$width_wf)
  st
}

# VPV of teams t at venues vi / states si (vectorised). 0 where there is no
# venue (index 0) or no games.
sr_vpv_value <- function(st, p, t, vi, si) {
  n0 <- p$vpv_n0
  out <- numeric(length(t))
  if (p$vpv == "none") return(out)
  if (p$vpv == "team") { si <- rep(1L, length(t)); p$vpv <- "state" }
  okv <- vi > 0; oks <- si > 0
  us <- numeric(length(t))
  if (any(oks)) {
    ix <- cbind(t[oks], si[oks])
    us[oks] <- st$Ss[ix] / (st$Ns[ix] + n0)
  }
  if (p$vpv == "state") return(us)
  uv <- numeric(length(t))
  if (any(okv)) {
    ix <- cbind(t[okv], vi[okv])
    prior <- if (p$vpv == "venue_state") n0 * us[okv] else 0
    uv[okv] <- (st$Sv[ix] + prior) / (st$Nv[ix] + n0)
  }
  if (p$vpv == "venue_state") uv[!okv] <- us[!okv]
  uv
}

# Pre-season list shift of the ratings into `season` (list_adj, beta_list,
# list_delta). Teams without a ΔList for the season are not moved.
sr_list_on <- function(p) (p$list_adj %||% "none") != "none" && (p$beta_list %||% 0) != 0
sr_list_shift <- function(att, def, p, season, team_names) {
  if (!sr_list_on(p) || is.null(team_names) || is.null(p$list_delta)) return(list(att = att, def = def))
  n <- min(length(att), length(team_names))
  x <- unname(p$list_delta[paste(season, team_names[seq_len(n)], sep = "|")])
  x[is.na(x)] <- 0
  sh <- p$beta_list * x / 2
  att[seq_len(n)] <- att[seq_len(n)] + sh; def[seq_len(n)] <- def[seq_len(n)] + sh
  list(att = att, def = def)
}

# Column of list_deltas.parquet for each list_adj definition.
ls_column <- function(type) switch(type, best22 = "dlist", change = "dchange",
                                   stop("unknown list_adj ", type))

# The cached ΔList table as the named vector the model takes, when needed.
sr_list_resolve <- function(p) {
  if ((p$list_adj %||% "none") != "none" && is.null(p$list_delta)) {
    ld <- read_cache(v2_data_dir("list_deltas.parquet"))
    p$list_delta <- setNames(ld[[ls_column(p$list_adj)]], paste(ld$season, ld$team, sep = "|"))
  }
  p
}

sr_regress <- function(st, p, season, team_names = NULL) {
  if (!is.na(st$season) && season > st$season) {
    st$att <- st$att * p$carry; st$def <- st$def * p$carry
    sh <- sr_list_shift(st$att, st$def, p, season, team_names)
    st$att <- sh$att; st$def <- sh$def
    st$catt <- st$catt * p$carry; st$cdef <- st$cdef * p$carry
    st <- sr_rollover_1b(st, p)
    st <- sr_rollover_1c(st, p, season)
  }
  st$season <- season
  st
}

sr_init_teams <- function(st, p, ids, team_names) {
  new <- unique(ids[!st$seen[ids]])
  for (t in new) {
    e <- if (team_names[t] %in% p$expansion_teams) -p$expansion else 0
    st$att[t] <- e; st$def[t] <- e; st$seen[t] <- TRUE
  }
  st
}

# Process completed games f[idx] in order. Returns the updated state.
sr_process <- function(st, f, idx, p, team_names) {
  pts <- p$unit == "points"
  att <- st$att; def <- st$def; catt <- st$catt; cdef <- st$cdef
  fatt <- st$fatt; fdef <- st$fdef; fa <- p$form_alpha
  rec <- isTRUE(p$record)
  if (rec) lg <- matrix(NA_real_, length(idx), length(SR_LOG_COLS),
                        dimnames = list(NULL, SR_LOG_COLS))
  seen <- st$seen; last <- st$last
  mu <- st$mu; conv <- st$conv; season <- st$season
  hadj <- st$hadj %||% 0; ha <- p$hga_alpha %||% 0
  W <- st$W; SE <- st$SE; SE2 <- st$SE2; SR2 <- st$SR2; SRR <- st$SRR
  dec <- p$disp_decay
  V <- venue_term(f, p, idx)
  use_vpv <- p$vpv != "none"
  vmode <- p$vpv; n0 <- p$vpv_n0; vw <- p$vpv_w
  Sv <- st$Sv; Nv <- st$Nv; Ss <- st$Ss; Ns <- st$Ns
  mu_sum <- st$mu_sum %||% 0; mu_cnt <- st$mu_cnt %||% 0
  # Phase 1c state
  fmode <- p$fast %||% "none"; fk <- p$fast_k; fd <- p$fast_decay
  gatt <- st$gatt %||% numeric(length(att)); gdef <- st$gdef %||% numeric(length(att))
  gm <- st$gm %||% numeric(length(att))
  hscale <- st$hscale %||% 1; hsa <- p$hga_scale_alpha %||% 0
  hg_sum <- st$hg_sum %||% 0; hg_cnt <- st$hg_cnt %||% 0
  hs_sxy <- st$hs_sxy %||% 0; hs_sxx <- st$hs_sxx %||% 0
  vs_wf <- st$vs_wf %||% NA_real_
  wf <- (p$width_wf %||% 0) > 0
  if (wf) {
    wl0 <- st$wlog %||% matrix(NA_real_, 0, length(SR_WLOG_COLS))
    nwl <- nrow(wl0)
    wl <- rbind(wl0, matrix(NA_real_, length(idx), length(SR_WLOG_COLS)))
    colnames(wl) <- SR_WLOG_COLS
  }
  prof <- mu_profile(f, p, idx)
  list_on <- sr_list_on(p)
  for (j in seq_along(idx)) {
    i <- idx[j]
    s <- f$season[i]
    if (!is.na(season) && s > season) {
      att <- att * p$carry; def <- def * p$carry
      if (list_on) { sh <- sr_list_shift(att, def, p, s, team_names); att <- sh$att; def <- sh$def }
      catt <- catt * p$carry; cdef <- cdef * p$carry
      if (use_vpv && p$vpv_decay != 1) {
        Sv <- Sv * p$vpv_decay; Nv <- Nv * p$vpv_decay
        Ss <- Ss * p$vpv_decay; Ns <- Ns * p$vpv_decay
      }
      if (p$mu_reset != 0 && mu_cnt > 0) mu <- mu + p$mu_reset * (mu_sum / mu_cnt - mu)
      mu_sum <- 0; mu_cnt <- 0
      # Phase 1c rollover: the same function as at predict time
      r1c <- sr_rollover_1c(list(gatt = gatt, gdef = gdef, gm = gm, hadj = hadj,
                                 hg_sum = hg_sum, hg_cnt = hg_cnt, hscale = hscale,
                                 hs_sxy = hs_sxy, hs_sxx = hs_sxx, vs_wf = vs_wf,
                                 wlog = if (wf) wl[seq_len(nwl), , drop = FALSE] else NULL),
                            p, s)
      gatt <- r1c$gatt; gdef <- r1c$gdef; gm <- r1c$gm; hadj <- r1c$hadj
      hg_sum <- r1c$hg_sum; hg_cnt <- r1c$hg_cnt; hscale <- r1c$hscale
      hs_sxy <- r1c$hs_sxy; hs_sxx <- r1c$hs_sxx; vs_wf <- r1c$vs_wf
    }
    season <- s
    h <- f$h[i]; a <- f$a[i]
    for (t in c(h, a)) if (!seen[t]) {
      e0 <- if (team_names[t] %in% p$expansion_teams) -p$expansion else 0
      att[t] <- e0; def[t] <- e0; seen[t] <- TRUE
    }
    last[h] <- s; last[a] <- s
    len <- f$len[i]
    yh <- if (pts) f$hp[i] else f$hs[i]
    ya <- if (pts) f$ap[i] else f$as[i]
    if (is.na(mu)) mu <- (yh + ya) / (2 * len)
    if (!pts && is.na(conv)) conv <- (f$hg[i] + f$ag[i]) / (yh + ya)
    vv <- 0
    if (use_vpv && vmode == "home_away") {
      uh <- Ss[h, 1] / (Ns[h, 1] + n0); ua <- Ss[a, 2] / (Ns[a, 2] + n0)
      vv <- vw * (uh - ua)
    } else if (use_vpv) {
      vi <- f$vi[i]; si <- if (vmode == "team") 1L else f$si[i]
      us_h <- if (si > 0) Ss[h, si] / (Ns[h, si] + n0) else 0
      us_a <- if (si > 0) Ss[a, si] / (Ns[a, si] + n0) else 0
      if (vmode %in% c("state", "team")) { uh <- us_h; ua <- us_a }
      else if (vi > 0) {
        ph <- if (vmode == "venue_state") n0 * us_h else 0
        pa <- if (vmode == "venue_state") n0 * us_a else 0
        uh <- (Sv[h, vi] + ph) / (Nv[h, vi] + n0)
        ua <- (Sv[a, vi] + pa) / (Nv[a, vi] + n0)
      } else if (vmode == "venue_state") { uh <- us_h; ua <- us_a }
      else { uh <- 0; ua <- 0 }
      vv <- vw * (uh - ua)
    }
    gmv <- if (fmode == "margin") gm[h] - gm[a] else 0
    Vj <- hscale * V[j] + hadj + vv + gmv
    Eh <- mu + prof[j] + att[h] + gatt[h] - def[a] - gdef[a] + Vj / 2
    Ea <- mu + prof[j] + att[a] + gatt[a] - def[h] - gdef[h] - Vj / 2
    mh <- Eh * len; ma <- Ea * len
    rh <- yh - mh; ra <- ya - ma
    if (wf && !pts) {
      # this game's distribution pieces from the pre-game state (as sr_predict_moments)
      ch0 <- min(max(conv + p$conv_team_w * (catt[h] + cdef[a]), 0.3), 0.75)
      ca0 <- min(max(conv + p$conv_team_w * (catt[a] + cdef[h]), 0.3), 0.75)
      rho0 <- if (SR2 > 0) max(min(2 * SRR / SR2, 0.95), -0.95) else 0
      nwl <- nwl + 1L
      wl[nwl, ] <- c(s, max(mh, 1), max(ma, 1), ch0, ca0, rho0, SR2, SE, SE2, f$hp[i], f$ap[i])
    }
    W <- dec * W + 1; SE <- dec * SE + mh + ma; SE2 <- dec * SE2 + mh^2 + ma^2
    SR2 <- dec * SR2 + rh^2 + ra^2; SRR <- dec * SRR + rh * ra
    if (rec) {
      cc <- if (pts) NA_real_ else conv
      # the backbone's prediction for this game: stretched like sr_predict_moments
      ls <- p$stretch %||% 1
      mhr <- (mh + ma + ls * (mh - ma)) / 2; mar <- (mh + ma - ls * (mh - ma)) / 2
      em <- if (pts) mhr - mar else (1 + 5 * cc) * (mhr - mar)
      lg[j, ] <- c(f$game_id[i], s, f$round_key[i], isTRUE(f$is_final[i]), len,
                   mhr, mar, cc, Vj, att[h], def[h], att[a], def[a],
                   fatt[h], fdef[h], fatt[a], fdef[a],
                   f$km[i], f$tz[i], f$rest[i], f$vexp[i], em, f$hp[i] - f$ap[i], vv)
    }
    K <- p$k * (if (isTRUE(f$is_final[i])) p$k_final else 1)
    eh <- yh / len - Eh; ea <- ya / len - Ea
    att[h] <- att[h] + K * eh; def[a] <- def[a] - K * eh
    att[a] <- att[a] + K * ea; def[h] <- def[h] - K * ea
    fatt[h] <- fatt[h] + fa * (eh - fatt[h]); fdef[a] <- fdef[a] + fa * (-eh - fdef[a])
    fatt[a] <- fatt[a] + fa * (ea - fatt[a]); fdef[h] <- fdef[h] + fa * (-ea - fdef[h])
    act <- seen & last >= s - 1
    att[act] <- att[act] - mean(att[act]); def[act] <- def[act] - mean(def[act])
    if (fmode == "attdef") {
      gatt[h] <- fd * gatt[h] + fk * eh; gdef[a] <- fd * gdef[a] - fk * eh
      gatt[a] <- fd * gatt[a] + fk * ea; gdef[h] <- fd * gdef[h] - fk * ea
      gatt[act] <- gatt[act] - mean(gatt[act]); gdef[act] <- gdef[act] - mean(gdef[act])
    } else if (fmode == "margin") {
      gm[h] <- fd * gm[h] + fk * (eh - ea); gm[a] <- fd * gm[a] - fk * (eh - ea)
      gm[act] <- gm[act] - mean(gm[act])
    }
    mu <- mu + p$mu_alpha * ((yh + ya) / (2 * len) - prof[j] - mu)
    mu_sum <- mu_sum + ((yh + ya) / (2 * len) - prof[j]); mu_cnt <- mu_cnt + 1
    # home edge beyond the static venue term: for the season resets
    hg_sum <- hg_sum + (eh - ea) + hadj; hg_cnt <- hg_cnt + 1
    hs_sxy <- hs_sxy + V[j] * ((eh - ea) + hscale * V[j]); hs_sxx <- hs_sxx + V[j]^2
    hadj <- hadj + ha * (eh - ea)
    if (hsa != 0) hscale <- hscale + hsa * V[j] * (eh - ea)
    if (use_vpv && vmode == "home_away") {
      r0 <- eh - ea + vv
      Ss[h, 1] <- Ss[h, 1] + r0; Ns[h, 1] <- Ns[h, 1] + 1
      Ss[a, 2] <- Ss[a, 2] - r0; Ns[a, 2] <- Ns[a, 2] + 1
    } else if (use_vpv) {
      # base residual: the margin error before the VPV term, home side
      r0 <- eh - ea + vv
      if (vi > 0) {
        Sv[h, vi] <- Sv[h, vi] + r0; Nv[h, vi] <- Nv[h, vi] + 1
        Sv[a, vi] <- Sv[a, vi] - r0; Nv[a, vi] <- Nv[a, vi] + 1
      }
      if (si > 0) {
        Ss[h, si] <- Ss[h, si] + r0; Ns[h, si] <- Ns[h, si] + 1
        Ss[a, si] <- Ss[a, si] - r0; Ns[a, si] <- Ns[a, si] + 1
      }
    }
    if (!pts) {
      ch <- if (yh > 0) f$hg[i] / yh - conv else 0
      ca <- if (ya > 0) f$ag[i] / ya - conv else 0
      ta <- p$conv_team_alpha
      catt[h] <- catt[h] + ta * (ch - catt[h]); cdef[a] <- cdef[a] + ta * (ch - cdef[a])
      catt[a] <- catt[a] + ta * (ca - catt[a]); cdef[h] <- cdef[h] + ta * (ca - cdef[h])
      conv <- conv + p$conv_alpha * ((f$hg[i] + f$ag[i]) / (yh + ya) - conv)
    }
  }
  st$att <- att; st$def <- def; st$catt <- catt; st$cdef <- cdef
  st$fatt <- fatt; st$fdef <- fdef
  if (rec) st$log[[length(st$log) + 1]] <- lg
  st$seen <- seen; st$last <- last; st$mu <- mu; st$conv <- conv
  st$hadj <- hadj
  st$gatt <- gatt; st$gdef <- gdef; st$gm <- gm
  st$hg_sum <- hg_sum; st$hg_cnt <- hg_cnt; st$hscale <- hscale
  st$hs_sxy <- hs_sxy; st$hs_sxx <- hs_sxx; st$vs_wf <- vs_wf
  if (wf) st$wlog <- wl[seq_len(nwl), , drop = FALSE]
  st$Sv <- Sv; st$Nv <- Nv; st$Ss <- Ss; st$Ns <- Ns
  st$mu_sum <- mu_sum; st$mu_cnt <- mu_cnt
  st$season <- season
  st$W <- W; st$SE <- SE; st$SE2 <- SE2; st$SR2 <- SR2; st$SRR <- SRR
  st$n_games <- st$n_games + length(idx)
  st
}

# Walk-forward distribution parameters from the residual moments.
sr_dist_params <- function(st, p) {
  vs <- p$var_scale
  # walk-forward width: the var_scale fitted on the trailing seasons
  if ((p$width_wf %||% 0) > 0 && !is.na(st$vs_wf %||% NA_real_)) vs <- st$vs_wf
  rho <- if (st$SR2 > 0) max(min(2 * st$SRR / st$SR2, 0.95), -0.95) else 0
  if (p$unit == "points" || p$dist == "normal") {
    list(sd = sqrt(vs * st$SR2 / (2 * st$W)), size = NA_real_, rho = rho)
  } else {
    # Var(shots) = m + m^2 / r  =>  r = sum(m^2) / (sum(resid^2) - sum(m)),
    # then var_scale multiplies the whole variance.
    excess <- vs * st$SR2 - st$SE
    size <- if (excess > 0) st$SE2 / excess else Inf
    list(sd = NA_real_, size = size, rho = rho)
  }
}

# ── Prediction from a state ──────────────────────────────────────────────────
# Means and the analytic (normal) probability for fixtures f[idx].
sr_predict_moments <- function(st, f, idx, p, team_names) {
  if (length(idx) == 0) return(NULL)
  s <- max(f$season[idx])
  st <- sr_grow(st, max(c(f$h[idx], f$a[idx])))
  st <- sr_regress(st, p, s, team_names)
  st <- sr_init_teams(st, p, c(f$h[idx], f$a[idx]), team_names)
  h <- f$h[idx]; a <- f$a[idx]; len <- f$len[idx]
  vpv <- if (p$vpv == "none") numeric(length(idx)) else if (p$vpv == "home_away") {
    p$vpv_w * (st$Ss[cbind(h, 1L)] / (st$Ns[cbind(h, 1L)] + p$vpv_n0) -
               st$Ss[cbind(a, 2L)] / (st$Ns[cbind(a, 2L)] + p$vpv_n0))
  } else p$vpv_w * (sr_vpv_value(st, p, h, f$vi[idx], f$si[idx]) -
                    sr_vpv_value(st, p, a, f$vi[idx], f$si[idx]))
  gmv <- if (p$fast == "margin") st$gm[h] - st$gm[a] else 0
  lu <- sr_lineup_term(f, p, idx)
  V <- (st$hscale %||% 1) * venue_term(f, p, idx) + (st$hadj %||% 0) + vpv + gmv + lu$term
  prof <- mu_profile(f, p, idx)
  gatt <- st$gatt %||% numeric(length(st$att)); gdef <- st$gdef %||% numeric(length(st$att))
  mh <- (st$mu + prof + st$att[h] + gatt[h] - st$def[a] - gdef[a] + V / 2) * len
  ma <- (st$mu + prof + st$att[a] + gatt[a] - st$def[h] - gdef[h] - V / 2) * len
  if (!is.null(p$stretch) && p$stretch != 1) {
    tot <- mh + ma; dm <- p$stretch * (mh - ma)
    mh <- (tot + dm) / 2; ma <- (tot - dm) / 2
  }
  mh <- pmax(mh, 1); ma <- pmax(ma, 1)
  dp <- sr_dist_params(st, p)
  if (p$unit == "points") {
    ph <- mh; pa <- ma
    vh <- va <- (dp$sd * len)^2
    cv <- dp$rho * vh
    ch <- ca <- NA_real_
  } else {
    if (p$conv_layer) {
      ch <- st$conv + p$conv_team_w * (st$catt[h] + st$cdef[a])
      ca <- st$conv + p$conv_team_w * (st$catt[a] + st$cdef[h])
      ch <- pmin(pmax(ch, 0.3), 0.75); ca <- pmin(pmax(ca, 0.3), 0.75)
    } else {
      ch <- ca <- rep(p$conv_fixed, length(idx))
    }
    vsh <- if (p$dist == "normal") (dp$sd * len)^2 else mh + mh^2 / dp$size
    vsa <- if (p$dist == "normal") (dp$sd * len)^2 else ma + ma^2 / dp$size
    ah <- 1 + 5 * ch; aa <- 1 + 5 * ca
    bin <- if (p$conv_layer) 1 else 0
    ph <- ah * mh; pa <- aa * ma
    vh <- ah^2 * vsh + bin * 25 * ch * (1 - ch) * mh
    va <- aa^2 * vsa + bin * 25 * ca * (1 - ca) * ma
    cv <- ah * aa * dp$rho * sqrt(vsh * vsa)
  }
  msd <- sqrt(vh + va - 2 * cv)
  prob <- pnorm((ph - pa) / msd)
  # shot (G-scaled) and binomial parts of each team's score variance
  if (p$unit == "points") { svh <- vh; sva <- va; bvh <- bva <- 0 } else {
    svh <- ah^2 * vsh; sva <- aa^2 * vsa
    bvh <- vh - svh; bva <- va - sva
  }
  if (p$unit != "points" && p$tail_mix %in% c("gamma", "invgamma")) {
    # Margin variance = G x (shot part) + binomial part, G shared by both
    # teams with E[G] = 1: integrate the normal probability over G.
    vshot <- ah^2 * vsh + aa^2 * vsa - 2 * cv
    vbin <- pmax(msd^2 - vshot, 0)
    G <- sr_tail_nodes(p)
    prob <- rowMeans(pnorm((ph - pa) / sqrt(outer(vshot, G) + vbin)))
  }
  list(game_id = f$game_id[idx], mh = mh, ma = ma, ch = ch, ca = ca,
       pred_home_score = ph, pred_away_score = pa,
       mean_margin = ph - pa, sd_margin = msd,
       prob_normal = prob, vpv = vpv, lu_term = lu$term, lu_source = lu$source, lu_dL = lu$dL,
       var_h = vh, var_a = va, cov_ha = cv, svar_h = svh, svar_a = sva,
       size = dp$size, sd = dp$sd, rho = dp$rho, len = len,
       var_scale_used = if ((p$width_wf %||% 0) > 0 && !is.na(st$vs_wf %||% NA_real_)) st$vs_wf else p$var_scale,
       hadj = st$hadj %||% 0, hscale = st$hscale %||% 1,
       conv = st$conv, V = V,
       att_h = st$att[h], def_h = st$def[h], att_a = st$att[a], def_a = st$def[a],
       form_att_h = st$fatt[h], form_def_h = st$fdef[h],
       form_att_a = st$fatt[a], form_def_a = st$fdef[a],
       km = f$km[idx], tz = f$tz[idx], rest = f$rest[idx], vexp = f$vexp[idx],
       round_key = f$round_key[idx], is_final = f$is_final[idx],
       season = f$season[idx])
}

# Quadrature nodes for the game-level variance multiplier G (E[G] = 1):
# quantiles at the midpoints of tail_nodes equal-probability bins.
sr_tail_nodes <- function(p) {
  u <- (seq_len(p$tail_nodes) - 0.5) / p$tail_nodes
  k <- p$tail_shape
  switch(p$tail_mix,
         gamma = qgamma(u, shape = k, rate = k),
         invgamma = (k - 1) / qgamma(1 - u, shape = k, rate = 1),
         stop("no nodes for tail_mix ", p$tail_mix))
}

# Draws of G for the simulator (E[G] = 1).
sr_tail_draw <- function(n, p) {
  k <- p$tail_shape
  switch(p$tail_mix,
         gamma = rgamma(n, shape = k, rate = k),
         invgamma = (k - 1) / rgamma(n, shape = k, rate = 1),
         t_copula = k / rchisq(n, df = k))
}

# Simulate n (home, away) scores for one game. Reproducible: the seed is
# derived from p$seed and the game id, so it doesn't depend on run order.
# The tail draws come after the Phase 1 draws, so tail_mix = "none" gives
# exactly the Phase 1 samples.
sr_simulate_one <- function(mo, j, p) {
  n <- p$n_samples
  set.seed(p$seed + mo$game_id[j])
  z1 <- rnorm(n); z2 <- rnorm(n)
  u1 <- runif(n); u2 <- runif(n)
  rho <- mo$rho
  zh <- z1; za <- rho * z1 + sqrt(1 - rho^2) * z2
  tm <- p$tail_mix %||% "none"
  if (tm != "none" && p$unit != "points") {
    G <- sqrt(sr_tail_draw(n, p))
    zh <- G * zh; za <- G * za
    if (tm == "t_copula") {
      # back to the normal scale, so pnorm() below gives t-copula uniforms
      zh <- qnorm(pt(zh, df = p$tail_shape)); za <- qnorm(pt(za, df = p$tail_shape))
    }
    # keep the quantiles finite (pnorm(8) is 1 - 6e-16)
    zh <- pmin(pmax(zh, -8), 8); za <- pmin(pmax(za, -8), 8)
  }
  if (p$unit == "points") {
    sd <- mo$sd * mo$len[j]
    hs <- pmax(round(mo$mh[j] + sd * zh), 0)
    as <- pmax(round(mo$ma[j] + sd * za), 0)
    return(cbind(home = hs, away = as))
  }
  shots <- function(m, z) {
    if (p$dist == "normal") pmax(round(m + mo$sd * mo$len[j] * z), 0)
    else if (is.finite(mo$size)) qnbinom(pnorm(z), size = mo$size, mu = m)
    else qpois(pnorm(z), m)
  }
  sh <- shots(mo$mh[j], zh); sa <- shots(mo$ma[j], za)
  if (p$conv_layer) {
    gh <- qbinom(u1, sh, mo$ch[j]); ga <- qbinom(u2, sa, mo$ca[j])
    cbind(home = sh + 5 * gh, away = sa + 5 * ga)
  } else {
    cbind(home = round(sh * (1 + 5 * p$conv_fixed)),
          away = round(sa * (1 + 5 * p$conv_fixed)))
  }
}

samples_prob <- function(s) {
  m <- s[, 1] - s[, 2]
  mean(m > 0) + 0.5 * mean(m == 0)
}
samples_margin <- function(s) stats::median(s[, 1] - s[, 2])

apply_temperature <- function(prob, temp) {
  if (temp == 1) return(prob)
  pp <- pmin(pmax(prob, 1e-6), 1 - 1e-6)
  plogis(temp * qlogis(pp))
}

# ── Harness wrapper ──────────────────────────────────────────────────────────
# The pass is cached on the history: if the new history extends the cached
# one (same games, in the same order, plus later ones), only the new games
# are processed. Otherwise it starts again from start_season. The state only
# ever sees the history the harness passes in.

shots_ratings_model <- function(params = SR_PARAMS, name = "Shots ratings",
                                travel = NULL, samples = TRUE,
                                keep_samples = TRUE) {
  p <- sr_list_resolve(modifyList(SR_PARAMS, params))
  travel <- travel %||% load_travel()
  teams <- character(0)
  team_index <- function(x) {
    new <- setdiff(unique(x), teams)
    if (length(new)) teams <<- c(teams, new)
    match(x, teams)
  }
  cache <- new.env()
  cache$ids <- integer(0); cache$state <- NULL

  fit <- function(history) {
    h <- history %>% filter(season >= p$start_season)
    ids <- h$game_id
    nc <- length(cache$ids)
    if (!is.null(cache$state) && nc <= length(ids) &&
        identical(cache$ids, ids[seq_len(nc)])) {
      new <- h[-seq_len(nc), ]
    } else {
      cache$state <- sr_new_state(0)
      new <- h
    }
    if (nrow(new)) {
      f <- sr_features(new, travel, team_index)
      st <- sr_grow(cache$state, length(teams))
      cache$state <- sr_process(st, f, seq_len(f$n), p, teams)
    }
    cache$ids <- ids
    cache$state
  }

  m <- new_model(name, function(history, fixtures, context) {
    st <- fit(history)
    f <- sr_features(fixtures, travel, team_index)
    st <- sr_grow(st, length(teams))
    mo <- sr_predict_moments(st, f, seq_len(f$n), p, teams)
    out <- tibble(game_id = mo$game_id,
                  pred_home_score = mo$pred_home_score,
                  pred_away_score = mo$pred_away_score,
                  mean_margin = mo$mean_margin, sd_margin = mo$sd_margin,
                  prob_normal = mo$prob_normal)
    if (p$width_wf > 0) out$var_scale_used <- mo$var_scale_used
    if ((p$lineup %||% "none") != "none") {
      out$lu_term <- mo$lu_term; out$lineup_source <- mo$lu_source; out$lu_dL <- mo$lu_dL
    }
    if (p$hga_alpha != 0 || p$hga_reset != 0 || p$hga_scale_alpha != 0 || p$hga_scale_reset != 0) {
      out$hadj <- mo$hadj; out$hscale <- mo$hscale
    }
    if (samples) {
      old <- if (exists(".Random.seed", globalenv())) get(".Random.seed", globalenv()) else NULL
      sims <- lapply(seq_len(f$n), function(j) sr_simulate_one(mo, j, p))
      if (!is.null(old)) assign(".Random.seed", old, globalenv())
      out$prob_raw <- vapply(sims, samples_prob, numeric(1))
      out$pred_margin <- vapply(sims, samples_margin, numeric(1))
      if (keep_samples) out$score_samples <- sims
    } else {
      out$prob_raw <- mo$prob_normal
      out$pred_margin <- mo$mean_margin
    }
    out$prob_home <- apply_temperature(out$prob_raw, p$temperature)
    out
  })
  m$params <- p
  m$travel <- travel
  m$state <- function() list(state = cache$state, teams = teams)
  m
}

# ── Fast walk-forward (for tuning) ───────────────────────────────────────────
# Same semantics as walk_forward(mode = "round"): each round is predicted
# from the state after every game dated before the round's first game. Uses
# the analytic normal probability and the mean margin, so no sampling.
# `prep` comes from sr_prepare() and is reused across parameter sets.

sr_prepare <- function(matches, travel = NULL, start_season = 1990) {
  travel <- travel %||% load_travel()
  m <- matches %>% filter(season >= start_season, !is.na(result)) %>%
    arrange(date, game_id)
  teams <- sort(unique(c(m$home_team, m$away_team)))
  f <- sr_features(m, travel, function(x) match(x, teams))
  rounds <- m %>% group_by(season, round_key) %>%
    summarise(cutoff = min(date), .groups = "drop") %>% arrange(round_key)
  list(m = m, f = f, teams = teams, rounds = rounds)
}

sr_fast_backtest <- function(prep, params, seasons = 2000:2016) {
  p <- sr_list_resolve(modifyList(SR_PARAMS, params))
  f <- prep$f
  st <- sr_new_state(length(prep$teams))
  done <- 0L
  rounds <- prep$rounds %>% filter(season <= max(seasons))
  res <- vector("list", nrow(rounds))
  for (r in seq_len(nrow(rounds))) {
    upto <- sum(f$date < rounds$cutoff[r])
    if (upto > done) {
      st <- sr_process(st, f, (done + 1):upto, p, prep$teams)
      done <- upto
    }
    if (!rounds$season[r] %in% seasons) next
    idx <- which(f$round_key == rounds$round_key[r])
    mo <- sr_predict_moments(st, f, idx, p, prep$teams)
    res[[r]] <- tibble(game_id = mo$game_id, prob = mo$prob_normal,
                       mean_margin = mo$mean_margin, sd_margin = mo$sd_margin,
                       svar_h = mo$svar_h, svar_a = mo$svar_a, cov_ha = mo$cov_ha,
                       var_h = mo$var_h, var_a = mo$var_a,
                       pred_home_score = mo$pred_home_score,
                       pred_away_score = mo$pred_away_score,
                       lu_term = mo$lu_term, lineup_source = mo$lu_source)
  }
  out <- bind_rows(res)
  out %>% left_join(prep$m %>% select(game_id, season, round_key, home_team, away_team,
                                      venue, home_points, away_points, margin, result,
                                      is_final),
                    by = "game_id") %>%
    mutate(prob = apply_temperature(prob, p$temperature))
}

sr_fast_loss <- function(prep, params, seasons = 2000:2016) {
  b <- sr_fast_backtest(prep, params, seasons)
  p <- pmin(pmax(b$prob, 1e-9), 1 - 1e-9)
  mean(-(b$result * log(p) + (1 - b$result) * log(1 - p)))
}

# Walk-forward mean negative log density of the actual (home, away) score
# pair, under the moment-matched bivariate normal (integrated over G for a
# tail mixture). A proper score of the whole score distribution: it sees
# the width, the tails and the correlation, which log loss mostly doesn't.
# Used to choose the distribution for the simulations (Phase 3).
sr_score_logdens <- function(b, p) {
  p <- modifyList(SR_PARAMS, p)
  eh <- b$home_points - b$pred_home_score; ea <- b$away_points - b$pred_away_score
  bh <- b$var_h - b$svar_h; ba <- b$var_a - b$svar_a
  dens <- function(G) {
    vh <- G * b$svar_h + bh; va <- G * b$svar_a + ba; cv <- G * b$cov_ha
    det <- vh * va - cv^2
    q <- (va * eh^2 - 2 * cv * eh * ea + vh * ea^2) / det
    exp(-0.5 * q) / (2 * pi * sqrt(det))
  }
  d <- if (p$tail_mix %in% c("gamma", "invgamma")) {
    rowMeans(vapply(sr_tail_nodes(p), dens, numeric(nrow(b))))
  } else dens(1)
  -log(pmax(d, 1e-300))
}

sr_fast_logdens <- function(prep, params, seasons = 2000:2016) {
  b <- sr_fast_backtest(prep, params, seasons)
  mean(sr_score_logdens(b, params))
}

# Walk-forward margin MAE of the mean margin (the harness's MAE uses the
# simulated median, which is within a few tenths of the mean).
sr_fast_mae <- function(prep, params, seasons = 2000:2016) {
  b <- sr_fast_backtest(prep, params, seasons)
  mean(abs(b$mean_margin - b$margin))
}

# Walk-forward score RMSE (per team score, points): the same quantity as
# summarise_scores()$score_rmse on a harness run. Used to tune the totals
# parameters (mu_alpha, mu_reset, conv_alpha).
sr_fast_rmse <- function(prep, params, seasons = 2000:2016) {
  b <- sr_fast_backtest(prep, params, seasons)
  sqrt(mean(c(b$pred_home_score - b$home_points, b$pred_away_score - b$away_points)^2))
}
