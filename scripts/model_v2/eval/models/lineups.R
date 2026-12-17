# scripts/model_v2/eval/models/lineups.R
#
# Phase 2, Layer B: lineup features from AFL Player Rating points.
#
# ── Player value ─────────────────────────────────────────────────────────────
# Each player's value is a recency-weighted rate of rating points per full
# game on the ground, shrunk toward a replacement rate by the (weighted)
# time he has played:
#   S = Σ d^j RP_j      W = Σ d^j TOG_j        (j = his games ago, TOG as a
#                                               fraction of the game)
#   rate = (S + n0 x r) / (W + n0)
# so a debutant (S = W = 0) gets the replacement rate r. 2020 rating points
# are divided by 0.8 (16-minute quarters), so a rate is per full-length game.
# d, n0 and r are set by the 2012-2016 player-level analysis
# (eval/lineup_analysis.R): predicting each player's next-game rate.
#
# ── Lineup delta (per team and game) ─────────────────────────────────────────
#   named value    Σ rate_p x e_p over the named team (emergencies excluded),
#                  e_p = the player's expected share of the game (his
#                  recency-weighted TOG; 0.3 for a named substitute),
#                  rescaled so Σ e_p = 18 on-field players
#   typical value  for each of the team's last N games, Σ rate_p x TOG_p
#                  (rescaled to 18), averaged over the N games: the TOG-weighted
#                  lineup the Layer A rating was earned with, valued now
#   L = named - typical (rating points per game). L = 0 means "trust Layer A".
#   expected L     the same with last game's 22 in place of the named team
#                  (the pre-selection fallback)
# Every value is computed from games dated before the round's first game
# (the harness's "round" cut-off), so the features for a whole round are
# fixed at the round's start. Only the named team of the game itself is
# pre-game information from that game.
#
# B2 features (per side): top-5 change (sum of the five highest named values
# minus the typical games' average top-5), the split of L by position group
# (key position, ruck, midfield, general; a player's group is his most common
# on-field position so far), number of changes from the team's last game and
# number of players with no history (debutants).
#
# ── Fallback ─────────────────────────────────────────────────────────────────
# lu_side_features() returns NA for the named level when the named team has
# fewer than LU_MIN_NAMED players or isn't there, and NA for the expected level
# when the team has no previous game. The model degrades named -> expected ->
# none per game (sr_lineup_term() in shots_ratings.R) and records the level
# it used. lu_round_features() wraps each team in tryCatch, so an error in
# one team's lineup gives NA (the next level), never a failed run.

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "data", "player_stats.R"))

LU_PARAMS <- list(
  d      = 0.95,   # retention per game of the player's own history
  n0     = 2,      # shrinkage, full games at the replacement rate
  r      = 8,      # replacement rate (rating points per full game)
  e_new  = 0.8,    # expected TOG share of a player with no history
  e_sub  = 0.3,    # expected TOG share of a named substitute
  typ_ns = c(4, 8, 16),  # typical-22 windows computed (N >= 4, see phase1c §12)
  exp_roster = NULL      # production only: list team -> current list (see lu_side_features)
)
LU_MIN_NAMED <- 18
LU_GROUPS <- c("key", "ruck", "mid", "gen")
LU_VALUES_JSON <- v2_data_dir("tuning", "lineup_values.json")
LU_FEATURES_PATH <- v2_data_dir("lineup_features.parquet")

# Position group of a lineup position (NA for interchange / sub / emergency).
lu_pos_group <- function(pos) {
  dplyr::case_when(pos %in% c("FB", "CHB", "FF", "CHF") ~ "key",
                   pos %in% c("RK") ~ "ruck",
                   pos %in% c("C", "R", "RR", "WL", "WR") ~ "mid",
                   pos %in% c("BPL", "BPR", "HBFL", "HBFR", "FPL", "FPR", "HFFL", "HFFR") ~ "gen",
                   TRUE ~ NA_character_)
}

# The value parameters chosen by eval/lineup_analysis.R (2012-2016), if saved.
lu_value_params <- function() {
  p <- LU_PARAMS
  if (file.exists(LU_VALUES_JSON)) {
    j <- jsonlite::read_json(LU_VALUES_JSON, simplifyVector = TRUE)
    p[c("d", "n0", "r")] <- j$chosen[c("d", "n0", "r")]
  }
  p
}

