# scripts/model_v2/eval/reproduce_v1.R
#
# Phase 0 exit check: does the harness reproduce v1's 2026 Squiggle record
# (PlusSixOne: 46.91 bits, 24.92 MAE over 216 games)?
#
# Three runs of the same v1 code:
#   1. walk-forward by round  (the clean Phase 0 baseline)
#   2. walk-forward by day    (closer to the live Thu-Mon reruns)
#   3. "as published" replay  (timing and venue names of the runs that were
#      actually published, rebuilt from
#      data_files/processed-data/AFLM_predictions_history_2026.csv, read-only)
#
# The replay uses, for each game, the last published run that still had it
# as a prediction. The run log keeps only the last run per round, so for a
# Thursday-night game the run that tipped it was overwritten after kick-off;
# the overwrite has the same information (the game itself isn't a result
# yet). That run's information set is every game of the season that had
# started before the run and wasn't in its fixture; its venue names are the
# fixture's.
#
# Run: Rscript scripts/model_v2/eval/reproduce_v1.R
# Writes data_files/model_v2/backtests/v1_*.parquet and v1_scorecard.md

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "v1_elo.R"))
source(here::here("scripts", "model_v2", "data", "squiggle.R"))

read_published_history <- function(year) {
  path <- here::here("data_files", "processed-data",
                     sprintf("AFLM_predictions_history_%d.csv", year))
  suppressWarnings(readr::read_csv(path, show_col_types = FALSE, guess_max = 1e5)) %>%
    mutate(Predicted_At = as.POSIXct(as.character(Predicted_At), tz = "UTC"),
           home_team = canonical_team(Home.Team),
           away_team = canonical_team(Away.Team))
}

# Join the published rows to our game ids (season + teams + round order is
# unique enough; date can move when a game is rescheduled).
published_predictions <- function(year, matches) {
  h  <- read_published_history(year) %>% filter(!is.na(Result))
  mm <- matches %>% filter(season == year) %>%
    select(game_id, home_team, away_team, date, start_utc)
  h %>%
    inner_join(mm, by = c("home_team", "away_team"), relationship = "many-to-many") %>%
    # a pairing can occur twice in a season: keep the nearest date
    group_by(Predicted_Round, home_team, away_team, Date) %>%
    slice_min(abs(as.numeric(date - as.Date(Date))), n = 1, with_ties = FALSE) %>%
    ungroup() %>%
    select(game_id, Predicted_Round, Predicted_At, venue_published = Venue,
           prob_published = Probability, margin_published = Prediction,
           start_utc)
}

published_steps <- function(year, matches) {
  pub <- published_predictions(year, matches)
  season_games <- matches %>% filter(season == year)

  # Which published run was live for each game at kick-off?
  run_for_game <- pub %>%
    group_by(game_id) %>%
    arrange(Predicted_At, .by_group = TRUE) %>%
    summarise(run = max(Predicted_Round), .groups = "drop")

  runs <- pub %>% distinct(Predicted_Round, Predicted_At)
  in_run <- pub %>% group_by(Predicted_Round) %>% summarise(ids = list(game_id))

  steps <- run_for_game %>%
    group_by(run) %>%
    summarise(game_ids = list(game_id), .groups = "drop") %>%
    left_join(runs, by = c("run" = "Predicted_Round")) %>%
    left_join(in_run, by = c("run" = "Predicted_Round")) %>%
    mutate(known_game_ids = map2(Predicted_At, ids, function(at, ids) {
      season_games %>% filter(start_utc < at, !game_id %in% ids) %>% pull(game_id)
    }))

  # Games no published run covers (Opening Round, some finals): one step per
  # game day, knowing every game that finished before that day's first game.
  missing <- setdiff(season_games$game_id, unlist(steps$game_ids))
  pre <- season_games %>% filter(game_id %in% missing)
  pre_steps <- pre %>%
    group_by(date) %>%
    summarise(game_ids = list(game_id), first_start = min(start_utc), .groups = "drop") %>%
    mutate(known_game_ids = map(first_start, function(at)
      season_games %>% filter(start_utc + 3 * 3600 < at) %>% pull(game_id)),
      run = -as.numeric(format(date, "%Y%m%d")), Predicted_At = first_start)

  bind_rows(steps %>% select(run, Predicted_At, game_ids, known_game_ids),
            pre_steps %>% select(run, Predicted_At, game_ids, known_game_ids)) %>%
    mutate(season = as.integer(year),
           cutoff_date = as.Date(Predicted_At),
           step = if_else(run >= 0, paste0("published run ", run),
                          paste0("unpublished ", -run))) %>%
    arrange(Predicted_At)
}

