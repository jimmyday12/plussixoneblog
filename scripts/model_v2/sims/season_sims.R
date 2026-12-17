# scripts/model_v2/sims/season_sims.R
#
# Phase 3: season simulation with the v2 production model.
#
# ── What a simulation is ─────────────────────────────────────────────────────
# 1. Team strengths are drawn ONCE per simulation. Each team gets a shot-margin
#    error delta ~ N(0, sd^2), split evenly between its attack and defence
#    rating (so the expected total is unchanged). sd comes from the model's
#    own rating uncertainty: how far, historically, a team's realised
#    shot-margin residual over the rest of a season strayed from the
#    model's prediction at the cut-off, net of game-to-game noise
#    (sims_strength_fit(), fitted on 2000-2016 only, stored in
#    tuning/sims_strength.json). It depends on how many games are left.
# 2. Every remaining game's goals and behinds are drawn from the production
#    model's score simulator: negative binomial scoring shots joined by the
#    Gaussian copula, binomial goals (sim_scores() reproduces
#    sr_simulate_one() draw for draw when the means are constant). So each
#    simulation has real points for and against.
# 3. Ladder: premiership points (4 a win, 2 a draw), then percentage
#    (100 x points for / points against), then a random draw.
# 4. Finals reuse the same simulator and the same perturbed strengths:
#    - 2026 on: top 10 with the Wildcard round (7 v 10, 8 v 9), then
#      QF 1 v 4, 2 v 3, EF 5 v (7/10 winner), 6 v (8/9 winner), SF, PF, GF.
#      This is the bracket the 2026 finals were played to (Geelong, 5th,
#      met Carlton, the 7 v 10 winner). The live v1 code
#      (5-finals_sims.R) pairs the EFs the other way round;
#    - before 2026: the top-8 system (QF 1 v 4, 2 v 3, EF 5 v 8, 6 v 7).
#    The higher-ranked team is the home team at its home base; the Grand
#    Final is at the M.C.G. A drawn final goes to a coin flip (extra time).
#    Finals already played are taken as played: a bracket game whose two
#    teams have met in a completed final this season uses that result.
#
# A pre-season list adjustment (list_adj, off in production) is in the ratings
# themselves (sr_regress / sr_process), so every simulated game sees it.
# Once teams are named, the named lineup term is also carried into each
# team's next 8 games, fading (lineup_carry_terms(), on in the weekly run).
# Future rounds have no lineups, so they get level (iii) (Layer A). Only the
# next round can carry the named / expected lineup term, through the
# moments passed in (sr_predict_moments() with the travel table's lu_ columns).

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "data", "venues.R"))

V2_PRODUCTION_JSON <- v2_data_dir("tuning", "v2_production.json")
SIMS_STRENGTH_JSON <- v2_data_dir("tuning", "sims_strength.json")
WILDCARD_FROM <- 2026   # first season with the top-10 / Wildcard finals format
GF_VENUE <- "M.C.G."

# The fixed production parameters (eval/shadow_2027.R v2_production_params(),
# saved to tuning/v2_production.json), without sourcing the tuning chain.
v2_prod_params <- function(path = V2_PRODUCTION_JSON) {
  j <- jsonlite::read_json(path, simplifyVector = TRUE)
  modifyList(SR_PARAMS, j$params)
}

