# Bits formula and other scoring rules.

test_that("bits match Squiggle's formula for wins, losses and draws", {
  # home win with p = 0.8: 1 + log2(0.8)
  expect_equal(squiggle_bits(0.8, 1), 1 + log2(0.8))
  # away win with p = 0.8 for home: tipped team lost, 1 + log2(1 - 0.8)
  expect_equal(squiggle_bits(0.8, 0), 1 + log2(0.2))
  # away win, tipped the away team (p_home = 0.3): correct, 1 + log2(0.7)
  expect_equal(squiggle_bits(0.3, 0), 1 + log2(0.7))
  # draw: 1 + 0.5 * log2(p (1 - p))
  expect_equal(squiggle_bits(0.557, 0.5), 1 + 0.5 * log2(0.557 * 0.443))
  # a 50/50 call scores zero whatever happens
  expect_equal(squiggle_bits(0.5, c(1, 0, 0.5)), c(0, 0, 0))
  # certainty: 1 bit when right
  expect_equal(squiggle_bits(1, 1), 1)
})

test_that("bits reproduce known Squiggle values", {
  # From api.squiggle.com.au, 2017 game 213 (draw), PlusSixOne gave 55.7%
  # (Squiggle shows the probability rounded, so allow 1e-4):
  expect_lt(abs(squiggle_bits(0.557, 0.5) - (-0.0095)), 1e-4)
  # 2026 round 5, Aggregate: Adelaide 80.12% and won -> 0.6802 bits
  expect_equal(round(squiggle_bits(0.8012, 1), 4), 0.6802)
  # 2026 round 5, Aggregate: tipped Melbourne at 75.88% (Essendon, at home,
  # 24.12%) and Essendon won -> -1.0517 bits
  expect_equal(round(squiggle_bits(0.2412, 1), 4), -1.0517)
})

test_that("bits are 1 - log loss in bits, so they rank models the same way", {
  p <- c(0.1, 0.35, 0.5, 0.62, 0.9)
  r <- c(0, 1, 0.5, 1, 0)
  expect_equal(squiggle_bits(p, r), 1 - log_loss(p, r) / log(2))
})

test_that("tips count draws as correct and tip the home team at p >= 0.5", {
  expect_equal(tip_correct(c(0.6, 0.6, 0.4, 0.4, 0.5, 0.7), c(1, 0, 0, 1, 1, 0.5)),
               c(1, 0, 1, 0, 1, 1))
  expect_true(is.na(tip_correct(0.6, NA)))
})

test_that("Brier and log loss behave", {
  expect_equal(brier(0.7, 1), 0.09)
  expect_equal(log_loss(0.5, 1), log(2))
  expect_true(is.finite(log_loss(0, 1)))  # clipped, not -Inf
})

test_that("score_games and summarise_scores compute MAE, bits and tips", {
  preds <- tibble::tibble(
    game_id = 1:3, prob_home = c(0.8, 0.4, 0.5), pred_margin = c(20, -5, 0),
    margin = c(10, 5, 0), result = c(1, 1, 0.5),
    home_points = c(80, 70, 60), away_points = c(70, 65, 60)
  )
  s <- summarise_scores(score_games(preds))
  expect_equal(s$games, 3)
  expect_equal(s$tips, 2)           # wrong on game 2, draw counts
  expect_equal(s$mae, mean(c(10, 10, 0)))
  expect_equal(s$bits, sum(squiggle_bits(preds$prob_home, preds$result)))
  expect_equal(s$bits_per_game, s$bits / 3)
})

test_that("calibration table bins the favourite's probability", {
  preds <- tibble::tibble(prob_home = c(0.55, 0.45, 0.85, 0.15),
                          result = c(1, 1, 1, 1), pred_margin = 0, margin = 1)
  cal <- calibration_table(score_games(preds))
  expect_equal(cal$games, c(2, 2))
  expect_equal(cal$fav_win_rate, c(0.5, 0.5))
})

test_that("score distribution checks give PIT and coverage", {
  set.seed(1)
  samp <- cbind(rnorm(4000, 90, 25), rnorm(4000, 80, 25))
  preds <- tibble::tibble(game_id = 1, home_points = 90, away_points = 80,
                          score_samples = list(samp))
  chk <- score_distribution_checks(preds)
  expect_equal(chk$pit_home, 0.5, tolerance = 0.03)
  cov <- coverage_table(chk)
  expect_true(all(cov$home == 1))   # the median is inside every interval
})
