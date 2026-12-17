# Shots-ratings model (Phase 1): no leakage, samples agree with the outputs,
# seeds make runs reproducible, the fast tuning path matches the harness.

source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

sr_test_data <- function() {
  m <- read_cache(v2_data_dir("matches.parquet")) %>% filter(season >= 2008, season <= 2012)
  list(m = m, travel = load_travel())
}
TD <- sr_test_data()
SMALL <- list(start_season = 2008, n_samples = 1000, k = 0.12, carry = 0.7,
              hga = 1.5, b_km = 0.4, b_tz = 0.3)

test_that("predictions use only earlier games (changing later results changes nothing)", {
  m <- TD$m
  mod <- shots_ratings_model(SMALL, travel = TD$travel, keep_samples = FALSE)
  a <- walk_forward(mod, m, seasons = 2011, mode = "round", verbose = FALSE)

  # Scramble every result from 2011 round 10 on. Predictions up to round 10
  # (whose history ends before round 10 starts) must not move.
  later <- m$season == 2011 & m$round_number >= 10
  m2 <- m
  m2$home_goals[later] <- m2$away_goals[later] + 7L
  m2$home_behinds[later] <- 1L
  m2$home_points[later] <- 6L * m2$home_goals[later] + 1L
  m2$margin[later] <- m2$home_points[later] - m2$away_points[later]
  m2$result[later] <- 1
  mod2 <- shots_ratings_model(SMALL, travel = TD$travel, keep_samples = FALSE)
  b <- walk_forward(mod2, m2, seasons = 2011, mode = "round", verbose = FALSE)
  early <- a$round_number <= 10
  expect_equal(a$prob_home[early], b$prob_home[early])
  expect_equal(a$pred_margin[early], b$pred_margin[early])
  expect_false(isTRUE(all.equal(a$prob_home[!early], b$prob_home[!early])))
})

test_that("the pass only ever processes the history it is given", {
  m <- TD$m %>% arrange(date, game_id)
  mod <- shots_ratings_model(SMALL, travel = TD$travel, samples = FALSE)
  cut <- as.Date("2010-06-01")
  h <- m %>% filter(date < cut)
  fx <- m %>% filter(date >= cut) %>% slice(1:4) %>% select(-any_of(RESULT_COLS))
  mod$predict(h, fx, list(season = 2010))
  expect_equal(mod$state()$state$n_games, nrow(h))
})

test_that("the incremental cache gives the same answer as a fresh pass", {
  m <- TD$m
  inc <- shots_ratings_model(SMALL, travel = TD$travel, keep_samples = FALSE)
  a <- walk_forward(inc, m, seasons = 2012, mode = "round", verbose = FALSE)
  # A fresh model for one late round: no cache to reuse.
  r <- a %>% filter(round_number == 15)
  fresh <- shots_ratings_model(SMALL, travel = TD$travel, keep_samples = FALSE)
  cut <- min(m$date[m$game_id %in% r$game_id])
  p <- fresh$predict(m %>% filter(!is.na(result), date < cut) %>% arrange(date, game_id),
                     m %>% filter(game_id %in% r$game_id) %>% select(-any_of(RESULT_COLS)),
                     list(season = 2012))
  expect_equal(p$prob_home, r$prob_home[match(p$game_id, r$game_id)])
})

test_that("logged pre-game features don't depend on the game's own result", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  pars <- modifyList(SMALL, list(record = TRUE))
  run <- function(d) {
    mod <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
    mod$predict(d, d %>% slice(1) %>% select(-any_of(RESULT_COLS)), list(season = 2012))
    as.data.frame(do.call(rbind, mod$state()$state$log))
  }
  g <- m$game_id[500]
  m2 <- m
  m2$home_goals[m2$game_id == g] <- 40L
  m2$home_points[m2$game_id == g] <- 6L * 40L + m2$home_behinds[m2$game_id == g]
  a <- run(m); b <- run(m2)
  i <- which(a$game_id == g)
  feat <- setdiff(SR_LOG_COLS, "margin")
  expect_equal(a[i, feat], b[i, feat])          # the game's own row: unchanged
  expect_equal(a[seq_len(i), feat], b[seq_len(i), feat])  # nor do earlier rows
  later <- (i + 1):nrow(a)                       # later games do see it
  expect_false(isTRUE(all.equal(a[later, "att_h"], b[later, "att_h"])))
})