# ── Engine: the production pass, held so it can be advanced ──────────────────
# The same code path as shots_ratings_model()'s fit: sr_features() then
# sr_process() over the history (season >= start_season), cached so a longer
# history only processes the new games.
v2_engine <- function(params, travel) {
  p <- sr_list_resolve(modifyList(SR_PARAMS, params))
  e <- new.env()
  e$p <- p; e$travel <- travel; e$teams <- character(0)
  e$ids <- integer(0); e$state <- NULL
  e$team_index <- function(x) {
    new <- setdiff(unique(x), e$teams)
    if (length(new)) e$teams <- c(e$teams, new)
    match(x, e$teams)
  }
  e$advance <- function(history) {
    h <- history %>% filter(season >= p$start_season) %>% arrange(date, game_id)
    ids <- h$game_id; nc <- length(e$ids)
    if (!is.null(e$state) && nc <= length(ids) && identical(e$ids, ids[seq_len(nc)])) {
      new <- h[-seq_len(nc), ]
    } else { e$state <- sr_new_state(0); new <- h }
    if (nrow(new)) {
      f <- sr_features(new, e$travel, e$team_index)
      e$state <- sr_process(sr_grow(e$state, length(e$teams)), f, seq_len(f$n), p, e$teams)
    }
    e$ids <- ids
    invisible(e)
  }
  # Moments for fixtures (rows of matches, results ignored), from the state.
  e$moments <- function(fixtures, params = NULL) {
    pp <- if (is.null(params)) p else modifyList(p, params)
    f <- sr_features(fixtures, e$travel, e$team_index)
    st <- sr_grow(e$state, length(e$teams))
    mo <- sr_predict_moments(st, f, seq_len(f$n), pp, e$teams)
    mo$dp <- sr_dist_params(sr_regress(st, pp, max(f$season)), pp)
    mo
  }
  e
}

# ── Rating uncertainty ───────────────────────────────────────────────────────
# sd (shots of margin) of a team's strength error, as a function of the mean
# number of H&A games each team has left: sd^2 = a + b x n_left (floored at 0).
sims_strength_params <- function() {
  if (file.exists(SIMS_STRENGTH_JSON)) {
    j <- jsonlite::read_json(SIMS_STRENGTH_JSON, simplifyVector = TRUE)
    return(list(a = j$a, b = j$b))
  }
  list(a = 3.0, b = 0.05)   # placeholder until sims_strength_fit() has run
}
strength_sd <- function(n_left, sp = sims_strength_params()) sqrt(pmax(sp$a + sp$b * n_left, 0))

# ── Game simulator ───────────────────────────────────────────────────────────
# n draws of (home, away) points for one game. mh / ma: expected shots (length
# 1 or n, game scale), ch / ca conversion, dp: list(size, rho, sd) from
# sr_dist_params(). With constant means and seed = p$seed + game_id this is
# exactly sr_simulate_one() (same draws in the same order).
sim_scores <- function(mh, ma, ch, ca, dp, p, n, seed = NULL, len = 1) {
  if (!is.null(seed)) set.seed(seed)
  z1 <- rnorm(n); z2 <- rnorm(n); u1 <- runif(n); u2 <- runif(n)
  rho <- dp$rho
  zh <- z1; za <- rho * z1 + sqrt(1 - rho^2) * z2
  mh <- pmax(rep_len(mh, n), 1); ma <- pmax(rep_len(ma, n), 1)
  shots <- function(m, z) {
    if (p$dist == "normal") pmax(round(m + dp$sd * len * z), 0)
    else if (is.finite(dp$size)) qnbinom(pnorm(z), size = dp$size, mu = m)
    else qpois(pnorm(z), m)
  }
  sh <- shots(mh, zh); sa <- shots(ma, za)
  gh <- qbinom(u1, sh, ch); ga <- qbinom(u2, sa, ca)
  cbind(home = sh + 5 * gh, away = sa + 5 * ga)
}

# ── Ladder ───────────────────────────────────────────────────────────────────
# Ranks per sim from matrices (sims x teams) of premiership points and
# percentage; ties after both go to a random draw.
ladder_rank <- function(pts, perc) {
  n <- nrow(pts); k <- ncol(pts)
  tb <- matrix(runif(n * k), n, k)
  rk <- matrix(0L, n, k)
  for (i in seq_len(n)) {
    o <- order(-pts[i, ], -perc[i, ], tb[i, ])
    rk[i, o] <- seq_len(k)
  }
  rk
}

