# scripts/model_v2/data/matches.R
#
# Clean match table and per-team-game schedule features.
#
# Source: data_files/raw-data/AFLM.rds (written by the live pipeline; read
# only). Squiggle's game list (cached by squiggle.R) is used to patch rounds
# and finals flags for 2000+ and to add kick-off times. Known issues fixed:
#   - the two 2026 Wildcard Finals have Round.Number NA and are flagged
#     "Regular" in AFLM.rds; Squiggle has them as round 25, a final;
#   - AFLM.rds numbers finals rounds after the last H&A round, but merges the
#     Wildcard week, so 2026 finals are 25-28 there and 25-29 in Squiggle.
#     `round_number` follows Squiggle for 2000+; the v1 number is kept as
#     `round_number_v1`.
#   - three Grand Finals (2002, 2006, 2015) have home/away swapped relative
#     to Squiggle. Kept as AFLM.rds has them (v1 ratings were computed that
#     way); `squiggle_swapped` flags them for joins.
#
# Outputs:
#   data_files/model_v2/matches.parquet     one row per game
#   data_files/model_v2/team_games.parquet  one row per team per game, with
#                                           travel km, time zones crossed,
#                                           days' rest

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "data", "venues.R"))

load_aflm_results <- function(path = here::here("data_files", "raw-data", "AFLM.rds")) {
  readr::read_rds(path)$results
}

load_squiggle_games_cache <- function() {
  files <- list.files(v2_raw_dir(), "^squiggle_games_\\d{4}\\.parquet$", full.names = TRUE)
  if (length(files) == 0) return(NULL)
  map_dfr(files, read_cache)
}

build_matches <- function(results = load_aflm_results(),
                          sq_games = load_squiggle_games_cache()) {

  m <- results %>%
    transmute(
      game_id       = as.integer(Game),
      season        = as.integer(Season),
      date          = as.Date(Date),
      round_number_v1 = Round.Number,
      round_type_v1 = Round.Type,
      venue         = Venue,
      home_team     = canonical_team(Home.Team),
      away_team     = canonical_team(Away.Team),
      home_goals    = as.integer(Home.Goals),
      home_behinds  = as.integer(Home.Behinds),
      home_points   = as.integer(Home.Points),
      away_goals    = as.integer(Away.Goals),
      away_behinds  = as.integer(Away.Behinds),
      away_points   = as.integer(Away.Points),
      # v1 features, kept so v1 can be reproduced exactly
      home_venue_exp_v1 = Home.Venue.Exp,
      away_venue_exp_v1 = Away.Venue.Exp
    )

  if (!is.null(sq_games)) {
    sq <- sq_games %>%
      filter(!is.na(hteam), !is.na(ateam)) %>%
      transmute(season = as.integer(year),
                date = as.Date(substr(date, 1, 10)),
                t1 = canonical_team(hteam), t2 = canonical_team(ateam),
                squiggle_game_id = as.integer(id),
                sq_round = round, sq_roundname = roundname,
                sq_is_final = is_final, sq_is_gf = is_grand_final,
                start_utc = as.POSIXct(as.numeric(unixtime), origin = "1970-01-01", tz = "UTC"),
                local_time = localtime)
    # join regardless of home/away order, then record if it was swapped
    sq_both <- bind_rows(
      sq %>% rename(home_team = t1, away_team = t2) %>% mutate(squiggle_swapped = FALSE),
      sq %>% rename(home_team = t2, away_team = t1) %>% mutate(squiggle_swapped = TRUE)
    )
    m <- m %>%
      left_join(sq_both, by = c("season", "date", "home_team", "away_team"))
  } else {
    m <- m %>% mutate(squiggle_game_id = NA_integer_, sq_round = NA_real_,
                      sq_roundname = NA_character_, sq_is_final = NA_real_,
                      sq_is_gf = NA_real_, start_utc = as.POSIXct(NA),
                      local_time = NA_character_, squiggle_swapped = NA)
  }

  m <- m %>%
    mutate(
      round_number = as.integer(coalesce(sq_round, round_number_v1)),
      is_final = case_when(!is.na(sq_is_final) ~ sq_is_final > 0,
                           TRUE ~ round_type_v1 == "Finals"),
      is_grand_final = coalesce(sq_is_gf == 1, FALSE),
      round_label = coalesce(sq_roundname,
                             if_else(is_final, paste("Finals round", round_number),
                                     paste("Round", round_number))),
      is_final_v1 = coalesce(round_type_v1 == "Finals", FALSE),
      goals_home_check = 6L * home_goals + home_behinds == home_points,
      margin = home_points - away_points,
      result = case_when(margin > 0 ~ 1, margin < 0 ~ 0, margin == 0 ~ 0.5)
    )

  # Grand finals before 2000 aren't flagged by Squiggle: last finals game.
  m <- m %>%
    group_by(season) %>%
    mutate(is_grand_final = is_grand_final |
             (is.na(sq_is_gf) & is_final & date == max(date[is_final], as.Date(-Inf)))) %>%
    ungroup()

  # A sequential round index per season (0-based rounds stay ordered),
  # and a global ordering key "season-round" for walk-forward.
  m <- m %>%
    arrange(season, round_number, date, game_id) %>%
    group_by(season) %>%
    mutate(round_index = dense_rank(round_number)) %>%
    ungroup() %>%
    mutate(round_key = season * 100L + round_index) %>%
    select(game_id, squiggle_game_id, season, round_number, round_index,
           round_key, round_label, is_final, is_grand_final, date, start_utc,
           local_time, venue, home_team, away_team,
           home_goals, home_behinds, home_points,
           away_goals, away_behinds, away_points, margin, result,
           home_venue_exp_v1, away_venue_exp_v1,
           round_number_v1, is_final_v1, squiggle_swapped, goals_home_check)

  m
}

