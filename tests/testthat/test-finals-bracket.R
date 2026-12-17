library(testthat)
library(here)
suppressMessages({
  library(dplyr)
  library(tidyr)
  library(purrr)
  library(stringr)
  library(tibble)
  library(cli)
})

# The finals bracket in 5-finals_sims.R. The model functions are stubbed so the
# home (higher-ranked) team always wins; nothing calls out to the AFL API.
source(here::here("scripts", "weekly_data_process", "5-finals_sims.R"))

describe("do_finals_sims() wildcard bracket", {

  perturb_elos_new <<- function(elo_dat) elo_dat
  predict_with_ratings <<- function(params, fixture, ratings) rep(1, nrow(fixture))
  calibrate_margin <<- function(prob, cal) rep(10, length(prob))

  teams <- paste0("T", sprintf("%02d", 1:10))
  sim_num <- 2
  sim_data_all <- tibble(Sim = rep(1:sim_num, each = 10), Team = rep(teams, sim_num),
                         Rank = rep(1:10, sim_num), Top.10 = TRUE)
  game_dat <- tibble(Season = 2027, Game = 1)

  res <- suppressMessages(do_finals_sims(sim_data_all, game_dat, sim_num, elo_dat = list(),
                                         params = list(), margin_cal = NULL,
                                         sim_elo_perterbed = NULL, last_round = 24))
  wk <- res$final_teams[[1]]

  it("pairs 5th with the 7 v 10 winner and 6th with the 8 v 9 winner", {
    ef1 <- wk %>% filter(Game_Name == "EF1")
    ef2 <- wk %>% filter(Game_Name == "EF2")
    expect_setequal(c(ef1$Winner, ef1$Loser), c("T05", "T07"))
    expect_setequal(c(ef2$Winner, ef2$Loser), c("T06", "T08"))
  })

  it("plays the qualifying finals 1 v 4 and 2 v 3, and 1st wins the flag", {
    q1 <- wk %>% filter(Game_Name == "QF1"); q2 <- wk %>% filter(Game_Name == "QF2")
    expect_setequal(c(q1$Winner, q1$Loser), c("T01", "T04"))
    expect_setequal(c(q2$Winner, q2$Loser), c("T02", "T03"))
    expect_equal(wk$Winner[wk$Game_Name == "GF"], "T01")
  })
})