# Actual H&A ladder from completed games of a season (matches rows).
actual_ladder <- function(games, teams) {
  long <- bind_rows(
    games %>% transmute(team = home_team, pf = home_points, pa = away_points),
    games %>% transmute(team = away_team, pf = away_points, pa = home_points))
  long %>%
    mutate(w = pf > pa, d = pf == pa) %>%
    group_by(team) %>%
    summarise(played = n(), wins = sum(w), draws = sum(d), losses = played - wins - draws,
              pf = sum(pf), pa = sum(pa), .groups = "drop") %>%
    right_join(tibble(team = teams), by = "team") %>%
    mutate(across(c(played, wins, draws, losses, pf, pa), ~ coalesce(as.numeric(.x), 0)),
           pts = 4 * wins + 2 * draws, perc = ifelse(pa > 0, 100 * pf / pa, 100)) %>%
    arrange(desc(pts), desc(perc), team) %>%
    mutate(rank = row_number())
}

# ── Finals pairings ──────────────────────────────────────────────────────────
# Synthetic fixture rows for every ordered pair of teams at the home team's
# base venue (`gf = FALSE`) or at the GF venue, with travel rows built the
# same way as team_games (km and time zones from the home base; no rest).
finals_pair_rows <- function(teams, season, history, gf = FALSE, id0 = 9e8) {
  bases <- team_base_table() %>% filter(season >= from, season <= to) %>%
    distinct(team, .keep_all = TRUE)
  ven <- venue_table()
  pr <- expand.grid(home_team = teams, away_team = teams, stringsAsFactors = FALSE) %>%
    filter(home_team != away_team)
  pr$venue <- if (gf) GF_VENUE else bases$base_venue[match(pr$home_team, bases$team)]
  pr$venue[is.na(pr$venue)] <- GF_VENUE
  date <- as.Date(sprintf("%d-09-15", season))
  rows <- pr %>% mutate(game_id = as.integer(id0 + row_number() + if (gf) 1e6 else 0),
                        season = as.integer(season), date = date,
                        round_key = as.integer(season * 100L + 99L), is_final = TRUE)
  # v1 venue experience: games at the venue in the team's last 100 (this one included)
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
  travel <- tibble(game_id = rows$game_id,
                   home_km = hs$km, home_tz = hs$tz, home_rest = NA_real_,
                   away_km = as$km, away_tz = as$tz, away_rest = NA_real_)
  list(rows = rows, travel = travel)
}

# Moments (shots, conversion) for every ordered pair, as team x team matrices.
pair_moments <- function(engine, teams, season, history, gf = FALSE) {
  fr <- finals_pair_rows(teams, season, history, gf)
  old <- engine$travel
  engine$travel <- bind_rows(old %>% filter(!game_id %in% fr$travel$game_id), fr$travel)
  mo <- engine$moments(fr$rows, list(lineup = "none"))
  engine$travel <- old
  k <- length(teams); hi <- match(fr$rows$home_team, teams); ai <- match(fr$rows$away_team, teams)
  mk <- function(x) { m <- matrix(NA_real_, k, k); m[cbind(hi, ai)] <- x; m }
  list(mh = mk(mo$mh), ma = mk(mo$ma), ch = mk(mo$ch), ca = mk(mo$ca), dp = mo$dp, len = 1)
}

# One bracket game for all sims: home / away team indices (vectors), returns
# the winner index per sim. `done`: named vector of completed finals winners
# keyed "teamA|teamB" (sorted names).
play_final <- function(h, a, pm, delta, p, teams, done, seed) {
  n <- length(h)
  dh <- delta[cbind(seq_len(n), h)]; da <- delta[cbind(seq_len(n), a)]
  mh <- pm$mh[cbind(h, a)] + (dh - da) / 2
  ma <- pm$ma[cbind(h, a)] + (da - dh) / 2
  ch <- pm$ch[cbind(h, a)]; ca <- pm$ca[cbind(h, a)]
  sc <- sim_scores(mh, ma, ch, ca, pm$dp, p, n, seed)
  m <- sc[, 1] - sc[, 2]
  coin <- runif(n) < 0.5
  win <- ifelse(m > 0 | (m == 0 & coin), h, a)
  if (length(done)) {
    key <- ifelse(teams[h] < teams[a], paste(teams[h], teams[a], sep = "|"), paste(teams[a], teams[h], sep = "|"))
    hit <- key %in% names(done)
    win[hit] <- match(done[key[hit]], teams)
  }
  win
}

