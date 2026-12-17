# scripts/model_v2/data/player_lists.R
#
# Club lists per season (AFL.com.au via fitzRoy::fetch_player_details_afl),
# cached to data_files/model_v2/raw/player_lists_<season>.parquet. Used by the
# pre-season list adjustment (eval/models/list_adjust.R,
# docs/model-v2/list-adjustment.md).
#
# One row per player per club per season: providerId (the AFL player id, the
# same id as `player.playerId` in lineups and `player.player.player.playerId`
# in player stats), team (canonical), draftYear / draftType / debutYear.
#
# What the historical lists are (checked December 2026): each season's list is
# the club's list as recorded for that season, 42-52 players a club, rookies
# included. It is not a dated pre-season snapshot, so it also holds players
# added during the season. The only such additions are mid-season draftees
# (draftType "midSeasonDraft"/"midseasonRookieDraft" etc., draftYear = season)
# and pre-season / supplemental signings; list_for_season() drops anyone whose
# draft year is the season itself and whose draft type says mid-season. Every
# other player was on the list before the season's first game.
#
# Run: Rscript scripts/model_v2/data/player_lists.R [from to]   (default 2012 2027)

source(here::here("scripts", "model_v2", "utils.R"))

fetch_player_list_season <- function(season, refresh = FALSE) {
  path <- v2_raw_dir(sprintf("player_lists_%d.parquet", season))
  cached(path, refresh = refresh, fetch = function() {
    d <- tryCatch(suppressWarnings(suppressMessages(fitzRoy::fetch_player_details_afl(season))),
                  error = function(e) {
                    message("list fetch failed for ", season, ": ", conditionMessage(e))
                    NULL
                  })
    if (is.null(d) || !nrow(d)) return(NULL)
    d %>% transmute(season = as.integer(season), team = canonical_team(team), team_afl = team,
                    providerId, firstName, surname, position, dateOfBirth = as.character(dateOfBirth),
                    draftYear = suppressWarnings(as.integer(draftYear)), draftType = as.character(draftType),
                    draftPosition = suppressWarnings(as.integer(draftPosition)),
                    debutYear = suppressWarnings(as.integer(debutYear)),
                    recruitedFrom = as.character(recruitedFrom),
                    data_accessed = as.character(data_accessed))
  })
}

# Mid-season additions (a draft held during the season).
is_midseason_addition <- function(draft_type, draft_year, season) {
  !is.na(draft_type) & grepl("mid", draft_type, ignore.case = TRUE) &
    !is.na(draft_year) & draft_year == season
}

# The pre-season list for `season`: cached list rows minus mid-season additions.
list_for_season <- function(season) {
  path <- v2_raw_dir(sprintf("player_lists_%d.parquet", season))
  if (!file.exists(path)) return(NULL)
  read_cache(path) %>% filter(!is_midseason_addition(draftType, draftYear, season))
}

load_player_lists <- function(seasons) {
  bind_rows(lapply(seasons, list_for_season))
}

if (sys.nframe() == 0) {
  a <- as.integer(commandArgs(trailingOnly = TRUE))
  seasons <- if (length(a) == 2) a[1]:a[2] else 2012:2027
  for (s in seasons) {
    d <- fetch_player_list_season(s)
    if (is.null(d)) { message(s, ": no list"); next }
    message(s, ": ", nrow(d), " players, ", n_distinct(d$team), " clubs, ",
            sum(is_midseason_addition(d$draftType, d$draftYear, s)), " mid-season additions")
  }
}
