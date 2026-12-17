# Phase 3: season sims, output writer, weekly run (unit tests; no network).
source(here::here("scripts", "model_v2", "run_weekly_v2.R"))

test_that("the production params read from JSON are v2_production_params()", {
  e <- new.env()
  source(here::here("scripts", "model_v2", "eval", "shadow_2027.R"), local = e)
  a <- v2_prod_params(); b <- modifyList(SR_PARAMS, get("v2_production_params", e)())
  expect_equal(a[sort(names(a))], b[sort(names(b))], tolerance = 1e-7)
})

test_that("sim_scores reproduces sr_simulate_one draw for draw", {
  p <- v2_prod_params()
  m <- read_cache(v2_data_dir("matches.parquet"))
  e <- v2_engine(modifyList(p, list(lineup = "none")), load_travel())
  e$advance(m %>% filter(!is.na(result), date < as.Date("2026-03-01")))
  mo <- e$moments(m %>% filter(season == 2026, round_number == 1), list(lineup = "none"))
  for (j in 1:3) {
    a <- sr_simulate_one(mo, j, p)
    b <- sim_scores(mo$mh[j], mo$ma[j], mo$ch[j], mo$ca[j], mo$dp, p, p$n_samples, p$seed + mo$game_id[j])
    expect_identical(unname(a), unname(b))
  }
})

test_that("ladder ranks by premiership points, then percentage", {
  pts <- matrix(c(8, 8, 4, 8, 4, 4), nrow = 2, byrow = TRUE)
  perc <- matrix(c(110, 120, 150, 90, 100, 95), nrow = 2, byrow = TRUE)
  rk <- ladder_rank(pts, perc)
  expect_equal(rk[1, ], c(2L, 1L, 3L))
  expect_equal(rk[2, ], c(1L, 2L, 3L))
  g <- tibble(home_team = c("A", "B"), away_team = c("B", "C"), home_points = c(80, 70), away_points = c(70, 70))
  l <- actual_ladder(g, c("A", "B", "C"))
  expect_equal(l$team, c("A", "C", "B"))
  expect_equal(l$pts, c(4, 2, 2))
})

test_that("finals brackets follow the AFL formats, and completed finals are respected", {
  teams <- sprintf("T%02d", 1:10)
  n <- 50
  rank <- matrix(rep(1:10, each = n), n, 10)
  k <- 10
  # strong favourites: the higher-ranked team always wins (huge home edge via delta)
  delta <- matrix(rep(seq(2000, 200, length.out = 10), each = n), n, 10)
  pm <- list(mh = matrix(30, k, k), ma = matrix(30, k, k), ch = matrix(0.5, k, k), ca = matrix(0.5, k, k),
             dp = list(size = Inf, rho = 0, sd = NA), len = 1)
  p <- v2_prod_params()
  st <- simulate_finals(rank, delta, pm, pm, p, teams, 2026)
  expect_true(all(st[, 1] == 6))                  # 1st wins the flag
  expect_true(all(colSums(st >= 1) == n))         # top 10 all make the finals
  expect_equal(unname(colSums(st >= 2) / n), c(rep(1, 8), 0, 0))   # 7 and 8 win their wildcards
  expect_equal(sum(st >= 5) / n, 2); expect_equal(sum(st >= 4) / n, 4); expect_equal(sum(st >= 3) / n, 6)
  st8 <- simulate_finals(rank, delta, pm, pm, p, teams, 2025)
  expect_equal(unname(colSums(st8 >= 1) / n), c(rep(1, 8), 0, 0))
  # a completed final overrides the simulation: T08 beat T07 in the wildcard round
  done <- c("T07|T10" = "T10")
  st2 <- simulate_finals(rank, delta, pm, pm, p, teams, 2026, done = done)
  expect_true(all(st2[, 10] >= 2) && all(st2[, 7] == 1))
})

test_that("a season sim has real scores, sensible totals and 18 teams", {
  m <- read_cache(v2_data_dir("matches.parquet"))
  e <- v2_engine(modifyList(v2_prod_params(), list(lineup = "none")), load_travel())
  r <- sims_at_cutoff(e, m, 2025, as.Date("2025-06-01"), n_sims = 300)
  expect_equal(length(r$teams), 18)
  s <- r$summary
  expect_equal(sum(s$Top.10), 10); expect_equal(sum(s$Top.4), 4); expect_equal(sum(s$Top.1), 1)
  expect_equal(sum(s$win_league), 1); expect_equal(sum(s$make_gf), 2); expect_equal(sum(s$make_finals), 8)
  hna <- m %>% filter(season == 2025, !is_final)
  expect_equal(sum(s$Wins), nrow(hna))
  expect_equal(sum(s$Margin), 0, tolerance = 1e-6)
  expect_true(all(r$sims$Perc > 40 & r$sims$Perc < 250))
  expect_false(any(s$Perc == 100))
})

test_that("v1 venue experience is reproduced from AFLM.rds", {
  a <- readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))$results %>% filter(Season >= 2020)
  all <- readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))$results
  ve <- v1_venue_exp(all) %>% filter(side == "h", Game %in% a$Game)
  expect_equal(ve$exp, a$Home.Venue.Exp[match(ve$Game, a$Game)])
})