# Simulate the finals for all sims from a rank matrix (sims x teams).
# Returns a sims x teams matrix of the stage reached:
#   1 made the finals (top 10 with the wildcard, top 8 before),
#   2 played in week 2 of the wildcard format (QF/EF), or in week 1 (QF/EF) before 2026,
#   3 semi-final week, 4 preliminary final, 5 Grand Final, 6 premiers.
simulate_finals <- function(rank, delta, pm_home, pm_gf, p, teams, season, done = character(0),
                            seed = 1) {
  n <- nrow(rank); k <- ncol(rank)
  stage <- matrix(0L, n, k)
  at <- function(pos) apply(rank, 1, function(r) which(r == pos))
  pos <- lapply(seq_len(min(10, k)), at)
  bump <- function(team, s) stage[cbind(seq_len(n), team)] <<- pmax(stage[cbind(seq_len(n), team)], s)
  sd <- seed
  g <- function(h, a, pm = pm_home) { sd <<- sd + 1; play_final(h, a, pm, delta, p, teams, done, sd) }
  other <- function(w, h, a) ifelse(w == h, a, h)
  if (season >= WILDCARD_FROM) {
    for (i in 1:10) bump(pos[[i]], 1L)
    wc1 <- g(pos[[7]], pos[[10]]); wc2 <- g(pos[[8]], pos[[9]])
    q1h <- pos[[1]]; q1a <- pos[[4]]; q2h <- pos[[2]]; q2a <- pos[[3]]
    e1h <- pos[[5]]; e1a <- wc1; e2h <- pos[[6]]; e2a <- wc2
  } else {
    q1h <- pos[[1]]; q1a <- pos[[4]]; q2h <- pos[[2]]; q2a <- pos[[3]]
    e1h <- pos[[5]]; e1a <- pos[[8]]; e2h <- pos[[6]]; e2a <- pos[[7]]
  }
  for (t in list(q1h, q1a, q2h, q2a, e1h, e1a, e2h, e2a)) { bump(t, 1L); bump(t, 2L) }
  q1 <- g(q1h, q1a); q2 <- g(q2h, q2a); e1 <- g(e1h, e1a); e2 <- g(e2h, e2a)
  s1h <- other(q1, q1h, q1a); s2h <- other(q2, q2h, q2a)
  for (t in list(q1, q2, s1h, s2h, e1, e2)) bump(t, 3L)
  s1 <- g(s1h, e1); s2 <- g(s2h, e2)
  for (t in list(q1, q2, s1, s2)) bump(t, 4L)
  p1 <- g(q1, s2); p2 <- g(q2, s1)
  bump(p1, 5L); bump(p2, 5L)
  gfw <- g(p1, p2, pm_gf)
  bump(gfw, 6L)
  stage
}

# ── Lineup term carried into later rounds ────────────────────────────────────
# Once teams are named, each named team's lineup term b_t = beta_lu x L_named
# (shots) is carried into its remaining H&A games with a linear fade: its k-th
# remaining game gets weight max(0, 1 - (k - 1) / LINEUP_CARRY_N), so it is gone
# by the 9th, when the typical 22 is this season's lineups. Game term =
# b_home w_home - b_away w_away, added to the venue term. Games in `skip` (the
# next round, which already carries production's own lineup term through
# mo_next) get nothing extra. A team that isn't named carries nothing: the
# expected 22 is not carried (it didn't help, list-adjustment.md §11).
LINEUP_CARRY_N <- 8

# Named teams' carried term from the lineup columns of the next round's games
# (the travel table with lu_named_<n>_h / _a). Returns tibble(team, b).
lineup_carry_terms <- function(nxt, travel_lu, p) {
  n <- p$lu_n %||% 8
  t <- travel_lu[match(nxt$game_id, travel_lu$game_id), ]
  h <- t[[paste0("lu_named_", n, "_h")]]; a <- t[[paste0("lu_named_", n, "_a")]]
  if (is.null(h) || is.null(a)) return(tibble(team = character(0), b = numeric(0)))
  tibble(team = c(nxt$home_team, nxt$away_team), L = as.numeric(c(h, a))) %>%
    filter(is.finite(L)) %>% distinct(team, .keep_all = TRUE) %>%
    transmute(team, b = p$beta_lu * L)
}

