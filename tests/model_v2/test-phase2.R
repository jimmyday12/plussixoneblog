# Phase 2 (Layer B, lineups): walk-forward player values and lineup
# features (no leakage), the lineup term is prediction-only and degrades
# named -> expected -> none without failing, and with the new switches off
# p1b_final and p1c_final reproduce exactly.

source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

if (!exists("TD2")) {
  mm <- read_cache(v2_data_dir("matches.parquet"))
  pg <- lu_player_games(2012:2013, mm)
  TD2 <- list(m = mm, pg = pg,
              games = mm %>% filter(season %in% 2012:2013, game_id %in% pg$game_id),
              travel = load_travel())
  TD2$lf <- lineup_features(TD2$pg, TD2$games)
  TD2$travel_lu <- add_lineups(TD2$travel, TD2$lf)
}
round_cut <- function(season, rnd) min(TD2$games$date[TD2$games$season == season & TD2$games$round_number == rnd])

test_that("player values and lineup features use only games before the round", {
  cut <- round_cut(2013, 10)
  pg2 <- TD2$pg
  later <- pg2$date >= cut
  pg2$rp[later] <- pg2$rp[later] + 25
  pg2$tog[later] <- 1
  lf2 <- lineup_features(pg2, TD2$games)
  early <- TD2$games$game_id[TD2$games$date < cut]
  a <- TD2$lf %>% filter(game_id %in% early) %>% arrange(game_id)
  b <- lf2 %>% filter(game_id %in% early) %>% arrange(game_id)
  expect_gt(nrow(a), 250)
  expect_identical(a, b)
  # games in the round itself don't see that round's results either
  r10 <- TD2$games$game_id[TD2$games$season == 2013 & TD2$games$round_number == 10]
  expect_identical(TD2$lf %>% filter(game_id %in% r10) %>% arrange(game_id),
                   lf2 %>% filter(game_id %in% r10) %>% arrange(game_id))
  # later rounds do see them
  r12 <- TD2$games$game_id[TD2$games$season == 2013 & TD2$games$round_number == 12]
  expect_false(isTRUE(all.equal(TD2$lf %>% filter(game_id %in% r12) %>% arrange(game_id),
                                lf2 %>% filter(game_id %in% r12) %>% arrange(game_id))))
})

test_that("the named team is the only same-game input, and it moves only its own game", {
  g <- TD2$games %>% filter(season == 2013, round_number == 15) %>% slice(1)
  pg2 <- TD2$pg
  # replace the home team's best-known named player with a player who has never played
  vets <- unique(pg2$pid[pg2$season == 2012 & pg2$played])
  i <- which(pg2$game_id == g$game_id & pg2$team == g$home_team & pg2$named & pg2$pid %in% vets)[1]
  pg2$pid[i] <- "NEW_PLAYER"
  pg2$played[i] <- FALSE   # (so he never enters the history either)
  lf2 <- lineup_features(pg2, TD2$games)
  x <- TD2$lf %>% filter(game_id == g$game_id); y <- lf2 %>% filter(game_id == g$game_id)
  expect_false(identical(x$lu_named_8_h, y$lu_named_8_h))
  expect_identical(x$lu_exp_8_h, y$lu_exp_8_h)      # the expected level doesn't use the named team
  expect_identical(x$lu_named_8_a, y$lu_named_8_a)
  expect_equal(y$lu_n_debut_h, x$lu_n_debut_h + 1)
  same_round <- TD2$games$game_id[TD2$games$round_key == g$round_key & TD2$games$game_id != g$game_id]
  expect_identical(TD2$lf %>% filter(game_id %in% same_round) %>% arrange(game_id),
                   lf2 %>% filter(game_id %in% same_round) %>% arrange(game_id))
})