# ── Player-game table ────────────────────────────────────────────────────────
# One row per player per game: who was named (lineups, emergencies dropped)
# and what he did (player stats: rating points, TOG). game_id, date and
# round_key come from matches.parquet.
lu_player_games <- function(seasons = 2012:2026, matches = NULL) {
  matches <- matches %||% read_cache(v2_data_dir("matches.parquet"))
  ps <- load_player_stats(seasons)
  lu <- load_lineups(seasons)
  gmap <- afl_match_map(ps, matches) %>% filter(!is.na(game_id)) %>% distinct(providerId, .keep_all = TRUE)
  st <- ps %>% transmute(providerId, team, pid = player.player.player.playerId,
                         rp = ratingPoints, tog = timeOnGroundPercentage / 100,
                         spos = player.player.position)
  ln <- lu %>% filter(is.na(position) | position != "EMERG") %>%
    transmute(providerId, team, pid = player.playerId, pos = position, named = TRUE)
  full_join(st %>% mutate(played = TRUE), ln, by = c("providerId", "team", "pid")) %>%
    inner_join(gmap, by = "providerId") %>%
    inner_join(matches %>% select(game_id, season, date, round_key), by = "game_id") %>%
    mutate(named = coalesce(named, FALSE), played = coalesce(played, FALSE),
           pos = coalesce(pos, spos),
           rp = rp / ifelse(season == 2020, 0.8, 1)) %>%
    select(game_id, season, date, round_key, team, pid, pos, named, played, rp, tog) %>%
    arrange(date, game_id, team, pid)
}

# ── Walk-forward state ───────────────────────────────────────────────────────

lu_new_state <- function(pids) {
  n <- length(pids)
  list(pids = pids, S = numeric(n), W = numeric(n), T = numeric(n), C = numeric(n),
       gc = matrix(0, n, length(LU_GROUPS), dimnames = list(NULL, LU_GROUPS)),
       hist = list())   # per team: list of past games, newest last: list(pid, tog)
}

# Add one completed game (its played rows) to the state.
lu_update <- function(state, rows, vp) {
  ok <- rows$played & !is.na(rows$rp) & !is.na(rows$tog)
  new <- setdiff(unique(rows$pid[ok]), state$pids)
  if (length(new)) {   # a player first seen now (live use)
    k <- length(new)
    state$pids <- c(state$pids, new)
    for (nm in c("S", "W", "T", "C")) state[[nm]] <- c(state[[nm]], numeric(k))
    state$gc <- rbind(state$gc, matrix(0, k, length(LU_GROUPS)))
  }
  i <- match(rows$pid[ok], state$pids)
  d <- vp$d
  state$S[i] <- d * state$S[i] + rows$rp[ok]
  state$W[i] <- d * state$W[i] + rows$tog[ok]
  state$T[i] <- d * state$T[i] + rows$tog[ok]
  state$C[i] <- d * state$C[i] + 1
  g <- lu_pos_group(rows$pos[ok])
  gi <- match(g, LU_GROUPS)
  has <- !is.na(gi)
  state$gc[cbind(i[has], gi[has])] <- state$gc[cbind(i[has], gi[has])] + 1
  keep <- max(vp$typ_ns)
  for (tm in unique(rows$team)) {
    r <- rows[rows$team == tm & rows$played, ]
    h <- state$hist[[tm]] %||% list()
    h[[length(h) + 1]] <- list(pid = r$pid, tog = coalesce(r$tog, 0))
    if (length(h) > keep) h <- h[(length(h) - keep + 1):length(h)]
    state$hist[[tm]] <- h
  }
  state
}