test_that("exp_roster is off by default and only changes the expected level", {
  vp <- lu_value_params()
  expect_null(vp$exp_roster)
  st <- lu_new_state(c("a", "b", "c"))
  rows <- tibble(team = "X", pid = c("a", "b", "c"), played = TRUE, rp = c(20, 10, 5), tog = 0.8, pos = "C")
  for (i in 1:3) st <- lu_update(st, rows, vp)
  base <- lu_side_features(st, "X", NULL, vp)
  vp2 <- vp; vp2$exp_roster <- list(X = c("b", "c"))
  cut <- lu_side_features(st, "X", NULL, vp2)
  expect_lt(cut[["exp_8"]], base[["exp_8"]])
  vp3 <- vp; vp3$exp_roster <- list(Y = "a")
  expect_equal(lu_side_features(st, "X", NULL, vp3), base)
})

test_that("lineup positions are normalised (substitute, emergency, interchange)", {
  expect_equal(lu_normalise_positions(c("SUB", "Sub", "INT", "EMERG", "emergency", "FB", NA)),
               c("SUB", "SUB", "INT", "EMERG", "EMERG", "FB", NA))
})

test_that("the Layer B feed never fails: a broken input gives Layer A", {
  nxt <- tibble(game_id = 1:2, date = as.Date("2027-03-20"))
  f <- suppressMessages(v2_lineup_feed(tibble(), nxt, 2027, as.Date("2027-03-20"), mode = "cache"))
  expect_equal(names(f$features), "game_id")
  expect_false(f$log$ok)
})

test_that("a replayed round reproduces the p2_prod backtest and writes the v1 contract", {
  out <- file.path(tempdir(), "v2_replay_test")
  unlink(out, recursive = TRUE)
  m <- read_cache(v2_data_dir("matches.parquet"))
  rk <- m$round_key[m$season == 2026 & m$round_number == 10][1]
  inp <- v2_inputs_replay(2026, rk, m)
  r <- suppressMessages(run_weekly_v2(inp, out_dir = out, n_sims = 200, shadow = FALSE, lineup_mode = "cache",
                                      log_path = file.path(out, "runs.csv")))
  b <- read_cache(v2_data_dir("backtests", "shots_p2_prod.parquet"))
  nx <- r$pred %>% filter(game_id %in% m$game_id[m$round_key == rk]) %>%
    inner_join(b %>% select(game_id, pb = prob_home, mb = pred_margin, sb = lineup_source), by = "game_id")
  expect_equal(nrow(nx), sum(m$round_key == rk))
  expect_equal(nx$prob_home, nx$pb, tolerance = 1e-12)
  expect_equal(nx$pred_margin, nx$mb)
  expect_equal(nx$lineup_source, nx$sb)
  expect_gt(r$log$carry_teams, 0)   # named teams' lineup term carried into the sims (on by default)
  for (f in c("AFLM_results.csv", "AFLM_predictions.csv", "AFLM_predictions_history_2026.csv",
              "AFLM_elo.csv", "AFLM_sims_combined.csv", "AFLM_sims_history.csv",
              "AFLM_home_away_ongoing.csv", "predictions.csv", "current_elo.csv", "AFLM.rds", "AFLM_sims.rds"))
    expect_true(file.exists(file.path(out, f)), label = f)
  unlink(out, recursive = TRUE)
})

test_that("after the Grand Final the run writes results and ratings only (season complete)", {
  out <- file.path(tempdir(), "v2_complete_test")
  unlink(out, recursive = TRUE)
  m <- read_cache(v2_data_dir("matches.parquet")) %>% filter(season <= 2026)
  aflm <- readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))$results
  inp <- list(matches = m, travel = load_travel(), results_v1 = aflm,
              fixture_v1 = aflm[0, c("Season", "Game", "Date", "Round.Number", "Venue", "Home.Team", "Away.Team")],
              season = 2026, mode = "replay")
  r <- suppressMessages(run_weekly_v2(inp, out_dir = out, n_sims = 100, shadow = FALSE, lineup_mode = "none",
                                      log_path = file.path(out, "runs.csv")))
  expect_null(r$sims); expect_null(r$predictions)
  for (f in c("AFLM_results.csv", "AFLM_elo.csv", "current_elo.csv", "AFLM.rds"))
    expect_true(file.exists(file.path(out, f)), label = f)
  for (f in c("AFLM_predictions.csv", "AFLM_sims_combined.csv", "AFLM_sims.rds"))
    expect_false(file.exists(file.path(out, f)), label = f)
  e <- read_csv(file.path(out, "current_elo.csv"), show_col_types = FALSE)
  expect_equal(nrow(e), 18)
  unlink(out, recursive = TRUE)
})

test_that("the refresh guard spots a changed or missing cached game", {
  source(here::here("scripts", "model_v2", "refresh_v2_data.R"), local = TRUE)
  old <- tibble(id = 1:3, x = c(1, NA, 3))
  expect_length(changed_rows(old, tibble(id = 1:4, x = c(1, NA, 3, 9)), "id"), 0)
  expect_equal(changed_rows(old, tibble(id = 1:3, x = c(1, 2, 3)), "id"), 2L)
  expect_equal(changed_rows(old, tibble(id = c(1L, 3L), x = c(1, 3)), "id"), 2L)
})
