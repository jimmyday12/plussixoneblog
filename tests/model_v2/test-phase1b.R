# Phase 1b: venue performance values (VPVs), totals (mu reset, score-RMSE
# tuning path) and fat-tailed margins. No leakage, shrinkage to 0, the fast
# paths match the harness, seeds stay reproducible, defaults reproduce
# Phase 1.

source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

if (!exists("TD")) {
  TD <- list(m = read_cache(v2_data_dir("matches.parquet")) %>% filter(season >= 2008, season <= 2012),
             travel = load_travel())
}
P1B <- list(start_season = 2008, n_samples = 1000, k = 0.12, carry = 0.7,
            hga = 1.0, b_km = 0.4, b_tz = 0.3, venue = "both", v_exp = 0.8,
            vpv = "venue_state", vpv_w = 0.4, vpv_n0 = 4, vpv_decay = 0.7,
            mu_reset = 0.5, mu_alpha = 0.01)

test_that("VPVs and the totals reset use only earlier games", {
  m <- TD$m
  for (v in c("venue", "state", "venue_state", "team", "home_away")) {
    pars <- modifyList(P1B, list(vpv = v))
    a <- walk_forward(shots_ratings_model(pars, travel = TD$travel, keep_samples = FALSE),
                      m, seasons = 2011, mode = "round", verbose = FALSE)
    later <- m$season == 2011 & m$round_number >= 10
    m2 <- m
    m2$home_goals[later] <- m2$away_goals[later] + 9L
    m2$home_points[later] <- 6L * m2$home_goals[later] + m2$home_behinds[later]
    m2$margin[later] <- m2$home_points[later] - m2$away_points[later]
    m2$result[later] <- 1
    b <- walk_forward(shots_ratings_model(pars, travel = TD$travel, keep_samples = FALSE),
                      m2, seasons = 2011, mode = "round", verbose = FALSE)
    early <- a$round_number <= 10
    expect_equal(a$prob_home[early], b$prob_home[early])
    expect_equal(a$pred_home_score[early], b$pred_home_score[early])
    expect_false(isTRUE(all.equal(a$prob_home[!early], b$prob_home[!early])))
  }
})

test_that("a game's logged VPV doesn't depend on its own result", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  pars <- modifyList(P1B, list(record = TRUE))
  run <- function(d) {
    mod <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
    mod$predict(d, d %>% slice(1) %>% select(-any_of(RESULT_COLS)), list(season = 2012))
    as.data.frame(do.call(rbind, mod$state()$state$log))
  }
  g <- m$game_id[400]
  m2 <- m
  m2$home_goals[m2$game_id == g] <- 35L
  m2$home_points[m2$game_id == g] <- 6L * 35L + m2$home_behinds[m2$game_id == g]
  a <- run(m); b <- run(m2)
  i <- which(a$game_id == g)
  expect_equal(a$vpv[seq_len(i)], b$vpv[seq_len(i)])
  expect_true(any(a$vpv[seq_len(i)] != 0))
  # a later game at the same venue with either team does see it
  h <- m$home_team[m$game_id == g]; v <- m$venue[m$game_id == g]
  nxt <- which(m$venue == v & (m$home_team == h | m$away_team == h) & seq_len(nrow(m)) > i)[1]
  expect_false(isTRUE(all.equal(a$vpv[nxt], b$vpv[nxt])))
})