# Per-game carried term (shots, home minus away) for `remaining`.
lineup_carry_game_terms <- function(remaining, carry, skip = character(0), n = LINEUP_CARRY_N) {
  if (is.null(carry) || !nrow(carry) || !nrow(remaining)) return(numeric(nrow(remaining)))
  long <- bind_rows(remaining %>% transmute(game_id, date, team = home_team),
                    remaining %>% transmute(game_id, date, team = away_team)) %>%
    arrange(date, game_id) %>% group_by(team) %>% mutate(k = row_number()) %>% ungroup()
  k <- function(tm) long$k[match(paste(remaining$game_id, tm), paste(long$game_id, long$team))]
  w <- function(kk) pmax(0, 1 - (kk - 1) / n)
  b <- function(tm) coalesce(carry$b[match(tm, carry$team)], 0)
  term <- b(remaining$home_team) * w(k(remaining$home_team)) - b(remaining$away_team) * w(k(remaining$away_team))
  term[remaining$game_id %in% skip] <- 0
  term
}

# ── Season simulation ────────────────────────────────────────────────────────
# engine    v2_engine() advanced to the cut-off (every completed game)
# season    season being simulated
# played    completed games of the season (matches rows with results)
# remaining remaining H&A games (matches rows, no results needed)
# mo_next   optional moments for some remaining games (e.g. the next round
#           with the lineup term), keyed by game_id; others use Layer A
# finals_done completed finals (matches rows) of the season
# history   completed games (matches rows), for the finals venue experience
# carry     optional tibble(team, b): named teams' lineup term carried into
#           later games (lineup_carry_terms()); NULL = next round only
# Returns list(teams, sims: per-sim tibble, summary: per-team tibble).
simulate_season <- function(engine, season, played, remaining, n_sims = 10000,
                            mo_next = NULL, finals_done = NULL, seed = 2027,
                            strength = sims_strength_params(), uncertainty = TRUE,
                            history = NULL, carry = NULL) {
  p <- engine$p
  set.seed(seed)
  hna <- played %>% filter(!is_final)
  teams <- sort(unique(c(hna$home_team, hna$away_team, remaining$home_team, remaining$away_team)))
  k <- length(teams)
  n_left <- if (nrow(remaining)) 2 * nrow(remaining) / k else 0
  sdl <- if (uncertainty) strength_sd(n_left, strength) else 0
  delta <- matrix(rnorm(n_sims * k, 0, sdl), n_sims, k)
  # season so far
  lad0 <- actual_ladder(hna, teams)
  base <- lad0[match(teams, lad0$team), ]
  W <- matrix(base$wins, n_sims, k, byrow = TRUE); D <- matrix(base$draws, n_sims, k, byrow = TRUE)
  PF <- matrix(base$pf, n_sims, k, byrow = TRUE); PA <- matrix(base$pa, n_sims, k, byrow = TRUE)
  G <- matrix(base$played, n_sims, k, byrow = TRUE)
  if (nrow(remaining)) {
    mo <- engine$moments(remaining, list(lineup = "none"))
    if (!is.null(mo_next)) {
      j <- match(mo_next$game_id, mo$game_id); ok <- !is.na(j)
      for (nm in c("mh", "ma", "ch", "ca")) mo[[nm]][j[ok]] <- mo_next[[nm]][ok]
    }
    if (!is.null(carry) && nrow(carry)) {
      ct <- lineup_carry_game_terms(remaining, carry, skip = mo_next$game_id %||% character(0))
      mo$mh <- pmax(mo$mh + ct / 2 * mo$len, 1); mo$ma <- pmax(mo$ma - ct / 2 * mo$len, 1)
    }
    hi <- match(remaining$home_team, teams); ai <- match(remaining$away_team, teams)
    for (g in seq_len(nrow(remaining))) {
      h <- hi[g]; a <- ai[g]; len <- mo$len[g]
      mh <- mo$mh[g] + (delta[, h] - delta[, a]) / 2 * len
      ma <- mo$ma[g] + (delta[, a] - delta[, h]) / 2 * len
      sc <- sim_scores(mh, ma, mo$ch[g], mo$ca[g], mo$dp, p, n_sims, seed + g, len)
      m <- sc[, 1] - sc[, 2]
      W[, h] <- W[, h] + (m > 0); W[, a] <- W[, a] + (m < 0)
      D[, h] <- D[, h] + (m == 0); D[, a] <- D[, a] + (m == 0)
      PF[, h] <- PF[, h] + sc[, 1]; PA[, h] <- PA[, h] + sc[, 2]
      PF[, a] <- PF[, a] + sc[, 2]; PA[, a] <- PA[, a] + sc[, 1]
      G[, h] <- G[, h] + 1; G[, a] <- G[, a] + 1
    }
  }
  pts <- 4 * W + 2 * D
  perc <- ifelse(PA > 0, 100 * PF / PA, 100)
  rank <- ladder_rank(pts, perc)
  pm_home <- pair_moments(engine, teams, season, history, gf = FALSE)
  pm_gf <- pair_moments(engine, teams, season, history, gf = TRUE)
  done <- character(0)
  if (!is.null(finals_done) && nrow(finals_done)) {
    fd <- finals_done %>% mutate(win = ifelse(home_points > away_points, home_team, away_team),
                                 key = ifelse(home_team < away_team, paste(home_team, away_team, sep = "|"),
                                              paste(away_team, home_team, sep = "|")))
    done <- setNames(fd$win, fd$key)
  }
  stage <- simulate_finals(rank, delta, pm_home, pm_gf, p, teams, season, done, seed = seed + 5000)
  sims <- tibble(Sim = rep(seq_len(n_sims), times = k), Team = rep(teams, each = n_sims),
                 Wins = as.vector(W + 0.5 * D), Draws = as.vector(D), Games = as.vector(G),
                 PF = as.vector(PF), PA = as.vector(PA), Margin = as.vector(PF - PA),
                 Perc = as.vector(perc), Rank = as.vector(rank), Stage = as.vector(stage))
  list(teams = teams, sims = sims, n_sims = n_sims, sd = sdl, n_left = n_left,
       summary = summarise_sims(sims, n_sims))
}

