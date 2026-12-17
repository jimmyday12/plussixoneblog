# scripts/model_v2/eval/models/list_adjust.R
#
# Pre-season list adjustment (docs/model-v2/list-adjustment.md).
#
# ── What it measures ─────────────────────────────────────────────────────────
# For season s and club c, with player values as in lineups.R (lu_rate: the
# recency-weighted AFL Player Rating points per full game, shrunk to the
# replacement rate r; lu_etog: expected share of the game) taken from the
# walk-forward state after every game dated before season s's first game:
#
#   best22(c, s)   the club's best 22 from its season-s list: every listed
#                  player is ranked by rate x expected share (no history:
#                  rate r, share e_new), the top 22 are taken (ties by player
#                  id), and the value is sum(rate x share) with the shares
#                  rescaled to 18 on-field players (lu_roster_value()).
#                  No positional constraint.
#   typical(c, s)  the club's typical 22 late in s-1: its last lu_n (= 8)
#                  games before s, each valued as sum(rate x actual TOG)
#                  rescaled to 18, averaged over the games (exactly the
#                  "typical" of lu_side_features()), valued at the same rates.
#   best22_old     the same best-22 rule on the club's season s-1 list (all of
#                  it, mid-season draftees included), at the same rates
#
# Two definitions of ΔList, both fixed before any model run
# (list-adjustment.md §2):
#   "best22"  best22 - typical     (list_adj = "best22"): the list against the
#             lineups the Layer A rating was earned with late last season.
#             It also counts injured players returning and late-season
#             resting / blooding as "list" change.
#   "change"  best22 - best22_old  (list_adj = "change"): only who joined and
#             left the list (trades, free agency, delistings, retirements,
#             the draft), valued at the same rates.
# Each is centred: minus its mean over the season's clubs, so the term moves
# teams relative to each other and the league level stays in mu (the
# ratings are re-centred on the active teams after every game anyway).
#
# History is the player's, not the club's: a traded player brings his rate.
# Draftees and other players with no AFL games get the replacement rate r.
# Lists come from data/player_lists.R (pre-season lists: mid-season
# draftees of season s are dropped).
#
# ── The model term (shots_ratings.R, list_adj = "best22") ────────────────────
# At the season rollover, after the carry, each team's attack and defence
# both move by beta_list x ΔList / 2 shots (so its shot margin moves by
# beta_list x ΔList and its expected total doesn't). The term is in the
# rating, so the season's results update from the shifted rating as usual
# (no separate decay), and the season sims, which read the ratings, see it in
# every remaining game. It is applied identically by the pass (sr_process)
# and at prediction time (sr_regress).

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))
source(here::here("scripts", "model_v2", "data", "player_lists.R"))

LS_N_BEST <- 22
LS_TYP_N <- 8
LS_PATH <- v2_data_dir("list_deltas.parquet")

# The best n of a club's listed players at a state.
ls_best <- function(state, pids, vp, n = LS_N_BEST) {
  pids <- sort(unique(pids))
  rate <- lu_rate(state, pids, vp); e <- lu_etog(state, pids, vp)
  o <- order(-(rate * e), pids)[seq_len(min(n, length(pids)))]
  list(pid = pids[o], rate = rate[o], e = e[o],
       value = if (length(o)) lu_roster_value(rate[o], e[o], lu_group(state, pids[o]))[["total"]] else NA_real_)
}

# The typical 22 of the club's last N games at a state (as lu_side_features()).
ls_typical <- function(state, team, vp, N = LS_TYP_N) {
  h <- state$hist[[team]] %||% list()
  if (!length(h)) return(list(value = NA_real_, pid = character(0)))
  g <- h[max(1, length(h) - N + 1):length(h)]
  v <- vapply(g, function(x) lu_roster_value(lu_rate(state, x$pid, vp), pmax(x$tog, 0),
                                              lu_group(state, x$pid))[["total"]], 0)
  list(value = mean(v), pid = unique(unlist(lapply(g, `[[`, "pid"))))
}

# Season cut-offs: the first game of each season (matches.parquet); a season
# with no fixture yet (the coming one) uses every game of earlier seasons.
ls_cutoffs <- function(seasons, matches) {
  first <- matches %>% group_by(season) %>% summarise(cut = min(date), .groups = "drop")
  cut <- first$cut[match(seasons, first$season)]
  tibble(season = seasons, cutoff = cut, fixture = !is.na(cut))
}

