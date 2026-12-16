# scripts/model_v2/eval/models/v1_elo.R
#
# The live v1 model wrapped in the harness interface.
#
# Uses the live code as-is: run_new_elo(), predict_with_ratings(),
# fit_margin_calibration() and calibrate_margin() from
# scripts/weekly_data_process/new_elo_model.R (sourced into a private
# environment; nothing in the live folder is modified), with the parameters
# set in weekly_data_process.R.
#
# Predictions follow weekly_data_process.R:
#   Probability = round(predict_with_ratings(...), 3)
#   Prediction  = round(calibrate_margin(Probability, margin_cal), 1)
# where the Elo run and the margin calibration both use every completed game
# before the cut-off.
#
# regress_preseason: the live pipeline only applies the off-season carry-over
#   when it processes the first *completed* game of a new season. Predictions
#   made before any game of the season has been played (Opening Round / Round
#   1) therefore use last season's ratings without regression to the mean.
#   FALSE reproduces that (the default, to match what was published);
#   TRUE applies the regression first, which is what the model intends.
#
# venue_at_prediction: NULL (default) uses the venue-experience counts
#   stored in AFLM.rds, which the live pipeline recomputes every run from
#   cleaned venue names, i.e. what v1 "should" see. To replay what was
#   actually published, pass function(context) returning tibble(game_id,
#   venue) with the venue names the live fixture had for the upcoming games
#   at that time. Venue experience for the fixtures is then recomputed the
#   way 2-elo_prep.R does it: the share of each team's last 100 games
#   (results + upcoming fixture, in game order) played at that venue name.
#   This matters because AFL.com.au sponsor names that venue_fix() doesn't
#   know ("ENGIE Stadium", "People First Stadium", ...) don't match the
#   AFL Tables names in the results until the game has been played.

V1_PARAMS <- list(
  v             = 5.980,
  base_k        = 6.730,
  carryOver     = 0.619,
  finals_k_mult = 0.354,
  B             = 0.040
)

v1_env <- function() {
  env <- new.env(parent = globalenv())
  sys.source(here::here("scripts", "weekly_data_process", "new_elo_model.R"),
             envir = env)
  env
}

# matches.parquet columns -> the column names new_elo_model.R expects.
to_v1_frame <- function(d) {
  d %>%
    transmute(Game = game_id, Date = date, Season = season,
              Home.Team = home_team, Away.Team = away_team,
              Home.Venue.Exp = home_venue_exp_v1,
              Away.Venue.Exp = away_venue_exp_v1,
              Home.Points = if ("home_points" %in% names(d)) home_points else NA_integer_,
              Away.Points = if ("away_points" %in% names(d)) away_points else NA_integer_,
              Round.Type = if_else(is_final_v1, "Finals", "Regular"))
}

# Venue experience as 2-elo_prep.R computes it, for the games in `targets`:
# count of the team's last `n` games (inclusive) at the same venue name.
live_venue_experience <- function(schedule, targets, n = 100) {
  long <- bind_rows(
    schedule %>% transmute(game_id, team = home_team, venue, side = "home"),
    schedule %>% transmute(game_id, team = away_team, venue, side = "away")
  ) %>% arrange(team, game_id)
  long <- long %>%
    group_by(team) %>%
    mutate(exp = purrr::map_int(seq_along(venue), function(i) {
      w <- venue[max(1, i - n + 1):i]
      sum(w == venue[i])
    })) %>%
    ungroup() %>%
    filter(game_id %in% targets)
  long %>%
    select(game_id, side, exp) %>%
    tidyr::pivot_wider(names_from = side, values_from = exp,
                       names_glue = "{side}_venue_exp_v1")
}

v1_elo_model <- function(params = V1_PARAMS, regress_preseason = FALSE,
                         venue_at_prediction = NULL,
                         name = if (regress_preseason) "v1 Elo (preseason fix)" else "v1 Elo") {
  env <- v1_env()

  # Cache the Elo run by the history it was fitted on: in "day" mode many
  # steps share a history size, and the run is the slow part.
  cache <- new.env()

  fit <- function(history) {
    key <- paste(nrow(history), max(history$game_id))
    if (!is.null(cache[[key]])) return(cache[[key]])
    elo <- env$run_new_elo(to_v1_frame(history), params, use_margin = FALSE)
    cal <- env$fit_margin_calibration(elo$results)
    res <- list(ratings = elo$final_ratings, cal = cal,
                last_season = max(history$season))
    rm(list = ls(cache), envir = cache)  # keep only the latest fit
    cache[[key]] <- res
    res
  }

  new_model(name, function(history, fixtures, context) {
    f <- fit(history)
    ratings <- f$ratings
    if (regress_preseason && context$season > f$last_season) {
      ratings <- 1500 + (ratings - 1500) * params$carryOver
    }
    if (!is.null(venue_at_prediction)) {
      names_now <- venue_at_prediction(context)
      upcoming  <- context$upcoming %>%
        left_join(names_now %>% rename(venue_pred = venue), by = "game_id") %>%
        mutate(venue = coalesce(venue_pred, venue)) %>%
        select(-venue_pred)
      # Only the last 100 games per team matter: trim the history first.
      sched <- bind_rows(
        history %>% filter(season >= context$season - 6) %>%
          select(game_id, home_team, away_team, venue),
        upcoming %>% select(game_id, home_team, away_team, venue))
      ve <- live_venue_experience(sched, fixtures$game_id)
      fixtures <- fixtures %>%
        select(-home_venue_exp_v1, -away_venue_exp_v1) %>%
        left_join(ve, by = "game_id")
    }
    # unname(): for an expansion team's first game (GWS 2012) the team isn't
    # in the ratings yet, predict_with_ratings() fills in 1500 but leaves an
    # NA name, which predict.lm() rejects.
    prob <- round(unname(env$predict_with_ratings(params, to_v1_frame(fixtures), ratings)), 3)
    tibble(game_id = fixtures$game_id,
           prob_home = prob,
           pred_margin = round(env$calibrate_margin(prob, f$cal), 1))
  })
}
