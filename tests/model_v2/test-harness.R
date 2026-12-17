# Walk-forward harness: no leakage, correct steps, interface checks.

# A tiny synthetic league: 4 teams, 2 seasons, 3 rounds of 2 games.
toy_matches <- function(seasons = 2020:2021) {
  teams <- c("A", "B", "C", "D")
  grid <- tidyr::expand_grid(season = seasons, round_number = 1:3, slot = 1:2)
  set.seed(42)
  grid %>%
    mutate(
      game_id = row_number(),
      date = as.Date(paste0(season, "-04-01")) + (round_number - 1) * 7 + (slot - 1),
      home_team = if_else(slot == 1, teams[1 + (round_number %% 4)], teams[1 + ((round_number + 2) %% 4)]),
      away_team = if_else(slot == 1, teams[1 + ((round_number + 1) %% 4)], teams[1 + ((round_number + 3) %% 4)]),
      home_points = as.integer(60 + 10 * slot + round_number + 7 * (season %% 3) - 3 * (round_number == 2)),
      away_points = as.integer(70 - 2 * round_number),
      home_goals = home_points %/% 7L, home_behinds = home_points - 6L * (home_points %/% 7L),
      away_goals = away_points %/% 7L, away_behinds = away_points - 6L * (away_points %/% 7L),
      margin = home_points - away_points,
      result = case_when(margin > 0 ~ 1, margin < 0 ~ 0, TRUE ~ 0.5),
      round_index = round_number, round_key = season * 100L + round_index,
      round_label = paste("Round", round_number), is_final = FALSE,
      venue = "Ground", squiggle_game_id = NA_integer_
    ) %>%
    select(-slot)
}

# A model that records what it was shown.
spy_model <- function(log) {
  new_model("spy", function(history, fixtures, context) {
    log$calls[[length(log$calls) + 1]] <- list(
      history_ids = history$game_id, fixture_ids = fixtures$game_id,
      fixture_cols = names(fixtures), cutoff = context$cutoff_date,
      max_history_date = suppressWarnings(max(history$date)),
      upcoming_ids = context$upcoming$game_id)
    tibble::tibble(game_id = fixtures$game_id, prob_home = 0.6, pred_margin = 5)
  })
}

test_that("round mode makes one step per round and never shows the future", {
  m <- toy_matches()
  log <- new.env(); log$calls <- list()
  out <- walk_forward(spy_model(log), m, seasons = 2021, mode = "round", verbose = FALSE)

  expect_equal(length(log$calls), 3)
  expect_equal(nrow(out), 6)
  for (cl in log$calls) {
    # every history game is strictly before the round's first game
    expect_true(all(m$date[m$game_id %in% cl$history_ids] < cl$cutoff))
    # results are hidden from the fixtures
    expect_false(any(RESULT_COLS %in% cl$fixture_cols))
    # the history includes earlier seasons
    expect_true(all(m$game_id[m$season == 2020] %in% cl$history_ids))
    # upcoming covers this round and the rest of the season, nothing played
    expect_true(all(cl$fixture_ids %in% cl$upcoming_ids))
    expect_false(any(cl$upcoming_ids %in% cl$history_ids))
  }
  # history grows by exactly one round (2 games) per step
  expect_equal(map_int(log$calls, ~ length(.x$history_ids)), c(6L, 8L, 10L))
})

test_that("day mode steps by game day", {
  m <- toy_matches()
  log <- new.env(); log$calls <- list()
  walk_forward(spy_model(log), m, seasons = 2021, mode = "day", verbose = FALSE)
  expect_equal(length(log$calls), 6)
  # the second game of a round sees the first game of the same round
  expect_true(m$game_id[m$season == 2021 & m$round_number == 1][1] %in%
                log$calls[[2]]$history_ids)
})

test_that("custom steps use exactly the known games", {
  m <- toy_matches()
  steps <- tibble::tibble(step = "s1", season = 2021L, cutoff_date = as.Date("2021-04-20"),
                          game_ids = list(c(11L, 12L)), known_game_ids = list(7L))
  log <- new.env(); log$calls <- list()
  walk_forward(spy_model(log), m, steps = steps, verbose = FALSE)
  h <- log$calls[[1]]$history_ids
  expect_setequal(h, c(1:6, 7L))
})

test_that("output is scored and joined to results", {
  m <- toy_matches()
  out <- walk_forward(spy_model(new.env()), m, seasons = 2021, verbose = FALSE)
  expect_true(all(c("bits", "abs_err", "correct", "log_loss", "brier",
                    "margin", "model", "season") %in% names(out)))
  expect_equal(out$bits, squiggle_bits(0.6, out$result))
  expect_equal(out$abs_err, abs(5 - out$margin))
})

test_that("bad model output is rejected", {
  m <- toy_matches()
  bad_prob <- new_model("bad", function(h, f, c)
    tibble::tibble(game_id = f$game_id, prob_home = 1.2, pred_margin = 0))
  expect_error(walk_forward(bad_prob, m, seasons = 2021, verbose = FALSE), "prob_home")
  missing_game <- new_model("bad2", function(h, f, c)
    tibble::tibble(game_id = f$game_id[-1], prob_home = 0.5, pred_margin = 0))
  expect_error(walk_forward(missing_game, m, seasons = 2021, verbose = FALSE), "don't match")
  no_margin <- new_model("bad3", function(h, f, c)
    tibble::tibble(game_id = f$game_id, prob_home = 0.5))
  expect_error(walk_forward(no_margin, m, seasons = 2021, verbose = FALSE), "pred_margin")
})

test_that("scorecard gives season, overall and recent views", {
  m <- toy_matches()
  out <- walk_forward(spy_model(new.env()), m, seasons = 2020:2021, verbose = FALSE)
  sc <- scorecard(out, seasons = 2020:2021, recent = 2021)
  expect_equal(nrow(sc$by_season), 2)
  expect_equal(sc$overall$games, 12)
  expect_equal(sc$recent$games, 6)
  expect_equal(sc$overall$bits, sum(out$bits))
})

test_that("v1 Elo wrapper reproduces the live run_new_elo probabilities", {
  m <- toy_matches(2016:2021) %>%
    mutate(home_venue_exp_v1 = 10L, away_venue_exp_v1 = 2L, is_final_v1 = FALSE)
  out <- walk_forward(v1_elo_model(), m, seasons = 2021, mode = "day", verbose = FALSE)
  # In day mode v1 sees every earlier game, so its probability must equal the
  # live code's sequential pre-game probability (rounded to 3 dp), except on
  # the season's first day, where the live code hasn't applied the
  # off-season regression yet.
  env <- v1_env()
  live <- env$run_new_elo(to_v1_frame(m), V1_PARAMS)$results
  first_day <- min(m$date[m$season == 2021])
  chk <- out %>% filter(date > first_day) %>%
    left_join(live %>% select(game_id = Game, live_p = Probability), by = "game_id")
  expect_equal(chk$prob_home, round(chk$live_p, 3))
})

test_that("Squiggle comparison joins on Squiggle game ids", {
  scored <- tibble::tibble(squiggle_game_id = c(1L, 2L), prob_home = c(0.6, 0.3),
                           pred_margin = c(5, -10))
  tips <- tibble::tibble(source = "PlusSixOne", gameid = c(1, 2, 3),
                         hconfidence = c(60, 35, 50), hmargin = c(5, -8, 0),
                         bits = 0, err = 0, correct = 1)
  c <- compare_with_squiggle(scored, tips)
  expect_equal(nrow(c), 2)
  expect_equal(c$prob_diff, c(0, -0.05))
  expect_equal(c$margin_diff, c(0, -2))
})