test_that("off-season regression is applied before a season's first prediction", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  h <- m %>% filter(season <= 2010)
  fx <- m %>% filter(season == 2011, round_number == min(round_number))
  mod0 <- shots_ratings_model(modifyList(SMALL, list(carry = 0)), travel = TD$travel, samples = FALSE)
  p0 <- mod0$predict(h, fx %>% select(-any_of(RESULT_COLS)), list(season = 2011))
  # carry = 0: every rating is back to zero, so the only thing separating
  # the teams is the venue/travel term (expansion team aside).
  st <- mod0$state()
  f <- sr_features(fx, TD$travel, function(x) match(x, st$teams))
  V <- venue_term(f, mod0$params)
  conv <- st$state$conv
  keep <- !fx$home_team %in% "Gold Coast" & !fx$away_team %in% "Gold Coast"
  expect_equal(p0$mean_margin[keep], ((1 + 5 * conv) * V)[keep], tolerance = 1e-8)
  # and the stored state itself is still last season's (not regressed)
  expect_gt(sd(st$state$att[st$state$seen]), 0)
})

test_that("probability and median margin agree with the samples", {
  m <- TD$m
  mod <- shots_ratings_model(SMALL, travel = TD$travel)
  out <- walk_forward(mod, m, seasons = 2012, mode = "round", verbose = FALSE) %>%
    filter(round_number <= 3)
  sp <- vapply(out$score_samples, function(s) {
    mm <- s[, 1] - s[, 2]; mean(mm > 0) + 0.5 * mean(mm == 0)
  }, numeric(1))
  sm <- vapply(out$score_samples, function(s) median(s[, 1] - s[, 2]), numeric(1))
  expect_equal(out$prob_home, sp)
  expect_equal(out$pred_margin, sm)
  expect_true(all(vapply(out$score_samples, function(s) all(dim(s) == c(1000, 2)), logical(1))))
  # the analytic approximation is close to the simulation
  expect_lt(max(abs(out$prob_home - out$prob_normal)), 0.05)
  # the sample means are close to the predicted mean scores
  mh <- vapply(out$score_samples, function(s) mean(s[, 1]), numeric(1))
  expect_lt(max(abs(mh - out$pred_home_score)), 2)
})

test_that("seeds make runs reproducible and independent of run order", {
  m <- TD$m
  run <- function(seed, seasons = 2012) {
    mod <- shots_ratings_model(modifyList(SMALL, list(seed = seed)), travel = TD$travel)
    walk_forward(mod, m, seasons = seasons, mode = "round", verbose = FALSE) %>%
      filter(round_number <= 2)
  }
  a <- run(1); b <- run(1); c <- run(2)
  expect_identical(a$score_samples, b$score_samples)
  expect_identical(a$prob_home, b$prob_home)
  expect_false(identical(a$score_samples, c$score_samples))
  # a game's samples don't depend on which other games were predicted
  mod <- shots_ratings_model(modifyList(SMALL, list(seed = 1)), travel = TD$travel)
  g <- a$game_id[3]
  cut <- min(m$date[m$season == 2012 & m$round_number == a$round_number[3]])
  one <- mod$predict(m %>% filter(!is.na(result), date < cut) %>% arrange(date, game_id),
                     m %>% filter(game_id == g) %>% select(-any_of(RESULT_COLS)),
                     list(season = 2012))
  expect_identical(one$score_samples[[1]], a$score_samples[[3]])
  # and the global RNG stream is left as it was
  set.seed(99); x1 <- runif(1)
  set.seed(99); invisible(run(1)); x2 <- runif(1)
  expect_identical(x1, x2)
})