lu_rate <- function(state, pid, vp) {
  i <- match(pid, state$pids)
  S <- ifelse(is.na(i), 0, state$S[i]); W <- ifelse(is.na(i), 0, state$W[i])
  (S + vp$n0 * vp$r) / (W + vp$n0)
}
lu_etog <- function(state, pid, vp) {
  i <- match(pid, state$pids)
  T <- ifelse(is.na(i), 0, state$T[i]); C <- ifelse(is.na(i), 0, state$C[i])
  (T + vp$e_new) / (C + 1)
}
lu_group <- function(state, pid) {
  i <- match(pid, state$pids)
  out <- rep("gen", length(pid))
  ii <- i; ii[is.na(ii)] <- 1L
  ok <- !is.na(i) & rowSums(state$gc[ii, , drop = FALSE]) > 0
  out[ok] <- LU_GROUPS[max.col(state$gc[i[ok], , drop = FALSE], ties.method = "first")]
  out
}
lu_nhist <- function(state, pid) {
  i <- match(pid, state$pids)
  ifelse(is.na(i), 0, state$C[i])
}

# Value pieces of one roster with weights w (rescaled to 18 on-field players).
lu_roster_value <- function(rate, w, grp) {
  w <- w * 18 / sum(w)
  v <- rate * w
  c(total = sum(v), top5 = sum(sort(v, decreasing = TRUE)[seq_len(min(5, length(v)))]),
    vapply(LU_GROUPS, function(g) sum(v[grp == g]), 0))
}

# Features for one team in one game, from the state at the round's cut-off.
# named: data frame (pid, pos) of the named team, or NULL.
lu_side_features <- function(state, team, named, vp) {
  ns <- vp$typ_ns
  na_out <- c(setNames(rep(NA_real_, length(ns)), paste0("named_", ns)),
              setNames(rep(NA_real_, length(ns)), paste0("exp_", ns)))
  h <- state$hist[[team]] %||% list()
  if (!length(h)) return(c(na_out, n_named = NROW(named)))
  val <- function(pid, w) lu_roster_value(lu_rate(state, pid, vp), w, lu_group(state, pid))
  ew <- function(pid, pos = NULL) {
    e <- lu_etog(state, pid, vp)
    if (!is.null(pos)) e[!is.na(pos) & pos == "SUB"] <- vp$e_sub
    e
  }
  last <- h[[length(h)]]
  # Production data fix (Phase 3, off by default): vp$exp_roster is a named
  # list team -> player ids on the team's current list. Players in the last
  # game who are not on it (retired, delisted, traded) are replaced by a
  # replacement-level player (no history: rate r, share e_new) in the
  # expected 22 only. The typical 22 and the named level are unchanged.
  lpid <- last$pid
  roster <- vp$exp_roster[[team]]
  if (!is.null(roster)) {
    gone <- !lpid %in% roster
    lpid[gone] <- paste0("__replacement_", seq_len(sum(gone)))
  }
  vexp <- val(lpid, ew(lpid))
  typ <- lapply(ns, function(N) {
    g <- h[max(1, length(h) - N + 1):length(h)]
    rowMeans(vapply(g, function(x) val(x$pid, pmax(x$tog, 0)), numeric(2 + length(LU_GROUPS))))
  })
  names(typ) <- ns
  out <- c(setNames(vapply(typ, function(t) NA_real_, 0), paste0("named_", ns)),
           setNames(vapply(typ, function(t) vexp[["total"]] - t[["total"]], 0), paste0("exp_", ns)))
  extra <- NULL
  if (!is.null(named) && nrow(named) >= LU_MIN_NAMED) {
    vn <- val(named$pid, ew(named$pid, named$pos))
    out[paste0("named_", ns)] <- vapply(typ, function(t) vn[["total"]] - t[["total"]], 0)
    extra <- c(setNames(vapply(typ, function(t) vn[["top5"]] - t[["top5"]], 0), paste0("top5_", ns)),
               unlist(lapply(LU_GROUPS, function(g)
                 setNames(vapply(typ, function(t) vn[[g]] - t[[g]], 0), paste0(g, "_", ns)))),
               n_changes = sum(!named$pid %in% last$pid),
               n_debut = sum(lu_nhist(state, named$pid) == 0),
               value_named = vn[["total"]])
  }
  c(out, extra, n_named = NROW(named))
}