test_that("VPVs shrink to 0 for a new team, a new venue and with heavy shrinkage", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  pars <- modifyList(SR_PARAMS, modifyList(P1B, list(vpv = "venue")))
  teams <- sort(unique(c(m$home_team, m$away_team)))
  f <- sr_features(m, TD$travel, function(x) match(x, teams))
  st <- sr_new_state(length(teams))
  # nothing played yet: every value is 0
  expect_equal(sr_vpv_value(st, pars, seq_along(teams), rep(f$vi[1], length(teams)),
                            rep(f$si[1], length(teams))), numeric(length(teams)))
  # one game: home value = r0 / (1 + n0), away value = -r0 / (1 + n0), and
  # nobody else has a value there
  st1 <- sr_process(st, f, 1, pars, teams)
  r0 <- st1$Sv[f$h[1], f$vi[1]]
  expect_equal(sr_vpv_value(st1, pars, f$h[1], f$vi[1], f$si[1]), r0 / (1 + pars$vpv_n0))
  expect_equal(sr_vpv_value(st1, pars, f$a[1], f$vi[1], f$si[1]), -r0 / (1 + pars$vpv_n0))
  others <- setdiff(seq_along(teams), c(f$h[1], f$a[1]))
  expect_equal(sr_vpv_value(st1, pars, others, rep(f$vi[1], length(others)),
                            rep(f$si[1], length(others))), numeric(length(others)))
  # after 2008-2011, Gold Coast (first game 2011) has values; a venue it never
  # played at is still 0, and so is a venue that isn't in venues.csv (index 0)
  idx <- which(m$season <= 2011)
  st2 <- sr_process(sr_new_state(length(teams)), f, idx, pars, teams)
  gc <- match("Gold Coast", teams)
  never <- setdiff(seq_along(sr_venue_lookup()$venue), unique(f$vi[idx][f$h[idx] == gc | f$a[idx] == gc]))
  expect_equal(sr_vpv_value(st2, pars, rep(gc, length(never)), never,
                            match(sr_venue_lookup()$state[never], sr_venue_lookup()$states)),
               numeric(length(never)))
  expect_equal(sr_vpv_value(st2, pars, gc, 0L, 0L), 0)
  # GWS has played no games before 2012: 0 everywhere, "venue_state" too
  gws <- match("GWS", teams)
  vs <- modifyList(pars, list(vpv = "venue_state"))
  st3 <- sr_process(sr_new_state(length(teams)), f, idx, vs, teams)
  expect_equal(sr_vpv_value(st3, vs, rep(gws, 3), f$vi[1:3], f$si[1:3]), numeric(3))
  # heavy shrinkage pulls every value toward 0
  big <- modifyList(pars, list(vpv_n0 = 1e6))
  st4 <- sr_process(sr_new_state(length(teams)), f, idx, big, teams)
  u <- sr_vpv_value(st4, big, f$h[idx], f$vi[idx], f$si[idx])
  expect_lt(max(abs(u)), 1e-3)
})

test_that("VPV decay and the mu reset are the same at predict time and in the pass", {
  m <- TD$m
  inc <- shots_ratings_model(P1B, travel = TD$travel, samples = FALSE)
  a <- walk_forward(inc, m, seasons = 2012, mode = "round", verbose = FALSE)
  # A fresh model asked for round 1 of 2012 rolls the season over at predict
  # time; the pass (as used for round 2 onwards) rolls it over on the first
  # 2012 result. Both must agree with the fast path.
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  fast <- sr_fast_backtest(prep, P1B, seasons = 2012)
  j <- inner_join(fast, a %>% select(game_id, prob_normal, mean_margin, pred_home_score),
                  by = "game_id", suffix = c("_fast", "_slow"))
  expect_equal(nrow(j), nrow(a))
  expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
  expect_equal(j$pred_home_score_fast, j$pred_home_score_slow, tolerance = 1e-10)
  # the reset moves mu toward last season's mean, so it changes predictions
  b <- sr_fast_backtest(prep, modifyList(P1B, list(mu_reset = 0)), seasons = 2012)
  expect_false(isTRUE(all.equal(b$pred_home_score, fast$pred_home_score)))
})

test_that("the score-RMSE tuning path matches the harness", {
  m <- TD$m
  for (pars in list(P1B, modifyList(P1B, list(vpv = "none", mu_reset = 0)))) {
    prep <- sr_prepare(m, TD$travel, start_season = 2008)
    fast <- sr_fast_rmse(prep, pars, seasons = 2011:2012)
    mod <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
    slow <- walk_forward(mod, m, seasons = 2011:2012, mode = "round", verbose = FALSE)
    expect_equal(fast, summarise_scores(slow)$score_rmse, tolerance = 1e-10)
  }
})

