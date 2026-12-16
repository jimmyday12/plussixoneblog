# scripts/model_v2/eval/harness.R
#
# Walk-forward backtest harness.
#
# ── Model interface ──────────────────────────────────────────────────────────
# A model is a list made by new_model():
#   name     a short label for scorecards
#   predict  function(history, fixtures, context) returning a tibble with one
#            row per fixture:
#              game_id          (required)
#              prob_home        P(home win), draws counted half (required)
#              pred_margin      predicted home margin (required)
#              pred_home_score, pred_away_score   (optional) predicted means
#              score_samples    (optional) list-column of n x 2 matrices of
#                               simulated (home, away) scores
#   history  every completed game before the cut-off (all columns of
#            matches.parquet), oldest first, all the way back to 1897.
#   fixtures the games to predict, with every result column removed, so a
#            model can't peek.
#   context  list(season, step, mode, cutoff_date, upcoming), where upcoming
#            is the rest of the season's fixture (no results) at the cut-off
#
# ── Steps ────────────────────────────────────────────────────────────────────
# mode = "round": one step per (season, round). The history is every game
#   that was played before the round's first game. A game from an earlier
#   round that was postponed past this round's start is not in the history.
# mode = "day": one step per game day. The history is every game played on an
#   earlier day. This is closer to how the live workflow behaves: it reruns
#   Thursday to Monday, so later games in a round see earlier results.

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "eval", "metrics.R"))

RESULT_COLS <- c("home_goals", "home_behinds", "home_points", "away_goals",
                 "away_behinds", "away_points", "margin", "result")

new_model <- function(name, predict) {
  stopifnot(is.character(name), is.function(predict))
  structure(list(name = name, predict = predict), class = "p61_model")
}

# Build the list of steps for the test seasons.
make_steps <- function(matches, seasons, mode = c("round", "day")) {
  mode <- match.arg(mode)
  test <- matches %>% filter(season %in% seasons)
  if (mode == "round") {
    test %>%
      group_by(season, round_key, round_index, round_number) %>%
      summarise(cutoff_date = min(date), game_ids = list(game_id), .groups = "drop") %>%
      arrange(round_key) %>%
      mutate(step = paste0(season, "-R", round_number))
  } else {
    test %>%
      group_by(season, date) %>%
      summarise(cutoff_date = min(date), game_ids = list(game_id),
                round_key = min(round_key), .groups = "drop") %>%
      arrange(date) %>%
      mutate(step = as.character(date))
  }
}

check_predictions <- function(pred, fixtures, model_name, step) {
  need <- c("game_id", "prob_home", "pred_margin")
  miss <- setdiff(need, names(pred))
  if (length(miss)) stop(model_name, " at ", step, ": missing columns ", paste(miss, collapse = ", "))
  if (!setequal(pred$game_id, fixtures$game_id))
    stop(model_name, " at ", step, ": predictions don't match the fixtures")
  if (any(is.na(pred$prob_home) | pred$prob_home < 0 | pred$prob_home > 1))
    stop(model_name, " at ", step, ": prob_home must be in [0, 1]")
  invisible(TRUE)
}

