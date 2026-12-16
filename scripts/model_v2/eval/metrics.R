# scripts/model_v2/eval/metrics.R
#
# Per-game scoring rules and the scorecard.
#
# Squiggle definitions (checked against api.squiggle.com.au tips, to 5e-5):
#   bits, with p = probability given to the home team, result = 1/0/0.5:
#     home win:  1 + log2(p)
#     away win:  1 + log2(1 - p)
#     draw:      1 + 0.5 * log2(p * (1 - p))
#   This equals "correct: 1 + log2(p_tip), incorrect: 1 + log2(1 - p_tip)".
#   tips: a draw counts as a correct tip for everyone (Squiggle convention).
#   MAE:  |predicted home margin - actual home margin|.

squiggle_bits <- function(p, result) {
  p <- pmin(pmax(p, 1e-12), 1 - 1e-12)
  dplyr::case_when(
    result == 1   ~ 1 + log2(p),
    result == 0   ~ 1 + log2(1 - p),
    result == 0.5 ~ 1 + 0.5 * log2(p * (1 - p)),
    TRUE ~ NA_real_
  )
}

# Tip correct: home tipped when p >= 0.5 (v1 never outputs exactly 0.5 after
# rounding often enough to matter); draws count as correct.
tip_correct <- function(p, result) {
  dplyr::case_when(
    is.na(result) ~ NA_real_,
    result == 0.5 ~ 1,
    (p >= 0.5) == (result == 1) ~ 1,
    TRUE ~ 0
  )
}

# Log loss in nats; a draw scores as half a win and half a loss, the same
# treatment as bits (so maximising bits == minimising log loss).
log_loss <- function(p, result) {
  p <- pmin(pmax(p, 1e-12), 1 - 1e-12)
  -(result * log(p) + (1 - result) * log(1 - p))
}

brier <- function(p, result) (p - result)^2

# Add per-game scores to a predictions table that has prob_home, pred_margin
# and the actual result columns (margin, result, home_points, away_points).
score_games <- function(preds) {
  out <- preds %>%
    mutate(
      bits     = squiggle_bits(prob_home, result),
      correct  = tip_correct(prob_home, result),
      log_loss = log_loss(prob_home, result),
      brier    = brier(prob_home, result),
      abs_err  = abs(pred_margin - margin),
      sq_err   = (pred_margin - margin)^2
    )
  if (all(c("pred_home_score", "pred_away_score") %in% names(out))) {
    out <- out %>%
      mutate(home_score_err = pred_home_score - home_points,
             away_score_err = pred_away_score - away_points)
  }
  out
}

# Score-distribution checks from samples. `score_samples` is a list-column
# of n x 2 matrices (columns: home, away). Returns PIT values and whether
# the actual home score, away score and margin fall inside central intervals.
score_distribution_checks <- function(preds, levels = c(0.5, 0.8, 0.95)) {
  if (!"score_samples" %in% names(preds)) return(NULL)
  purrr::pmap_dfr(
    list(preds$game_id, preds$score_samples, preds$home_points,
         preds$away_points),
    function(id, s, hp, ap) {
      if (is.null(s) || is.na(hp)) return(NULL)
      mar <- s[, 1] - s[, 2]
      cover <- purrr::map_dfr(levels, function(l) {
        a <- (1 - l) / 2
        q <- function(x) stats::quantile(x, c(a, 1 - a), names = FALSE)
        tibble::tibble(level = l,
                       home  = dplyr::between(hp, q(s[, 1])[1], q(s[, 1])[2]),
                       away  = dplyr::between(ap, q(s[, 2])[1], q(s[, 2])[2]),
                       margin = dplyr::between(hp - ap, q(mar)[1], q(mar)[2]))
      })
      tibble::tibble(game_id = id,
                     pit_home = mean(s[, 1] < hp) + 0.5 * mean(s[, 1] == hp),
                     pit_away = mean(s[, 2] < ap) + 0.5 * mean(s[, 2] == ap),
                     pit_margin = mean(mar < hp - ap) + 0.5 * mean(mar == hp - ap),
                     cover = list(cover))
    })
}

# Summary metrics for a set of scored games.
summarise_scores <- function(scored) {
  out <- scored %>%
    filter(!is.na(result)) %>%
    summarise(
      games    = n(),
      tips     = sum(correct),
      tip_rate = mean(correct),
      bits     = sum(bits),
      bits_per_game = mean(bits),
      mae      = mean(abs_err),
      rmse_margin = sqrt(mean(sq_err)),
      log_loss = mean(log_loss),
      brier    = mean(brier),
      .groups = "drop"
    )
  if ("home_score_err" %in% names(scored)) {
    sc <- scored %>% filter(!is.na(result), !is.na(home_score_err)) %>%
      summarise(score_rmse = sqrt(mean(c(home_score_err, away_score_err)^2)),
                .groups = "drop")
    out <- bind_cols(out, sc)
  }
  out
}

# Calibration of the favourite: bins of the favourite's probability against
# how often the favourite won (draws count half).
calibration_table <- function(scored, breaks = c(0.5, 0.6, 0.7, 0.8, 0.9, 1.0)) {
  scored %>%
    filter(!is.na(result)) %>%
    mutate(fav_p   = pmax(prob_home, 1 - prob_home),
           fav_won = if_else(prob_home >= 0.5, result, 1 - result),
           bin     = cut(fav_p, breaks, include.lowest = TRUE, right = FALSE)) %>%
    group_by(bin) %>%
    summarise(games = n(), mean_prob = mean(fav_p), fav_win_rate = mean(fav_won),
              gap = fav_win_rate - mean_prob, .groups = "drop")
}

# Coverage summary from score_distribution_checks().
coverage_table <- function(checks) {
  if (is.null(checks) || nrow(checks) == 0) return(NULL)
  checks %>%
    select(game_id, cover) %>%
    tidyr::unnest(cover) %>%
    group_by(level) %>%
    summarise(games = n(), home = mean(home), away = mean(away),
              margin = mean(margin), .groups = "drop")
}
