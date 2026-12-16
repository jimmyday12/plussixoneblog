# Phase 1c (Layer A backbone): two-timescale "form", time-varying home
# advantage, rest / fatigue features, the within-season mu profile and the
# walk-forward width. No leakage, schedule features from the fixture only,
# the fast path matches the harness, defaults reproduce p1b_final, seeds
# stay reproducible.

source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

if (!exists("TD")) {
  TD <- list(m = read_cache(v2_data_dir("matches.parquet")) %>% filter(season >= 2008, season <= 2012),
             travel = load_travel())
}
P1C <- list(start_season = 2008, n_samples = 1000, k = 0.1, carry = 0.65,
            hga = 1.0, b_km = 0.4, b_tz = 0.3, venue = "both", v_exp = 0.8,
            mu_alpha = 0.03, mu_reset = 0.3, conv_alpha = 0.001)
SWITCHES <- list(
  fast_attdef = list(fast = "attdef", fast_k = 0.08, fast_decay = 0.7, fast_carry = 0.4),
  fast_margin = list(fast = "margin", fast_k = 0.08, fast_decay = 0.7, fast_carry = 0.4),
  hga_drift   = list(hga_alpha = 0.004, hga_reset = 0.6),
  hga_scale   = list(hga_scale_alpha = 0.002, hga_scale_reset = 0.6),
  rest        = list(b_short = -0.6, b_bye = -0.5, b_cum = -0.3, b_short_travel = -0.4),
  month       = list(mu_season = "month", mu_m3 = 1.5, mu_m4 = 0.5, mu_m8 = 1),
  width       = list(width_wf = 2)
)
ALL_ON <- Reduce(modifyList, SWITCHES, P1C)

perturb_later <- function(m, season = 2011, from_round = 10) {
  later <- m$season == season & m$round_number >= from_round
  m$home_goals[later] <- m$away_goals[later] + 9L
  m$home_points[later] <- 6L * m$home_goals[later] + m$home_behinds[later]
  m$margin[later] <- m$home_points[later] - m$away_points[later]
  m$result[later] <- 1
  m
}

test_that("form, home advantage, mu profile and width use only earlier games", {
  m <- TD$m
  m2 <- perturb_later(m)
  for (nm in names(SWITCHES)) {
    pars <- modifyList(P1C, SWITCHES[[nm]])
    run <- function(d) walk_forward(shots_ratings_model(pars, travel = TD$travel, samples = FALSE),
                                    d, seasons = 2011:2012, mode = "round", verbose = FALSE)
    a <- run(m); b <- run(m2)
    early <- a$season == 2011 & a$round_number <= 10
    expect_equal(a$prob_home[early], b$prob_home[early], info = nm)
    expect_equal(a$pred_home_score[early], b$pred_home_score[early], info = nm)
    # later games (and next season, via the season resets) do see them
    expect_false(isTRUE(all.equal(a$prob_home[!early], b$prob_home[!early])), info = nm)
  }
})

test_that("the season resets and the width fit use only completed seasons", {
  m <- TD$m
  # perturbing 2012 results cannot change any 2012 prediction's width, and
  # the width for 2012 is fitted on 2010-2011 only
  m2 <- perturb_later(m, 2012, 5)
  pars <- modifyList(P1C, SWITCHES$width)
  run <- function(d) walk_forward(shots_ratings_model(pars, travel = TD$travel, samples = FALSE),
                                  d, seasons = 2012, mode = "round", verbose = FALSE)
  a <- run(m); b <- run(m2)
  expect_true(all(a$var_scale_used == a$var_scale_used[1]))
  expect_equal(a$var_scale_used, b$var_scale_used)
  # the fit itself: rows of the season being predicted are ignored
  st <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
  st$predict(m %>% filter(!is.na(result)), m %>% slice(1) %>% select(-any_of(RESULT_COLS)),
             list(season = 2013))
  wl <- st$state()$state$wlog
  v <- sr_width_fit(wl, 2012, 2)
  wl2 <- wl; wl2[wl2[, "season"] == 2012, "hp"] <- 300
  expect_equal(sr_width_fit(wl2, 2012, 2), v)
  expect_false(isTRUE(all.equal(sr_width_fit(wl2, 2013, 2), sr_width_fit(wl, 2013, 2))))
  # the home-advantage reset uses the season just finished: perturbing 2012
  # moves the 2013 start, not any 2012 prediction
  hp <- modifyList(P1C, SWITCHES$hga_drift)
  run2 <- function(d) walk_forward(shots_ratings_model(hp, travel = TD$travel, samples = FALSE),
                                   d, seasons = 2012, mode = "round", verbose = FALSE)
  x <- run2(m); y <- run2(m2)
  pre <- x$round_number < 5
  expect_equal(x$hadj[pre], y$hadj[pre])
})

