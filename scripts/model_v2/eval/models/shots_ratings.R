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
  record        = FALSE      # keep a per-game log of pre-game features
)

sr_params <- function(...) modifyList(SR_PARAMS, list(...))

game_length <- function(season) ifelse(season == 2020, 0.8, 1)

# ── Features ─────────────────────────────────────────────────────────────────
# Pre-game features from the match rows (results not needed) and the
# schedule-only columns of team_games.parquet.

load_travel <- function(tg = NULL) {
  tg <- tg %||% read_cache(v2_data_dir("team_games.parquet"))
  h <- tg %>% filter(is_home) %>%
    transmute(game_id, home_km = travel_km, home_tz = tz_crossed, home_rest = days_rest)
  a <- tg %>% filter(!is_home) %>%
    transmute(game_id, away_km = travel_km, away_tz = tz_crossed, away_rest = days_rest)
  full_join(h, a, by = "game_id")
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
  list(
    n = nrow(d),
    game_id = d$game_id, season = d$season, round_key = d$round_key,
    is_final = d$is_final, date = d$date,
    h = team_index(d$home_team), a = team_index(d$away_team),
    len = game_length(d$season),
    vexp = log(pmax(z(num("home_venue_exp_v1")), 1) / pmax(z(num("away_venue_exp_v1")), 1)),
    km = (z(t$away_km) - z(t$home_km)) / 1000,
    tz = z(t$away_tz) - z(t$home_tz),
    rest = rest_diff,
    hs = num("home_goals") + num("home_behinds"),
    as = num("away_goals") + num("away_behinds"),
    hg = num("home_goals"), ag = num("away_goals"),
    hp = num("home_points"), ap = num("away_points")
  )
}

venue_term <- function(f, p, i = seq_len(f$n)) {
  v <- p$hga + p$b_km * f$km[i] + p$b_tz * f$tz[i] + p$b_rest * f$rest[i]
  switch(p$venue,
         v1 = p$hga + p$v_exp * f$vexp[i],
         travel = v,
         both = v + p$v_exp * f$vexp[i],
         stop("unknown venue option ", p$venue))
}

# ── State and the sequential pass ────────────────────────────────────────────

sr_new_state <- function(n_teams) {
  list(att = numeric(n_teams), def = numeric(n_teams),
       catt = numeric(n_teams), cdef = numeric(n_teams),
       fatt = numeric(n_teams), fdef = numeric(n_teams),
       seen = logical(n_teams), last = rep(-Inf, n_teams),
       mu = NA_real_, conv = NA_real_, season = NA_real_, hadj = 0,
       # EW moments of pre-game residuals (game scale)
       W = 0, SE = 0, SE2 = 0, SR2 = 0, SRR = 0,
       n_games = 0L, log = list())
}

# Columns recorded per processed game when params$record is TRUE: the
# pre-game backbone view of the game (all known before it started) plus its
# result. Used as training data by the residual ML layer (residual_ml.R).
SR_LOG_COLS <- c("game_id", "season", "round_key", "is_final", "len",
                 "mh", "ma", "conv", "V", "att_h", "def_h", "att_a", "def_a",
                 "form_att_h", "form_def_h", "form_att_a", "form_def_a",
                 "km", "tz", "rest", "vexp", "exp_margin", "margin")

sr_grow <- function(st, n_teams) {
  k <- n_teams - length(st$att)
  if (k > 0) {
    st$att <- c(st$att, numeric(k)); st$def <- c(st$def, numeric(k))
    st$catt <- c(st$catt, numeric(k)); st$cdef <- c(st$cdef, numeric(k))
    st$fatt <- c(st$fatt, numeric(k)); st$fdef <- c(st$fdef, numeric(k))
    st$seen <- c(st$seen, logical(k)); st$last <- c(st$last, rep(-Inf, k))
  }
  st
}