# Run a model walk-forward. Returns one row per test game with predictions,
# actual results and per-game scores.
#
# `steps` can be supplied instead of `mode` to replay a specific timetable
# (see reproduce_v1.R). It needs columns step, season, cutoff_date and
# game_ids (list), and optionally known_game_ids (list): if given, the
# history is every game from earlier seasons plus exactly those games.
walk_forward <- function(model, matches, seasons = 2012:2026,
                         mode = c("round", "day"), steps = NULL,
                         verbose = TRUE) {
  mode <- if (is.null(steps)) match.arg(mode) else "custom"
  stopifnot(inherits(model, "p61_model"))
  matches <- matches %>% arrange(date, game_id)
  if (is.null(steps)) steps <- make_steps(matches, seasons, mode)
  completed <- matches %>% filter(!is.na(result))

  if (verbose) cli::cli_progress_bar(paste("Backtest", model$name), total = nrow(steps))
  preds <- vector("list", nrow(steps))
  for (i in seq_len(nrow(steps))) {
    st <- steps[i, ]
    history <- if ("known_game_ids" %in% names(st)) {
      completed %>% filter(season < st$season | game_id %in% st$known_game_ids[[1]])
    } else {
      completed %>% filter(date < st$cutoff_date)
    }
    fixtures <- matches %>% filter(game_id %in% st$game_ids[[1]]) %>%
      select(-any_of(RESULT_COLS))
    # The rest of the season's schedule as known at the cut-off (no results).
    upcoming <- matches %>%
      filter(season == st$season, !game_id %in% history$game_id) %>%
      select(-any_of(RESULT_COLS))
    ctx <- list(season = st$season, step = st$step, mode = mode,
                cutoff_date = st$cutoff_date, upcoming = upcoming)
    p <- model$predict(history, fixtures, ctx)
    check_predictions(p, fixtures, model$name, st$step)
    preds[[i]] <- p %>% mutate(step = st$step)
    if (verbose) cli::cli_progress_update()
  }
  if (verbose) cli::cli_progress_done()

  bind_rows(preds) %>%
    left_join(matches %>% select(game_id, squiggle_game_id, season, round_number,
                                 round_label, is_final, date, venue, home_team,
                                 away_team, home_points, away_points, margin, result),
              by = "game_id") %>%
    mutate(model = model$name, mode = mode) %>%
    score_games()
}

# ── Scorecard ────────────────────────────────────────────────────────────────

scorecard <- function(scored, seasons = 2012:2026, recent = 2021:2026,
                      exclude_finals = FALSE) {
  s <- scored %>% filter(season %in% seasons)
  if (exclude_finals) s <- s %>% filter(!is_final)
  by_model <- function(d, ...) d %>% group_by(model, ...) %>%
    group_modify(~ summarise_scores(.x)) %>% ungroup()

  dist <- if ("score_samples" %in% names(s)) score_distribution_checks(s) else NULL

  list(
    by_season   = by_model(s, season),
    overall     = by_model(s) %>% mutate(view = paste0(min(seasons), "-", max(seasons))),
    recent      = by_model(s %>% filter(season %in% recent)) %>%
                    mutate(view = paste0(min(recent), "-", max(recent))),
    calibration = s %>% group_by(model) %>% group_modify(~ calibration_table(.x)) %>% ungroup(),
    calibration_recent = s %>% filter(season %in% recent) %>% group_by(model) %>%
                    group_modify(~ calibration_table(.x)) %>% ungroup(),
    coverage    = coverage_table(dist)
  )
}

# ── Squiggle reference lines ─────────────────────────────────────────────────
# Squiggle's own record for selected sources, plus the top `top_n` models by
# bits each season. Benchmarks only: never a model input.
squiggle_reference <- function(tips, seasons = 2017:2026,
                               sources = c("PlusSixOne", "Aggregate", "Punters"),
                               top_n = 3) {
  lb <- tips %>%
    filter(year %in% seasons, !is.na(correct)) %>%
    group_by(season = year, source) %>%
    summarise(games = n(), tips = sum(correct), bits = sum(bits),
              mae = mean(err), .groups = "drop") %>%
    group_by(season) %>%
    mutate(rank_bits = min_rank(desc(bits)), rank_mae = min_rank(mae)) %>%
    ungroup()
  lb %>% filter(source %in% sources | rank_bits <= top_n) %>%
    arrange(season, rank_bits)
}

# Game-by-game comparison of our predictions with one Squiggle source.
compare_with_squiggle <- function(scored, tips, source = "PlusSixOne") {
  sq <- tips %>%
    filter(.data$source == !!source) %>%
    transmute(squiggle_game_id = as.integer(gameid),
              sqg_prob = hconfidence / 100, sqg_margin = hmargin,
              sqg_bits = bits, sqg_abs_err = err, sqg_correct = correct)
  scored %>%
    inner_join(sq, by = "squiggle_game_id") %>%
    mutate(prob_diff = prob_home - sqg_prob, margin_diff = pred_margin - sqg_margin)
}