test_that("player values: debutants get the replacement rate, shrinkage and decay behave", {
  vp <- modifyList(LU_PARAMS, list(d = 0.9, n0 = 2, r = 8))
  st <- lu_new_state(c("a", "b"))
  expect_equal(lu_rate(st, c("a", "zz"), vp), c(8, 8))
  rows <- tibble(team = "T", pid = "a", pos = "C", played = TRUE, rp = 20, tog = 1)
  st <- lu_update(st, rows, vp)
  expect_equal(lu_rate(st, "a", vp), (20 + 2 * 8) / (1 + 2))
  st <- lu_update(st, rows %>% mutate(rp = 10), vp)
  expect_equal(lu_rate(st, "a", vp), (0.9 * 20 + 10 + 16) / (0.9 + 1 + 2))
  expect_identical(lu_group(st, c("a", "b")), c("mid", "gen"))
  # a roster's value is rescaled to 18 on-field players
  v <- lu_roster_value(rep(10, 22), rep(1, 22), rep("gen", 22))
  expect_equal(v[["total"]], 180)
})

test_that("the lineup term degrades named -> expected -> none and never fails", {
  ff <- function(travel) sr_features(TD2$games, travel, function(x) match(x, sort(unique(c(TD2$games$home_team, TD2$games$away_team)))))
  tr <- TD2$travel_lu
  ids <- TD2$games$game_id[TD2$games$season == 2013][1:3]
  tr$lu_named_8_h[tr$game_id == ids[2]] <- NA                       # named missing -> expected
  tr$lu_named_8_a[tr$game_id == ids[3]] <- NA; tr$lu_exp_8_a[tr$game_id == ids[3]] <- NA  # -> none
  f <- ff(tr)
  i <- match(ids, f$game_id)
  p <- modifyList(SR_PARAMS, list(lineup = "named", beta_lu = 0.25, beta_lu_exp = 0.1, lu_n = 8))
  lt <- sr_lineup_term(f, p, i)
  expect_identical(lt$source, c("named", "expected", "none"))
  expect_equal(lt$term[1], 0.25 * (f$lu$lu_named_8_h[i[1]] - f$lu$lu_named_8_a[i[1]]))
  expect_equal(lt$term[2], 0.1 * (f$lu$lu_exp_8_h[i[2]] - f$lu$lu_exp_8_a[i[2]]))
  expect_identical(lt$term[3], 0)
  # the expected level alone ignores the named team
  pe <- modifyList(p, list(lineup = "expected"))
  expect_true(all(sr_lineup_term(f, pe, i[1:2])$source == "expected"))
  # errors (a broken lineup table, a missing window) give no adjustment, not a failure
  fb <- f; fb$lu <- "garbage"
  expect_identical(sr_lineup_term(fb, p, i)$source, rep("none", 3))
  expect_identical(sr_lineup_term(f, modifyList(p, list(lu_n = 99)), i)$source, rep("none", 3))
  # no lineup columns at all, or lineup = "none": nothing
  expect_null(ff(TD2$travel)$lu)
  expect_true(all(sr_lineup_term(ff(TD2$travel), p, i)$term == 0))
  # a team whose state is broken gives NA features and an error count, not a stop
  st <- lu_new_state(unique(TD2$pg$pid)); st$hist[["Carlton"]] <- list("broken")
  out <- lu_round_features(st, TD2$games %>% filter(home_team == "Carlton") %>% slice(1),
                           TD2$pg %>% filter(named), lu_value_params())
  expect_true("error" %in% names(out))
})

test_that("the production entry point degrades instead of failing", {
  g <- TD2$games %>% filter(season == 2013, round_number == 5)
  # a broken player table: every game falls back to Layer A
  bad <- suppressMessages(lineup_features_safe(TD2$pg %>% select(-date), g))
  expect_identical(names(bad), "game_id")
  expect_false(any(startsWith(names(add_lineups(TD2$travel, bad)), "lu_")))   # -> no lineup term
  # no named team for this round (selection not announced): the expected level
  pg_pre <- TD2$pg %>% mutate(named = named & !(game_id %in% g$game_id))
  lf <- lineup_features_safe(pg_pre, TD2$games %>% filter(season %in% 2012:2013))
  x <- lf %>% filter(game_id %in% g$game_id)
  expect_true(all(is.na(x$lu_named_8_h)) && all(!is.na(x$lu_exp_8_h)))
  expect_identical(x$lu_exp_8_h, TD2$lf %>% filter(game_id %in% x$game_id) %>%
                     arrange(match(game_id, x$game_id)) %>% pull(lu_exp_8_h))
})