test_that("the fast tuning path matches the harness", {
  m <- TD$m
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  fast <- sr_fast_backtest(prep, SMALL, seasons = 2011:2012)
  mod <- shots_ratings_model(SMALL, travel = TD$travel, samples = FALSE)
  slow <- walk_forward(mod, m, seasons = 2011:2012, mode = "round", verbose = FALSE)
  j <- inner_join(fast, slow %>% select(game_id, prob_normal, mean_margin),
                  by = "game_id", suffix = c("_fast", "_slow"))
  expect_equal(nrow(j), nrow(slow))
  expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
  expect_equal(j$mean_margin_fast, j$mean_margin_slow, tolerance = 1e-10)
})

test_that("ablation switches run and give sensible outputs", {
  m <- TD$m
  for (pars in list(list(unit = "points", hga = 5), list(conv_layer = FALSE),
                    list(venue = "v1", v_exp = 1), list(dist = "normal"),
                    list(conv_team_w = 0.5), list(temperature = 1.2),
                    list(hga_alpha = 0.01, venue = "both", v_exp = 0.8))) {
    mod <- shots_ratings_model(modifyList(SMALL, pars), travel = TD$travel)
    out <- walk_forward(mod, m %>% filter(season <= 2011), seasons = 2011,
                        mode = "round", verbose = FALSE) %>% filter(round_number <= 2)
    expect_true(all(out$prob_home > 0 & out$prob_home < 1))
    expect_true(all(is.finite(out$pred_margin)))
    expect_true(all(out$pred_home_score > 30 & out$pred_home_score < 160))
  }
})

test_that("residual ML layer trains only on earlier seasons", {
  source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))
  m <- TD$m
  hp <- list(penalty = 0.5, mixture = 0.5)
  run <- function(d) {
    mod <- residual_ml_model(SMALL, engine = "glmnet", hyper = hp, train_from = 2008,
                             travel = TD$travel)
    walk_forward(mod, d, seasons = 2011, mode = "round", verbose = FALSE) %>%
      filter(round_number <= 3)
  }
  a <- run(m)
  # Scramble every 2011 result after round 3: nothing up to round 3 moves.
  later <- m$season == 2011 & m$round_number > 3
  m2 <- m
  m2$home_goals[later] <- 30L
  m2$home_points[later] <- 6L * 30L + m2$home_behinds[later]
  m2$margin[later] <- m2$home_points[later] - m2$away_points[later]
  m2$result[later] <- 1
  b <- run(m2)
  expect_equal(a$prob_home, b$prob_home)
  expect_equal(a$ml_adjust, b$ml_adjust)
  expect_true(all(is.finite(a$ml_adjust)))
  # the adjusted median margin is the backbone's median plus the adjustment
  sm <- vapply(a$score_samples, function(s) median(s[, 1] - s[, 2]), numeric(1))
  expect_equal(a$pred_margin, sm, tolerance = 1e-8)
})

test_that("the adaptive home advantage learns from history only", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  pars <- modifyList(SMALL, list(hga_alpha = 0.01))
  mod <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
  h <- m %>% filter(season <= 2011)
  mod$predict(h, m %>% filter(season == 2012) %>% slice(1) %>% select(-any_of(RESULT_COLS)),
              list(season = 2012))
  st <- mod$state()$state
  expect_true(is.finite(st$hadj) && st$hadj != 0)
  # replaying the same history from scratch gives the same drifted value
  mod2 <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
  mod2$predict(h, m %>% filter(season == 2012) %>% slice(1) %>% select(-any_of(RESULT_COLS)),
               list(season = 2012))
  expect_identical(mod2$state()$state$hadj, st$hadj)
})