sr_regress <- function(st, p, season) {
  if (!is.na(st$season) && season > st$season) {
    st$att <- st$att * p$carry; st$def <- st$def * p$carry
    st$catt <- st$catt * p$carry; st$cdef <- st$cdef * p$carry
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
  for (j in seq_along(idx)) {
    i <- idx[j]
    s <- f$season[i]
    if (!is.na(season) && s > season) {
      att <- att * p$carry; def <- def * p$carry
      catt <- catt * p$carry; cdef <- cdef * p$carry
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
    Vj <- V[j] + hadj
    Eh <- mu + att[h] - def[a] + Vj / 2
    Ea <- mu + att[a] - def[h] - Vj / 2
    mh <- Eh * len; ma <- Ea * len
    rh <- yh - mh; ra <- ya - ma
    W <- dec * W + 1; SE <- dec * SE + mh + ma; SE2 <- dec * SE2 + mh^2 + ma^2
    SR2 <- dec * SR2 + rh^2 + ra^2; SRR <- dec * SRR + rh * ra
    if (rec) {
      cc <- if (pts) NA_real_ else conv
      em <- if (pts) mh - ma else (1 + 5 * cc) * (mh - ma)
      lg[j, ] <- c(f$game_id[i], s, f$round_key[i], isTRUE(f$is_final[i]), len,
                   mh, ma, cc, Vj, att[h], def[h], att[a], def[a],
                   fatt[h], fdef[h], fatt[a], fdef[a],
                   f$km[i], f$tz[i], f$rest[i], f$vexp[i], em, f$hp[i] - f$ap[i])
    }
    K <- p$k * (if (isTRUE(f$is_final[i])) p$k_final else 1)
    eh <- yh / len - Eh; ea <- ya / len - Ea
    att[h] <- att[h] + K * eh; def[a] <- def[a] - K * eh
    att[a] <- att[a] + K * ea; def[h] <- def[h] - K * ea
    fatt[h] <- fatt[h] + fa * (eh - fatt[h]); fdef[a] <- fdef[a] + fa * (-eh - fdef[a])
    fatt[a] <- fatt[a] + fa * (ea - fatt[a]); fdef[h] <- fdef[h] + fa * (-ea - fdef[h])
    act <- seen & last >= s - 1
    att[act] <- att[act] - mean(att[act]); def[act] <- def[act] - mean(def[act])
    mu <- mu + p$mu_alpha * ((yh + ya) / (2 * len) - mu)
    hadj <- hadj + ha * (eh - ea)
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
  st$season <- season
  st$W <- W; st$SE <- SE; st$SE2 <- SE2; st$SR2 <- SR2; st$SRR <- SRR
  st$n_games <- st$n_games + length(idx)
  st
}

# Walk-forward distribution parameters from the residual moments.
sr_dist_params <- function(st, p) {
  vs <- p$var_scale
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
  st <- sr_regress(st, p, s)
  st <- sr_init_teams(st, p, c(f$h[idx], f$a[idx]), team_names)
  h <- f$h[idx]; a <- f$a[idx]; len <- f$len[idx]
  V <- venue_term(f, p, idx) + (st$hadj %||% 0)
  mh <- (st$mu + st$att[h] - st$def[a] + V / 2) * len
  ma <- (st$mu + st$att[a] - st$def[h] - V / 2) * len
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
  list(game_id = f$game_id[idx], mh = mh, ma = ma, ch = ch, ca = ca,
       pred_home_score = ph, pred_away_score = pa,
       mean_margin = ph - pa, sd_margin = msd,
       prob_normal = pnorm((ph - pa) / msd),
       size = dp$size, sd = dp$sd, rho = dp$rho, len = len,
       conv = st$conv, V = V,
       att_h = st$att[h], def_h = st$def[h], att_a = st$att[a], def_a = st$def[a],
       form_att_h = st$fatt[h], form_def_h = st$fdef[h],
       form_att_a = st$fatt[a], form_def_a = st$fdef[a],
       km = f$km[idx], tz = f$tz[idx], rest = f$rest[idx], vexp = f$vexp[idx],
       round_key = f$round_key[idx], is_final = f$is_final[idx],
       season = f$season[idx])
}

# Simulate n (home, away) scores for one game. Reproducible: the seed is
# derived from p$seed and the game id, so it doesn't depend on run order.
sr_simulate_one <- function(mo, j, p) {
  n <- p$n_samples
  set.seed(p$seed + mo$game_id[j])
  z1 <- rnorm(n); z2 <- rnorm(n)
  u1 <- runif(n); u2 <- runif(n)
  rho <- mo$rho
  zh <- z1; za <- rho * z1 + sqrt(1 - rho^2) * z2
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
  p <- modifyList(SR_PARAMS, params)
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
  p <- modifyList(SR_PARAMS, params)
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
                       pred_home_score = mo$pred_home_score,
                       pred_away_score = mo$pred_away_score)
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