test_that("missing lineups reproduce Layer A exactly, and the term is prediction-only", {
  m <- TD2$m %>% filter(season >= 2008, season <= 2013)
  base <- list(start_season = 2008, n_samples = 500, k = 0.1, carry = 0.65, hga = 1.0,
               venue = "both", v_exp = 0.8, mu_alpha = 0.03)
  run <- function(pars, travel) walk_forward(shots_ratings_model(pars, travel = travel), m,
                                             seasons = 2013, mode = "round", verbose = FALSE) %>%
    filter(round_number <= 3) %>% arrange(game_id)
  a <- run(base, TD2$travel)
  tr_na <- TD2$travel_lu %>% mutate(across(starts_with("lu_"), ~ NA_real_))
  on <- modifyList(base, list(lineup = "named", beta_lu = 0.3))
  b <- run(on, tr_na)
  expect_identical(a$prob_home, b$prob_home)
  expect_identical(a$score_samples, b$score_samples)
  expect_true(all(b$lineup_source == "none"))
  # with lineups the ratings (the pass) are unchanged; only the prediction moves
  mod1 <- shots_ratings_model(base, travel = TD2$travel, samples = FALSE)
  mod2 <- shots_ratings_model(on, travel = TD2$travel_lu, samples = FALSE)
  h <- m %>% filter(!is.na(result), season <= 2012)
  fx <- m %>% filter(season == 2013, round_number == 1) %>% select(-any_of(RESULT_COLS))
  p1 <- mod1$predict(h, fx, list(season = 2013)); p2 <- mod2$predict(h, fx, list(season = 2013))
  expect_identical(mod1$state()$state$att, mod2$state()$state$att)
  expect_false(isTRUE(all.equal(p1$prob_home, p2$prob_home)))
  expect_true(all(p2$lineup_source == "named"))
})

test_that("the fast path matches the harness with the lineup term on", {
  m <- TD2$m %>% filter(season >= 2008, season <= 2013)
  pars <- list(start_season = 2008, k = 0.1, carry = 0.65, hga = 1.0, venue = "both", v_exp = 0.8,
               mu_alpha = 0.03, lineup = "named", beta_lu = 0.25, beta_lu_exp = 0.1, lu_n = 8, width_wf = 2)
  prep <- sr_prepare(m, TD2$travel_lu, start_season = 2008)
  fast <- sr_fast_backtest(prep, pars, seasons = 2013)
  slow <- walk_forward(shots_ratings_model(pars, travel = TD2$travel_lu, samples = FALSE), m,
                       seasons = 2013, mode = "round", verbose = FALSE)
  j <- inner_join(fast, slow %>% select(game_id, prob_normal, pred_home_score), by = "game_id",
                  suffix = c("_fast", "_slow"))
  expect_equal(nrow(j), nrow(slow))
  expect_equal(j$prob, j$prob_normal, tolerance = 1e-10)
  expect_equal(j$pred_home_score_fast, j$pred_home_score_slow, tolerance = 1e-10)
})

