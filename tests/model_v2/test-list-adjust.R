# Pre-season list adjustment (docs/model-v2/list-adjustment.md): with the
# switch off production (p2_prod) reproduces exactly, ΔList for season s uses
# only games before s's first game and s's pre-season list, the best-22 rule,
# centring, and the pass and prediction-time rollovers apply the same shift.

source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))
source(here::here("scripts", "model_v2", "eval", "models", "list_adjust.R"))

if (!exists("TDL")) {
  mm <- read_cache(v2_data_dir("matches.parquet"))
  TDL <- list(m = mm, pg = lu_player_games(2012:2014, mm),
              lists = load_player_lists(2013:2014),
              prev = bind_rows(lapply(2012:2013, function(s) read_cache(v2_raw_dir(sprintf("player_lists_%d.parquet", s))))))
  TDL$ld <- list_values(TDL$pg, TDL$lists, 2013:2014, mm, lists_prev = TDL$prev)
}
prod_params <- function() jsonlite::read_json(v2_data_dir("tuning", "v2_production.json"), simplifyVector = TRUE)$params

test_that("the switch is off by default and production doesn't use it", {
  expect_identical(SR_PARAMS$list_adj, "none")
  expect_identical(SR_PARAMS$beta_list, 0)
  p <- prod_params()
  expect_identical(p$list_adj %||% "none", "none")
  expect_identical(p$beta_list %||% 0, 0)
  expect_false(sr_list_on(modifyList(SR_PARAMS, p)))
  expect_false(sr_list_on(modifyList(SR_PARAMS, list(list_adj = "best22", beta_list = 0))))
  expect_false(sr_list_on(modifyList(SR_PARAMS, list(list_adj = "none", beta_list = 0.3))))
})

test_that("with the list switch off, p2_prod reproduces exactly (harness and fast path)", {
  skip_if_not(file.exists(v2_data_dir("backtests", "shots_p2_prod.parquet")))
  skip_if_not(file.exists(LU_FEATURES_PATH))
  travel_lu <- add_lineups(load_travel())
  mall <- TDL$m
  old <- read_cache(v2_data_dir("backtests", "shots_p2_prod.parquet")) %>%
    filter(season == 2019, round_number <= 2)
  mm <- mall %>% filter(season < 2019 | (season == 2019 & round_number <= 2))
  p <- prod_params()
  for (pp in list(p, modifyList(p, list(list_adj = "best22", beta_list = 0)),
                  modifyList(p, list(list_adj = "none", beta_list = 0.3)))) {
    out <- walk_forward(shots_ratings_model(pp, travel = travel_lu, keep_samples = FALSE), mm,
                        seasons = 2019, mode = "round", verbose = FALSE) %>% filter(round_number <= 2)
    j <- inner_join(old, out, by = "game_id")
    expect_equal(nrow(j), nrow(old))
    expect_identical(j$prob_home.x, j$prob_home.y)
    expect_identical(j$pred_margin.x, j$pred_margin.y)
    expect_identical(j$pred_home_score.x, j$pred_home_score.y)
    expect_identical(j$lineup_source.x, j$lineup_source.y)
  }
  prep <- sr_prepare(mall %>% filter(season <= 2014), travel_lu)
  a <- sr_fast_backtest(prep, p, 2013:2014)
  b <- sr_fast_backtest(prep, modifyList(p, list(list_adj = "change", beta_list = 0)), 2013:2014)
  expect_identical(a$prob, b$prob)
})

test_that("ΔList for season s uses only games before s's first game", {
  cut <- min(TDL$m$date[TDL$m$season == 2014])
  pg2 <- TDL$pg
  later <- pg2$date >= cut
  expect_gt(sum(later & pg2$played), 5000)
  pg2$rp[later] <- pg2$rp[later] + 25
  pg2$tog[later] <- 1
  pg2$pid[later & pg2$played][1:50] <- paste0("NEW_", 1:50)
  ld2 <- list_values(pg2, TDL$lists, 2013:2014, TDL$m, lists_prev = TDL$prev)
  expect_identical(TDL$ld %>% filter(season == 2014), ld2 %>% filter(season == 2014))
  expect_identical(TDL$ld %>% filter(season == 2013), ld2 %>% filter(season == 2013))
  # and 2014 does see 2013's games (positive control)
  pg3 <- TDL$pg
  in13 <- pg3$season == 2013
  pg3$rp[in13] <- pg3$rp[in13] + 25
  ld3 <- list_values(pg3, TDL$lists, 2014, TDL$m, lists_prev = TDL$prev)
  expect_false(isTRUE(all.equal(TDL$ld %>% filter(season == 2014) %>% pull(best22), ld3$best22)))
  # a season's value uses its own list (and the previous one for "change") only
  l2 <- TDL$lists %>% filter(season == 2013)
  ld4 <- list_values(TDL$pg, l2, 2013:2014, TDL$m, lists_prev = TDL$prev %>% filter(season == 2012))
  expect_identical(ld4 %>% select(-games_before), TDL$ld %>% filter(season == 2013) %>% select(-games_before))
  # mid-season draftees are not on the pre-season list
  expect_true(is_midseason_addition("Mid-Season Draft", 2024, 2024))
  expect_false(is_midseason_addition("Mid-Season Draft", 2023, 2024))
  expect_false(is_midseason_addition("National Draft", 2024, 2024))
})