test_that("tail mixtures: fast path matches the harness, samples agree with it", {
  m <- TD$m
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  for (tm in list(list(tail_mix = "gamma", tail_shape = 3),
                  list(tail_mix = "invgamma", tail_shape = 4))) {
    pars <- modifyList(P1B, c(tm, list(n_samples = 20000)))
    fast <- sr_fast_backtest(prep, pars, seasons = 2012)
    mod <- shots_ratings_model(pars, travel = TD$travel)
    out <- walk_forward(mod, m, seasons = 2012, mode = "round", verbose = FALSE) %>%
      filter(round_number <= 2)
    j <- inner_join(fast, out %>% select(game_id, prob_normal, prob_home), by = "game_id")
    expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
    # the quadrature is close to the simulated probability
    expect_lt(max(abs(j$prob - j$prob_home)), 0.03)
    # the mixture keeps the mean and (about) the variance, with fatter tails
    sm <- do.call(rbind, lapply(out$score_samples, function(s) s[, 1] - s[, 2] - mean(s[, 1] - s[, 2])))
    base <- shots_ratings_model(modifyList(pars, list(tail_mix = "none")), travel = TD$travel)
    ob <- walk_forward(base, m, seasons = 2012, mode = "round", verbose = FALSE) %>%
      filter(round_number <= 2)
    sb <- do.call(rbind, lapply(ob$score_samples, function(s) s[, 1] - s[, 2] - mean(s[, 1] - s[, 2])))
    expect_equal(sd(sm), sd(sb), tolerance = 0.08)
    kurt <- function(x) mean(x^4) / mean(x^2)^2
    expect_gt(kurt(sm), kurt(sb) + 0.3)
    expect_equal(mean(vapply(out$score_samples, function(s) mean(s[, 1]), 0)),
                 mean(out$pred_home_score), tolerance = 0.01)
  }
})

test_that("seeds stay reproducible with tails and VPVs, and defaults reproduce Phase 1", {
  m <- TD$m
  for (tm in c("gamma", "invgamma", "t_copula")) {
    pars <- modifyList(P1B, list(tail_mix = tm, tail_shape = 5, seed = 11))
    run <- function() walk_forward(shots_ratings_model(pars, travel = TD$travel), m,
                                   seasons = 2012, mode = "round", verbose = FALSE) %>%
      filter(round_number <= 2)
    a <- run(); b <- run()
    expect_identical(a$score_samples, b$score_samples)
    expect_identical(a$prob_home, b$prob_home)
    expect_true(all(vapply(a$score_samples, function(s) all(is.finite(s)), TRUE)))
  }
  # the global RNG is left alone
  base <- modifyList(P1B, list(seed = 11))
  set.seed(5); r1 <- runif(1)
  set.seed(5); invisible(walk_forward(shots_ratings_model(modifyList(base, list(tail_mix = "gamma")),
                                                          travel = TD$travel),
                                      m %>% filter(season <= 2011), seasons = 2011,
                                      mode = "round", verbose = FALSE)); r2 <- runif(1)
  expect_identical(r1, r2)
})

test_that("the Phase 1 combined backtest is reproduced exactly by the defaults", {
  skip_if_not(file.exists(v2_data_dir("backtests", "shots_combined.parquet")))
  skip_if_not(file.exists(v2_data_dir("tuning", "shots_combined.json")))
  source(here::here("scripts", "model_v2", "eval", "tune_shots.R"), local = TRUE)
  old <- read_cache(v2_data_dir("backtests", "shots_combined.parquet")) %>%
    filter(season == 2018, round_number <= 2)
  mall <- read_cache(v2_data_dir("matches.parquet")) %>%
    filter(season < 2018 | (season == 2018 & round_number <= 2))
  mod <- shots_ratings_model(tuned_params("combined"), travel = TD$travel, keep_samples = FALSE)
  new <- walk_forward(mod, mall, seasons = 2018, mode = "round", verbose = FALSE) %>%
    filter(round_number <= 2)
  j <- inner_join(old, new, by = "game_id")
  expect_equal(nrow(j), nrow(old))
  expect_equal(j$prob_home.x, j$prob_home.y)
  expect_equal(j$pred_margin.x, j$pred_margin.y)
  expect_equal(j$pred_home_score.x, j$pred_home_score.y)
})

test_that("the margin stretch scales the expected margin, keeps the total, matches the harness", {
  m <- TD$m
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  a <- sr_fast_backtest(prep, P1B, seasons = 2012)
  b <- sr_fast_backtest(prep, modifyList(P1B, list(stretch = 1.1)), seasons = 2012)
  expect_equal(b$pred_home_score + b$pred_away_score, a$pred_home_score + a$pred_away_score,
               tolerance = 0.02)
  ok <- abs(a$mean_margin) > 5
  r <- b$mean_margin[ok] / a$mean_margin[ok]
  expect_true(all(r > 1.05 & r < 1.15))
  mod <- shots_ratings_model(modifyList(P1B, list(stretch = 1.1)), travel = TD$travel, samples = FALSE)
  slow <- walk_forward(mod, m, seasons = 2012, mode = "round", verbose = FALSE)
  j <- inner_join(b, slow %>% select(game_id, prob_normal), by = "game_id")
  expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
})