test_that("with the Layer B switches off, p1b_final and p1c_final reproduce exactly", {
  skip_if_not(file.exists(v2_data_dir("tuning", "shots_p1c_final.json")))
  skip_if_not(file.exists(LU_FEATURES_PATH))
  source(here::here("scripts", "model_v2", "eval", "tune_shots.R"), local = TRUE)
  travel_lu <- add_lineups(load_travel())
  mall <- read_cache(v2_data_dir("matches.parquet"))
  for (cfg in c("p1b_final", "p1c_final")) {
    pars <- tuned_params(cfg)
    expect_identical(pars$lineup %||% "none", "none")
    expect_identical(pars$beta_lu %||% 0, 0)
    old <- read_cache(v2_data_dir("backtests", paste0("shots_", cfg, ".parquet"))) %>%
      filter(season == 2019, round_number <= 2)
    mm <- mall %>% filter(season < 2019 | (season == 2019 & round_number <= 2))
    for (pp in list(pars, modifyList(pars, list(lineup = "named", beta_lu = 0)))) {
      out <- walk_forward(shots_ratings_model(pp, travel = travel_lu, keep_samples = FALSE), mm,
                          seasons = 2019, mode = "round", verbose = FALSE) %>% filter(round_number <= 2)
      j <- inner_join(old, out, by = "game_id")
      expect_equal(nrow(j), nrow(old))
      expect_identical(j$prob_home.x, j$prob_home.y, info = cfg)
      expect_identical(j$pred_margin.x, j$pred_margin.y, info = cfg)
      expect_identical(j$pred_home_score.x, j$pred_home_score.y, info = cfg)
    }
    js <- jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")))
    prep <- sr_prepare(mall, travel_lu)
    expect_equal(sr_fast_loss(prep, pars), js$log_loss, tolerance = 1e-7)
  }
})

test_that("B2 trains on lineup rows from 2013 on, never on the season it predicts", {
  skip_if_not_installed("tidymodels")
  source(here::here("scripts", "model_v2", "eval", "models", "lineup_ml.R"), local = TRUE)
  lf <- b2_lineup_frame(TD2$travel_lu, 8)
  expect_identical(names(lf), c("game_id", setdiff(B2_FEATURES, "exp_margin")))
  r <- TD2$travel_lu %>% filter(!is.na(lu_named_8_h)) %>% slice(1)
  expect_equal(lf$dL[lf$game_id == r$game_id], r$lu_named_8_h - r$lu_named_8_a)
  m <- TD2$m %>% filter(season >= 2008, season <= 2013, !is.na(result)) %>% arrange(date, game_id)
  mod <- shots_ratings_model(list(start_season = 2008, record = TRUE), travel = TD2$travel_lu, samples = FALSE)
  mod$predict(m, m %>% slice_tail(n = 1) %>% select(-any_of(RESULT_COLS)), list(season = 2014))
  tr <- b2_training_frame(mod$state()$state, TD2$travel_lu, 8)
  expect_true(all(tr$season >= B2_TRAIN_FROM))
  expect_false(anyNA(tr[, B2_FEATURES]))
})

test_that("lu_cap clamps the lineup delta and its default changes nothing", {
  f <- sr_features(TD2$games, TD2$travel_lu, function(x) match(x, sort(unique(c(TD2$games$home_team, TD2$games$away_team)))))
  p <- modifyList(SR_PARAMS, list(lineup = "named", beta_lu = 0.25, lu_n = 8))
  a <- sr_lineup_term(f, p); b <- sr_lineup_term(f, modifyList(p, list(lu_cap = 3)))
  expect_identical(sr_lineup_term(f, modifyList(p, list(lu_cap = Inf)))$term, a$term)
  expect_true(all(abs(b$term) <= 0.25 * 3 + 1e-12))
  expect_gt(sum(abs(a$term) > 0.75 + 1e-9), 0)
})

test_that("the production config is the Phase 2 chain run, and shadow configs are fixed", {
  skip_if_not(file.exists(v2_data_dir("tuning", "shots_p2_rules.json")))
  source(here::here("scripts", "model_v2", "eval", "shadow_2027.R"), local = TRUE)
  p <- v2_production_params()
  expect_identical(p$lineup, "named"); expect_identical(p$fast, "none"); expect_equal(p$width_wf, 10)
  expect_equal(p$beta_lu, tuned_params("p2_b1_noform")$beta_lu)
  expect_equal(p$beta_lu_exp, tuned_params("p2_b1_exp")$beta_lu_exp)
  expect_identical(SHADOW_2027$layer_a$params()$lineup, "none")
  expect_equal(SHADOW_2027$b1_half$params()$beta_lu, 0.5 * p$beta_lu)
  expect_equal(SHADOW_2027$b1_cap12$params()$lu_cap, 12)
})