# Features for every team in a set of games, state fixed. Errors in one team
# degrade to NA (the next fallback level) and are counted, never raised.
lu_round_features <- function(state, games, named_rows, vp) {
  sides <- list()
  for (k in seq_len(nrow(games))) {
    for (side in c("home", "away")) {
      tm <- games[[paste0(side, "_team")]][k]
      nm <- named_rows[named_rows$game_id == games$game_id[k] & named_rows$team == tm, c("pid", "pos")]
      if (!nrow(nm)) nm <- NULL
      f <- tryCatch(lu_side_features(state, tm, nm, vp), error = function(e) c(error = 1))
      sides[[length(sides) + 1]] <- tibble::as_tibble(as.list(f)) %>%
        mutate(game_id = games$game_id[k], side = side)
    }
  }
  bind_rows(sides)
}

# Walk-forward lineup features for every game in `games` (matches rows,
# ordered by round_key). Values and typical lineups at each round's cut-off.
lineup_features <- function(pg = NULL, games = NULL, vp = lu_value_params(), verbose = FALSE) {
  pg <- pg %||% lu_player_games()
  games <- games %||% (read_cache(v2_data_dir("matches.parquet")) %>%
                         filter(season >= min(pg$season), game_id %in% pg$game_id))
  games <- games %>% arrange(round_key, date, game_id)
  state <- lu_new_state(sort(unique(pg$pid)))
  played <- pg %>% filter(played) %>% arrange(date, game_id)
  pgames <- played %>% distinct(game_id, date) %>% arrange(date, game_id)
  rows_by_game <- split(played, played$game_id)
  named <- pg %>% filter(named) %>% select(game_id, team, pid, pos)
  rounds <- games %>% group_by(round_key) %>% summarise(cutoff = min(date), .groups = "drop") %>%
    arrange(round_key)
  done <- 0L
  out <- vector("list", nrow(rounds))
  for (r in seq_len(nrow(rounds))) {
    upto <- sum(pgames$date < rounds$cutoff[r])
    while (done < upto) {
      done <- done + 1L
      state <- lu_update(state, rows_by_game[[as.character(pgames$game_id[done])]], vp)
    }
    g <- games[games$round_key == rounds$round_key[r], ]
    out[[r]] <- lu_round_features(state, g, named[named$game_id %in% g$game_id, ], vp)
    if (verbose && r %% 50 == 0) message("lineup features: round ", r, " of ", nrow(rounds))
  }
  sides <- bind_rows(out)
  wide <- sides %>% select(-any_of("error")) %>%
    tidyr::pivot_wider(id_cols = game_id, names_from = side, values_from = -c(game_id, side),
                       names_glue = "lu_{.value}_{substr(side, 1, 1)}")
  err <- if ("error" %in% names(sides)) {
    sides %>% group_by(game_id) %>% summarise(lu_errors = sum(!is.na(error)), .groups = "drop")
  } else tibble(game_id = unique(sides$game_id), lu_errors = 0L)
  wide %>% left_join(err, by = "game_id")
}

# Cached features (computed with the saved value parameters).
load_lineup_features <- function(refresh = FALSE) {
  if (!refresh && file.exists(LU_FEATURES_PATH)) return(read_cache(LU_FEATURES_PATH))
  lf <- lineup_features(verbose = TRUE)
  write_cache(lf, LU_FEATURES_PATH)
  lf
}

# The travel table with the lineup columns joined on (what shots_ratings_model
# and sr_prepare take). Games without lineup data get NA (-> no adjustment).
add_lineups <- function(travel, lf = load_lineup_features()) {
  travel %>% select(-starts_with("lu_")) %>% left_join(lf, by = "game_id")
}

# Production entry point: features for the games to predict, never an error.
# Any failure (player stats or lineup fetch, team-name mismatch, a bug)
# returns only game_id, so add_lineups() gives NA and every game falls back
# to level (iii), Layer A. A missing named team for one game gives level (ii)
# for that game (lu_side_features), a team with no previous game level (iii).
lineup_features_safe <- function(pg, games, vp = lu_value_params()) {
  tryCatch({
    lf <- lineup_features(pg, games, vp)
    if (!nrow(lf) || !"game_id" %in% names(lf)) stop("no lineup features")
    lf
  }, error = function(e) {
    message("lineup features failed, falling back to Layer A: ", conditionMessage(e))
    tibble(game_id = games$game_id)
  })
}