# Venue names the live fixture used, per game, at each run. Games not in any
# run get the sponsor name the fixture used for their (clean) venue that year.
published_venue_lookup <- function(year, matches) {
  pub <- published_predictions(year, matches)
  clean <- matches %>% filter(season == year) %>% select(game_id, venue)
  name_map <- pub %>% left_join(clean, by = "game_id") %>%
    count(venue, venue_published) %>%
    group_by(venue) %>% slice_max(n, n = 1, with_ties = FALSE) %>% ungroup() %>%
    select(venue, venue_published)

  function(context) {
    at <- context$cutoff_date
    latest <- pub %>%
      filter(as.Date(Predicted_At) <= at) %>%
      group_by(game_id) %>% slice_max(Predicted_At, n = 1, with_ties = FALSE) %>%
      ungroup() %>% select(game_id, venue = venue_published)
    context$upcoming %>%
      select(game_id, venue_clean = venue) %>%
      left_join(latest, by = "game_id") %>%
      left_join(name_map, by = c("venue_clean" = "venue")) %>%
      transmute(game_id, venue = coalesce(venue, venue_published, venue_clean))
  }
}

run_v1_reproduction <- function(year = 2026, write = TRUE) {
  matches <- read_cache(v2_data_dir("matches.parquet"))
  tips <- load_squiggle()$tips

  runs <- list(
    `by round` = walk_forward(v1_elo_model(), matches, seasons = year,
                              mode = "round", verbose = FALSE),
    `by day` = walk_forward(v1_elo_model(), matches, seasons = year,
                            mode = "day", verbose = FALSE),
    `as published` = walk_forward(
      v1_elo_model(venue_at_prediction = published_venue_lookup(year, matches),
                   name = "v1 Elo (as published)"),
      matches, steps = published_steps(year, matches), verbose = FALSE)
  )

  sq <- tips %>% filter(year == !!year, source == "PlusSixOne")
  summary <- imap_dfr(runs, function(s, nm) {
    c <- compare_with_squiggle(s, tips)
    tibble(run = nm, games = nrow(c), bits = sum(c$bits), mae = mean(c$abs_err),
           tips = sum(c$correct),
           prob_exact = sum(abs(c$prob_diff) < 5e-4),
           margin_exact = sum(abs(c$margin_diff) < 0.051),
           max_prob_diff = max(abs(c$prob_diff)))
  }) %>%
    bind_rows(tibble(run = "Squiggle record", games = nrow(sq), bits = sum(sq$bits),
                     mae = mean(sq$err), tips = sum(sq$correct)))

  if (write) {
    dir.create(v2_data_dir("backtests"), showWarnings = FALSE)
    iwalk(runs, function(s, nm)
      write_cache(s, v2_data_dir("backtests",
                                 sprintf("v1_%d_%s.parquet", year, gsub(" ", "_", nm)))))
  }
  list(summary = summary, runs = runs)
}

if (sys.nframe() == 0) {
  r <- run_v1_reproduction()
  print(r$summary, width = 200)
  c <- compare_with_squiggle(r$runs$`as published`, load_squiggle()$tips)
  print(c %>% filter(abs(prob_diff) >= 5e-4 | abs(margin_diff) > 0.051) %>%
          select(step, round_number, home_team, away_team, prob_home, sqg_prob,
                 pred_margin, sqg_margin), n = 50, width = 200)
}