test_that("the fast path matches the harness with every Phase 1c switch on", {
  m <- TD$m
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  for (pars in c(SWITCHES, list(all = ALL_ON))) {
    pars <- modifyList(P1C, pars)
    fast <- sr_fast_backtest(prep, pars, seasons = 2011:2012)
    mod <- shots_ratings_model(pars, travel = TD$travel, samples = FALSE)
    slow <- walk_forward(mod, m, seasons = 2011:2012, mode = "round", verbose = FALSE)
    j <- inner_join(fast, slow %>% select(game_id, prob_normal, pred_home_score), by = "game_id",
                    suffix = c("_fast", "_slow"))
    expect_equal(nrow(j), nrow(slow))
    # the season rollover happens at predict time for round 1 and in the
    # pass for the rest: both must agree
    expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
    expect_equal(j$pred_home_score_fast, j$pred_home_score_slow, tolerance = 1e-10)
  }
})

test_that("rest features come from the fixture only and handle round 1 and byes", {
  tg <- read_cache(v2_data_dir("team_games.parquet")) %>% filter(season >= 2010, season <= 2021)
  mm <- read_cache(v2_data_dir("matches.parquet")) %>% filter(season >= 2010, season <= 2021)
  a <- sr_schedule_features(tg, mm)
  # no result columns at all, or scrambled results: identical features
  b <- sr_schedule_features(tg %>% select(-points_for, -points_against),
                            mm %>% select(-any_of(RESULT_COLS)))
  expect_identical(a, b)
  tg2 <- tg; tg2$points_for <- rev(tg2$points_for)
  mm2 <- mm; mm2$home_points <- 0L
  expect_identical(sr_schedule_features(tg2, mm2), a)
  # round 1 (each team's first game of a season): no break, nothing flagged
  first <- a %>% group_by(team, season) %>% filter(date == min(date)) %>% ungroup()
  expect_true(all(is.na(first$brk)) && all(is.na(first$hours_rest)))
  expect_false(any(first$short | first$post_bye | first$team_bye | first$short_travel |
                     first$prev_interstate))
  expect_true(all(first$n_short3 == 0))
  # byes: a team bye is a gap in the team's home-and-away rounds, and its
  # break is long
  x <- tg %>% select(game_id, team, round_index, is_final) %>% inner_join(a, by = c("game_id", "team")) %>%
    arrange(team, date) %>% group_by(team, season) %>%
    mutate(prev_ri = lag(round_index)) %>% ungroup()
  byes <- x %>% filter(team_bye)
  expect_gt(nrow(byes), 50)
  expect_true(all(byes$round_index - byes$prev_ri >= 2))
  expect_gt(mean(byes$brk >= 10), 0.9)
  expect_true(all(x$post_bye == (!is.na(x$brk) & x$brk >= 10)))
  # 2020: the restart after the suspension is not a break
  r20 <- x %>% filter(season == 2020, round_index == 2)
  expect_true(all(is.na(r20$brk)))
  # hours agree with days
  ok <- !is.na(a$brk)
  expect_true(all(abs(a$hours_rest[ok] / 24 - a$brk[ok]) < 1))
  # the model's rest term is finite in round 1 and zero when switched off
  f <- sr_features(TD$m, TD$travel, function(x) match(x, sort(unique(c(TD$m$home_team, TD$m$away_team)))))
  rt <- rest_term(f, modifyList(SR_PARAMS, SWITCHES$rest))
  expect_true(all(is.finite(rt)))
  expect_true(all(rest_term(f, SR_PARAMS) == 0))
  # the existing Phase 1 features are unchanged by the extra columns
  old <- TD$travel %>% select(game_id, home_km, home_tz, home_rest, away_km, away_tz, away_rest)
  tgall <- read_cache(v2_data_dir("team_games.parquet"))
  h <- tgall %>% filter(is_home) %>% transmute(game_id, home_km = travel_km, home_tz = tz_crossed, home_rest = days_rest)
  aw <- tgall %>% filter(!is_home) %>% transmute(game_id, away_km = travel_km, away_tz = tz_crossed, away_rest = days_rest)
  ref <- full_join(h, aw, by = "game_id")
  j <- inner_join(old, ref, by = "game_id")
  expect_equal(nrow(j), nrow(ref))
  for (cc in c("home_km", "home_tz", "home_rest", "away_km", "away_tz", "away_rest"))
    expect_identical(j[[paste0(cc, ".x")]], j[[paste0(cc, ".y")]])
})