summarise_sims <- function(sims, n_sims) {
  sims %>% group_by(Team) %>%
    summarise(Margin = mean(Margin), Wins = mean(Wins), Perc = mean(Perc),
              Top.10 = mean(Rank <= 10), Top.8 = mean(Rank <= 8), Top.4 = mean(Rank <= 4),
              Top.2 = mean(Rank <= 2), Top.1 = mean(Rank == 1),
              win_league = mean(Stage >= 6), make_gf = mean(Stage >= 5),
              make_prelim = mean(Stage >= 4), make_semis = mean(Stage >= 3),
              make_qf_ef = mean(Stage >= 2), make_finals = mean(Stage >= 1),
              mean_rank = mean(Rank), .groups = "drop")
}

# Convenience: run the sims at a cut-off from matches (v2 schema). `cutoff`
# is a date: games before it are history. Returns simulate_season()'s list.
sims_at_cutoff <- function(engine, matches, season, cutoff, n_sims = 4000, seed = 2027, ...) {
  hist <- matches %>% filter(!is.na(result), date < cutoff)
  engine$advance(hist)
  s <- matches %>% filter(.data$season == !!season)
  played <- s %>% filter(date < cutoff, !is.na(result))
  remaining <- s %>% filter(!is_final, !game_id %in% played$game_id)
  simulate_season(engine, season, played, remaining, n_sims = n_sims,
                  finals_done = played %>% filter(is_final), seed = seed,
                  history = hist %>% filter(.data$season >= !!season - 4), ...)
}
