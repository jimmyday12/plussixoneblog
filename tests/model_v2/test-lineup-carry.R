# Lineup term carried into the season sims (list-adjustment.md §11): the fade,
# off reproduces the sims exactly, and the live construction is the one that
# was evaluated (lineup_carry_eval.R, variant "carry").

source(here::here("scripts", "model_v2", "sims", "season_sims.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

test_that("the carried term fades linearly over 8 games and skips the next round", {
  rem <- tibble(game_id = 1:10, date = as.Date("2027-03-01") + 7 * (0:9),
                home_team = rep(c("A", "C"), 5), away_team = rep(c("B", "D"), 5))
  carry <- tibble(team = c("A", "B"), b = c(2, 0.5))
  t <- lineup_carry_game_terms(rem, carry)
  ka <- 1:5   # A plays games 1, 3, 5, 7, 9 as its 1st..5th remaining game
  expect_equal(t[c(1, 3, 5, 7, 9)], (2 - 0.5) * pmax(0, 1 - (ka - 1) / 8))
  expect_equal(t[c(2, 4, 6, 8, 10)], rep(0, 5))   # C and D aren't named
  t2 <- lineup_carry_game_terms(rem, carry, skip = 1)
  expect_equal(t2[1], 0); expect_equal(t2[-1], t[-1])
  long <- tibble(game_id = 1:12, date = as.Date("2027-03-01") + 7 * (0:11), home_team = "A", away_team = "B")
  expect_equal(lineup_carry_game_terms(long, tibble(team = "A", b = 1))[9:12], rep(0, 4))
  expect_equal(lineup_carry_game_terms(rem, NULL), numeric(10))
})

test_that("no carry (or a zero carry) leaves the season sims unchanged", {
  m <- read_cache(v2_data_dir("matches.parquet"))
  e <- v2_engine(modifyList(v2_prod_params(), list(lineup = "none")), load_travel())
  cut <- min(m$date[m$season == 2019 & m$round_number == 5])
  e$advance(m %>% filter(!is.na(result), date < cut))
  s <- m %>% filter(season == 2019)
  played <- s %>% filter(date < cut); rem <- s %>% filter(!is_final, date >= cut)
  a <- simulate_season(e, 2019, played, rem, n_sims = 300, history = m %>% filter(season >= 2015, date < cut))
  b <- simulate_season(e, 2019, played, rem, n_sims = 300, history = m %>% filter(season >= 2015, date < cut),
                       carry = tibble(team = unique(rem$home_team), b = 0))
  expect_identical(a$summary, b$summary)
  c <- simulate_season(e, 2019, played, rem, n_sims = 300, history = m %>% filter(season >= 2015, date < cut),
                       carry = tibble(team = "Richmond", b = 3))
  expect_gt(c$summary$Wins[c$summary$Team == "Richmond"], a$summary$Wins[a$summary$Team == "Richmond"])
})

test_that("the live carry is the evaluated design (named teams, next round left to production)", {
  source(here::here("scripts", "model_v2", "eval", "lineup_carry_eval.R"), local = TRUE)
  m <- read_cache(v2_data_dir("matches.parquet"))
  p <- v2_prod_params()
  lf <- load_lineup_features()
  travel_lu <- add_lineups(load_travel(), lf)
  cut <- min(m$date[m$season == 2019 & m$round_number == 5])
  rem <- m %>% filter(season == 2019, !is_final, date >= cut) %>% arrange(date, game_id)
  nxt <- rem %>% filter(round_key == min(round_key))
  live <- lineup_carry_game_terms(rem, lineup_carry_terms(nxt, travel_lu, p), skip = nxt$game_id)
  evald <- lc_game_terms(rem, lc_team_terms(rem, lf, p, "chain"), "carry")
  later <- !rem$game_id %in% nxt$game_id
  expect_equal(live[later], evald[later], tolerance = 1e-12)
  expect_true(any(abs(live[later]) > 0))
  # in the next round both match production's own lineup term (both teams named)
  f <- sr_features(nxt, travel_lu, function(x) match(x, sort(unique(m$home_team))))
  expect_equal(sr_lineup_term(f, p)$term, evald[!later], tolerance = 1e-12)
})