test_that("the two-timescale form is a fast, decaying, centred component", {
  m <- TD$m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  teams <- sort(unique(c(m$home_team, m$away_team)))
  f <- sr_features(m, TD$travel, function(x) match(x, teams))
  pars <- modifyList(SR_PARAMS, modifyList(P1C, SWITCHES$fast_attdef))
  st <- sr_process(sr_new_state(length(teams)), f, which(m$season <= 2010), pars, teams)
  act <- st$seen & st$last >= 2010 - 1
  expect_equal(mean(st$gatt[act]), 0, tolerance = 1e-12)
  expect_equal(mean(st$gdef[act]), 0, tolerance = 1e-12)
  expect_gt(sd(st$gatt[act]), 0)
  # with fast_k = 0 it is identically 0 and predictions equal the base model
  z <- modifyList(pars, list(fast_k = 0))
  s0 <- sr_process(sr_new_state(length(teams)), f, which(m$season <= 2010), z, teams)
  expect_true(all(s0$gatt == 0) && all(s0$gdef == 0))
  base <- modifyList(pars, list(fast = "none"))
  s1 <- sr_process(sr_new_state(length(teams)), f, which(m$season <= 2010), base, teams)
  expect_equal(s0$att, s1$att)
  # the season carry shrinks it at the rollover (predict time)
  r <- sr_regress(st, pars, 2011)
  expect_equal(r$gatt, st$gatt * pars$fast_carry)
})

test_that("the month profile moves mu by month and keeps mu deseasonalised", {
  m <- TD$m
  prep <- sr_prepare(m, TD$travel, start_season = 2008)
  a <- sr_fast_backtest(prep, P1C, seasons = 2012)
  b <- sr_fast_backtest(prep, modifyList(P1C, list(mu_season = "month", mu_m3 = 0, mu_m4 = 0, mu_m5 = 0,
                                                   mu_m6 = 0, mu_m7 = 0, mu_m8 = 0, mu_m9 = 0)),
                        seasons = 2012)
  expect_equal(a$pred_home_score, b$pred_home_score)
  # a constant profile is absorbed by mu (mu tracks the deseasonalised level)
  c3 <- sr_fast_backtest(prep, modifyList(P1C, list(mu_season = "month", mu_m3 = 1, mu_m4 = 1, mu_m5 = 1,
                                                    mu_m6 = 1, mu_m7 = 1, mu_m8 = 1, mu_m9 = 1)),
                         seasons = 2012)
  expect_lt(max(abs(c3$pred_home_score - a$pred_home_score)), 0.05)
})

test_that("seeds stay reproducible with the Phase 1c switches on", {
  m <- TD$m
  pars <- modifyList(ALL_ON, list(seed = 13))
  run <- function() walk_forward(shots_ratings_model(pars, travel = TD$travel), m,
                                 seasons = 2012, mode = "round", verbose = FALSE) %>%
    filter(round_number <= 2)
  a <- run(); b <- run()
  expect_identical(a$score_samples, b$score_samples)
  expect_identical(a$prob_home, b$prob_home)
  set.seed(5); r1 <- runif(1)
  set.seed(5); invisible(run()); r2 <- runif(1)
  expect_identical(r1, r2)
})

test_that("with the new switches off, p1b_final is reproduced exactly", {
  skip_if_not(file.exists(v2_data_dir("backtests", "shots_p1b_final.parquet")))
  skip_if_not(file.exists(v2_data_dir("tuning", "shots_p1b_final.json")))
  source(here::here("scripts", "model_v2", "eval", "tune_shots.R"), local = TRUE)
  pars <- tuned_params("p1b_final")
  # every Phase 1c parameter is at its default
  p1c_names <- names(SR_PARAMS)[-seq_len(which(names(SR_PARAMS) == "stretch"))]
  expect_true(all(c("fast", "hga_reset", "b_short", "mu_season", "width_wf") %in% p1c_names))
  expect_true(all(vapply(p1c_names, function(n) is.null(pars[[n]]) ||
                           identical(pars[[n]], SR_PARAMS[[n]]), TRUE)))
  old <- read_cache(v2_data_dir("backtests", "shots_p1b_final.parquet")) %>%
    filter(season == 2019, round_number <= 2)
  mall <- read_cache(v2_data_dir("matches.parquet")) %>%
    filter(season < 2019 | (season == 2019 & round_number <= 2))
  mod <- shots_ratings_model(pars, travel = TD$travel, keep_samples = FALSE)
  out <- walk_forward(mod, mall, seasons = 2019, mode = "round", verbose = FALSE) %>%
    filter(round_number <= 2)
  j <- inner_join(old, out, by = "game_id")
  expect_equal(nrow(j), nrow(old))
  expect_identical(j$prob_home.x, j$prob_home.y)
  expect_identical(j$pred_margin.x, j$pred_margin.y)
  expect_identical(j$pred_home_score.x, j$pred_home_score.y)
  # and the 2000-2016 tuning objectives
  prep <- sr_prepare(read_cache(v2_data_dir("matches.parquet")), TD$travel)
  j1b <- jsonlite::read_json(v2_data_dir("tuning", "shots_p1b_final.json"))
  expect_equal(sr_fast_loss(prep, pars), j1b$log_loss, tolerance = 1e-7)
  expect_equal(sr_fast_rmse(prep, pars), j1b$score_rmse, tolerance = 1e-7)
})