# One row per team per game, with schedule features:
#   travel_km      great-circle km from the team's home base to the venue
#   tz_crossed     |venue UTC offset - home-base UTC offset| on game day (hours)
#   km_since_prev  km between this venue and the previous game's venue
#   days_rest      days since the team's previous game (NA for a season's
#                  first game; across seasons is not "rest")
#   interstate     venue state differs from home-base state
build_team_games <- function(matches, venues = venue_table(),
                             bases = team_base_table()) {
  long <- bind_rows(
    matches %>% transmute(game_id, season, date, round_index, round_key, is_final,
                          venue, team = home_team, opponent = away_team,
                          is_home = TRUE, points_for = home_points,
                          points_against = away_points),
    matches %>% transmute(game_id, season, date, round_index, round_key, is_final,
                          venue, team = away_team, opponent = home_team,
                          is_home = FALSE, points_for = away_points,
                          points_against = home_points)
  )

  base_lookup <- long %>%
    distinct(team, season) %>%
    left_join(bases, by = "team", relationship = "many-to-many") %>%
    filter(season >= from, season <= to) %>%
    select(team, season, base_venue, base_state = state, base_lat, base_lon, base_tz)

  long %>%
    left_join(base_lookup, by = c("team", "season")) %>%
    left_join(venues %>% select(venue, venue_state = state, venue_lat = lat,
                                venue_lon = lon, venue_tz = tz),
              by = "venue") %>%
    arrange(team, date, game_id) %>%
    group_by(team) %>%
    mutate(
      travel_km  = haversine_km(base_lat, base_lon, venue_lat, venue_lon),
      tz_crossed = abs(utc_offset_hours(date, venue_tz) - utc_offset_hours(date, base_tz)),
      km_since_prev = haversine_km(lag(venue_lat), lag(venue_lon), venue_lat, venue_lon),
      days_rest = if_else(lag(season) == season, as.numeric(date - lag(date)), NA_real_),
      interstate = venue_state != base_state
    ) %>%
    ungroup() %>%
    select(game_id, season, date, round_index, round_key, is_final, team, opponent,
           is_home, venue, points_for, points_against, base_venue, travel_km,
           tz_crossed, km_since_prev, days_rest, interstate)
}

build_match_data <- function(write = TRUE) {
  matches <- build_matches()
  team_games <- build_team_games(matches)
  if (write) {
    write_cache(matches,    v2_data_dir("matches.parquet"))
    write_cache(team_games, v2_data_dir("team_games.parquet"))
  }
  list(matches = matches, team_games = team_games)
}

load_matches    <- function() read_cache(v2_data_dir("matches.parquet"))
load_team_games <- function() read_cache(v2_data_dir("team_games.parquet"))

if (sys.nframe() == 0) {
  d <- build_match_data()
  m <- d$matches
  message(nrow(m), " games ", min(m$season), "-", max(m$season), "; ",
          sum(!m$goals_home_check, na.rm = TRUE), " goal/behind mismatches; ",
          sum(is.na(m$round_number)), " missing rounds; ",
          sum(is.na(d$team_games$travel_km)), " team-games without travel km")
}