# Walk-forward list values for `seasons`. pg: lu_player_games(); lists: rows
# (season, team, providerId), the pre-season lists. Returns one row per club
# and season with best22, typical, raw and centred ΔList and coverage counts.
list_values <- function(pg, lists, seasons, matches, vp = lu_value_params(), n_best = LS_N_BEST,
                        typ_n = LS_TYP_N, lists_prev = NULL) {
  cuts <- ls_cutoffs(seasons, matches)
  played <- pg %>% filter(played) %>% arrange(date, game_id)
  pgames <- played %>% distinct(game_id, date, season) %>% arrange(date, game_id)
  rows_by_game <- split(played, played$game_id)
  state <- lu_new_state(sort(unique(c(pg$pid, lists$providerId))))
  done <- 0L
  out <- list()
  for (k in seq_len(nrow(cuts))) {
    s <- cuts$season[k]
    upto <- if (cuts$fixture[k]) sum(pgames$date < cuts$cutoff[k]) else sum(pgames$season < s)
    while (done < upto) {
      done <- done + 1L
      state <- lu_update(state, rows_by_game[[as.character(pgames$game_id[done])]], vp)
    }
    ls <- lists %>% filter(season == s)
    for (tm in sort(unique(ls$team))) {
      cand <- ls$providerId[ls$team == tm]
      b <- ls_best(state, cand, vp, n_best)
      t <- ls_typical(state, tm, vp, typ_n)
      old <- if (is.null(lists_prev)) character(0) else
        lists_prev$providerId[lists_prev$season == s - 1 & lists_prev$team == tm]
      bo <- if (length(old)) ls_best(state, old, vp, n_best)$value else NA_real_
      nh <- lu_nhist(state, cand)
      out[[length(out) + 1]] <- tibble(
        season = s, team = tm, best22 = b$value, typical = t$value, best22_old = bo,
        n_list = length(unique(cand)), n_hist = sum(nh > 0),
        best_no_hist = sum(lu_nhist(state, b$pid) == 0),
        best_new = sum(!b$pid %in% t$pid),            # best 22 not in the typical games
        best_arrived = sum(!b$pid %in% old),          # best 22 not on last season's list
        typ_kept = if (length(t$pid)) mean(t$pid %in% cand) else NA_real_,  # typical players still listed
        games_before = done)
    }
  }
  bind_rows(out) %>% group_by(season) %>%
    mutate(raw = best22 - typical,
           dlist = raw - mean(raw, na.rm = TRUE),
           dlist = ifelse(is.na(dlist), 0, dlist),
           raw_change = best22 - best22_old,
           dchange = raw_change - mean(raw_change, na.rm = TRUE),
           dchange = ifelse(is.na(dchange), 0, dchange)) %>% ungroup()
}

# Cached list deltas for 2013-2027 (the saved value parameters).
load_list_deltas <- function(refresh = FALSE, seasons = 2013:2027) {
  if (!refresh && file.exists(LS_PATH)) return(read_cache(LS_PATH))
  m <- read_cache(v2_data_dir("matches.parquet"))
  pg <- lu_player_games(2012:2026, m)
  lists <- load_player_lists(seasons)
  prev <- bind_rows(lapply(seasons - 1, function(s) read_cache(v2_raw_dir(sprintf("player_lists_%d.parquet", s)))))
  ld <- list_values(pg, lists, seasons, m, lists_prev = prev)
  write_cache(ld, LS_PATH)
  ld
}

# The named vector the model takes (params$list_delta): "season|team" -> ΔList,
# for list_adj = "best22" (column dlist) or "change" (column dchange).
list_delta_vector <- function(ld = load_list_deltas(), type = "best22") {
  setNames(ld[[ls_column(type)]], paste(ld$season, ld$team, sep = "|"))
}

if (sys.nframe() == 0) {
  ld <- load_list_deltas(refresh = TRUE)
  print(ld %>% group_by(season) %>% summarise(clubs = n(), sd_dlist = sd(dlist), sd_dchange = sd(dchange),
                                              cor = cor(dlist, dchange), mean_raw = mean(raw),
                                              best_new = mean(best_new), best_arrived = mean(best_arrived),
                                              typ_kept = mean(typ_kept)), n = 30)
}