test_that("best 22: top 22 by rate x expected share, centred ΔList", {
  vp <- modifyList(LU_PARAMS, list(d = 0.9, n0 = 2, r = 8))
  pids <- sprintf("p%02d", 1:25)
  st <- lu_new_state(pids)
  for (i in 1:24) st <- lu_update(st, tibble(team = "T", pid = pids[i], pos = "C", played = TRUE,
                                             rp = i, tog = 1), vp)
  b <- ls_best(st, c(pids, "draftee"), vp)
  rate <- lu_rate(st, c(pids, "draftee"), vp); e <- lu_etog(st, c(pids, "draftee"), vp)
  top <- c(pids, "draftee")[order(-(rate * e), c(pids, "draftee"))][1:22]
  expect_setequal(b$pid, top)
  expect_equal(b$value, lu_roster_value(rate[match(top, c(pids, "draftee"))], e[match(top, c(pids, "draftee"))],
                                        rep("mid", 22))[["total"]])
  expect_false("p01" %in% b$pid)   # the lowest-rated players miss out
  expect_equal(ls_best(st, pids[1:5], vp)$pid %>% length(), 5)
  # centring and coverage
  expect_equal(nrow(TDL$ld), 36)
  expect_equal(TDL$ld %>% group_by(season) %>% summarise(m = mean(dlist), c = mean(dchange)) %>%
                 summarise(x = max(abs(c(m, c)))) %>% pull(x), 0, tolerance = 1e-10)
  expect_true(all(TDL$ld$n_list >= 38))
  expect_true(all(TDL$ld$typ_kept > 0.6))
})

test_that("the rating shift is beta x ΔList / 2 each, the same in the pass and at prediction", {
  teams <- sort(unique(c(TDL$m$home_team, TDL$m$away_team)))
  m <- TDL$m %>% filter(season >= 2010, season <= 2013, !is.na(result)) %>% arrange(date, game_id)
  f <- sr_features(m, load_travel(), function(x) match(x, teams))
  base <- modifyList(SR_PARAMS, prod_params())
  base$lineup <- "none"
  dv <- setNames(c(10, -6), c("2013|Adelaide", "2013|Sydney"))
  on <- modifyList(base, list(list_adj = "best22", beta_list = 0.3, list_delta = dv))
  i12 <- which(f$season <= 2012)
  st <- sr_process(sr_new_state(length(teams)), f, i12, base, teams)
  r0 <- sr_regress(st, base, 2013, teams)
  r1 <- sr_regress(st, on, 2013, teams)
  ia <- match("Adelaide", teams); is <- match("Sydney", teams)
  expect_equal(r1$att[ia] - r0$att[ia], 1.5); expect_equal(r1$def[ia] - r0$def[ia], 1.5)
  expect_equal(r1$att[is] - r0$att[is], -0.9); expect_equal(r1$def[is] - r0$def[is], -0.9)
  other <- setdiff(seq_along(teams), c(ia, is))
  expect_identical(r1$att[other], r0$att[other])
  expect_identical(r1$catt, r0$catt)
  # no team names: no shift (the sims' distribution call)
  expect_identical(sr_regress(st, on, 2013)$att, r0$att)
  # the pass applies the same shift at its own rollover (k = 0, so the first
  # 2013 game doesn't move the ratings; the pass then re-centres on the
  # active teams, which removes this uncentred test ΔList's mean)
  k0 <- function(p) modifyList(p, list(k = 0))
  i1 <- which(f$season == 2013)[1]
  sp <- sr_process(st, f, i1, k0(on), teams)
  rp <- sr_regress(st, k0(on), 2013, teams)
  act <- rp$seen & rp$last >= 2012
  expect_equal(sp$att[act], rp$att[act] - mean(rp$att[act]), tolerance = 1e-12)
  expect_equal(sp$def[act], rp$def[act] - mean(rp$def[act]), tolerance = 1e-12)
  # predicted shot margin moves by beta x (ΔList_home - ΔList_away)
  g <- which(f$season == 2013 & (f$h == ia | f$a == ia) & !(f$h == is | f$a == is))[1]
  m0 <- sr_predict_moments(st, f, g, base, teams); m1 <- sr_predict_moments(st, f, g, on, teams)
  sgn <- if (f$h[g] == ia) 1 else -1
  expect_equal((m1$mh - m1$ma) - (m0$mh - m0$ma), sgn * 0.3 * 10 * f$len[g], tolerance = 1e-10)
})

test_that("ΔList lookup: the cached table by definition, missing teams not moved", {
  skip_if_not(file.exists(LS_PATH))
  ld <- read_cache(LS_PATH)
  p1 <- sr_list_resolve(modifyList(SR_PARAMS, list(list_adj = "best22", beta_list = 0.2)))
  p2 <- sr_list_resolve(modifyList(SR_PARAMS, list(list_adj = "change", beta_list = 0.2)))
  expect_equal(unname(p1$list_delta[paste(ld$season, ld$team, sep = "|")]), ld$dlist)
  expect_equal(unname(p2$list_delta[paste(ld$season, ld$team, sep = "|")]), ld$dchange)
  expect_null(sr_list_resolve(SR_PARAMS)$list_delta)
  expect_error(ls_column("other"))
  sh <- sr_list_shift(c(1, 2), c(3, 4), modifyList(p1, list(list_delta = c("2013|A" = 4))), 2013, c("A", "B"))
  expect_equal(sh$att, c(1.4, 2)); expect_equal(sh$def, c(3.4, 4))
})
