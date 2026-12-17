# Phase 3 output contract: v2 writes v1's files with v1's columns (in v1's
# order) and types, plus additive extras only. v1's schema is frozen in
# fixtures/v1_schema.json, taken from the last commit before the switch
# (the live folders hold v2's own output since then).
#
# Which outputs are checked:
#   V2_CONTRACT_DIR set   every file in that one folder
#   v2 is live            the published folders, data_files/processed-data/ and
#                         raw-data/ (MODEL_VERSION: v2 in data_process.yaml)
#   otherwise             the shadow folder, data_files/model_v2/processed-data/
# Skipped if the folder hasn't been written yet.
library(readr)

V1 <- jsonlite::read_json(here::here("tests", "model_v2", "fixtures", "v1_schema.json"))
dp <- here::here(".github", "workflows", "data_process.yaml")
v2_live <- file.exists(dp) && any(grepl("^\\s*MODEL_VERSION:\\s*v2\\s*$", readLines(dp)))
contract_dir <- Sys.getenv("V2_CONTRACT_DIR", "")
RAW_FILES <- c(names(Filter(function(x) x$dir == "raw-data", V1$csv)), names(V1$rds))
fp <- function(f) {
  if (nzchar(contract_dir)) return(file.path(contract_dir, f))
  if (v2_live) return(here::here("data_files", if (f %in% RAW_FILES) "raw-data" else "processed-data", f))
  here::here("data_files", "model_v2", "processed-data", f)
}
EXTRAS <- c("Home.Score.Pred", "Away.Score.Pred", "Margin.SD", "Lineup.Source", "Attack", "Defence")
TEAMS <- c("Adelaide", "Brisbane Lions", "Carlton", "Collingwood", "Essendon", "Fremantle", "Geelong",
           "Gold Coast", "GWS", "Hawthorn", "Melbourne", "North Melbourne", "Port Adelaide",
           "Richmond", "St Kilda", "Sydney", "West Coast", "Footscray")
rd <- function(path) suppressWarnings(read_csv(path, show_col_types = FALSE, guess_max = 1e5))
have <- file.exists(fp("AFLM_results.csv"))
skip_no_v2 <- function() skip_if_not(have, "no v2 outputs yet")

kind <- function(x) if (is.numeric(x)) "num" else if (is.logical(x)) "lgl" else if (inherits(x, c("Date", "POSIXt"))) "time" else "chr"

test_that("every v1 file is written, with v1's columns (in order) plus allowed extras only", {
  skip_no_v2()
  for (f in names(V1$csv)) {
    expect_true(file.exists(fp(f)), label = f)
    v2 <- names(rd(fp(f))); v1 <- unlist(V1$csv[[f]]$columns)
    expect_equal(v2[v2 %in% v1], v1, label = paste(f, "v1 columns"))
    expect_true(all(setdiff(v2, v1) %in% EXTRAS), label = paste(f, "extras:", paste(setdiff(v2, v1), collapse = ",")))
  }
  expect_true(file.exists(fp("AFLM_sims_history.csv")))
  for (f in names(V1$rds)) expect_equal(names(read_rds(fp(f))), unlist(V1$rds[[f]]$names), label = f)
})

test_that("column types match v1's", {
  skip_no_v2()
  for (f in names(V1$csv)) {
    a <- rd(fp(f)); k <- V1$csv[[f]]$kinds
    for (cn in intersect(names(a), names(k))) {
      if (all(is.na(a[[cn]]))) next
      expect_equal(kind(a[[cn]]), k[[cn]], label = paste(f, cn))
    }
  }
  p <- rd(fp("AFLM_predictions.csv"))
  if (nrow(p)) {
    expect_true(is.numeric(p$Home.Score.Pred) && is.numeric(p$Margin.SD))
    expect_true(all(p$Lineup.Source %in% c("named", "expected", "none")))
  }
})

test_that("results and ratings are complete and in range", {
  skip_no_v2()
  r <- rd(fp("AFLM_results.csv"));
  expect_gt(nrow(r), 10000)
  expect_equal(length(unique(r$Game)), nrow(r))
  expect_true(all(r$Probability >= 0 & r$Probability <= 1))
  for (cn in c("Home.ELO", "Away.ELO", "Home.ELO_pre", "Away.ELO_pre"))
    expect_true(all(r[[cn]] >= 1200 & r[[cn]] <= 1800), label = cn)
  e <- rd(fp("current_elo.csv"))
  expect_equal(nrow(e), 18); expect_setequal(e$Team, TEAMS)
  expect_true(all(e$ELO >= 1200 & e$ELO <= 1800))
  if (all(c("Attack", "Defence") %in% names(e)))
    expect_equal(e$Attack + e$Defence, e$ELO - 1500, tolerance = 1e-6)
  el <- rd(fp("AFLM_elo.csv"))
  expect_equal(nrow(el), 2 * nrow(r))
})

test_that("predictions: probabilities in [0,1], margins and SDs plausible, Monash file mirrors", {
  skip_no_v2()
  p <- rd(fp("AFLM_predictions.csv")); raw <- rd(fp("predictions.csv"))
  skip_if(nrow(p) == 0, "no predictions (season complete)")
  expect_true(all(p$Probability >= 0 & p$Probability <= 1))
  expect_true(all(abs(p$Prediction) <= 100))
  expect_true(all(p$Margin.SD > 20 & p$Margin.SD < 60))
  expect_true(all(p$Home.Score.Pred > 30 & p$Home.Score.Pred < 150))
  expect_equal(raw$Game, p$Game)
  expect_length(unique(p$Season), 1)
  expect_true(all(sign(p$Prediction[p$Prediction != 0]) == sign(p$Probability[p$Prediction != 0] - 0.5) |
                    abs(p$Probability[p$Prediction != 0] - 0.5) < 0.02))
  h <- rd(fp(sprintf("AFLM_predictions_history_%d.csv", p$Season[1])))
  expect_true(all(c("Predicted_Round", "Predicted_At", "Game") %in% names(h)))
  expect_true(all(p$Game %in% h$Game))
})

test_that("sims: 18 teams, probabilities in [0,1], ladder sums hold", {
  skip_no_v2()
  s <- rd(fp("AFLM_sims_combined.csv"))
  expect_equal(nrow(s), 18); expect_setequal(s$Team, TEAMS)
  pc <- c("Top.10", "Top.4", "Top.2", "Top.1", "win_league", "make_gf", "make_prelim",
          "make_semis", "make_qf_ef", "make_finals")
  for (cn in pc) expect_true(all(s[[cn]] >= 0 & s[[cn]] <= 1), label = cn)
  tol <- 1e-6
  expect_equal(sum(s$Top.10), 10, tolerance = tol); expect_equal(sum(s$Top.4), 4, tolerance = tol)
  expect_equal(sum(s$Top.2), 2, tolerance = tol); expect_equal(sum(s$Top.1), 1, tolerance = tol)
  expect_equal(sum(s$win_league), 1, tolerance = tol); expect_equal(sum(s$make_gf), 2, tolerance = tol)
  expect_equal(sum(s$make_prelim), 4, tolerance = tol)
  wildcard <- s$Season[1] >= 2026
  expect_equal(sum(s$make_semis), 6, tolerance = tol)
  expect_equal(sum(s$make_qf_ef), 8, tolerance = tol)
  expect_equal(sum(s$make_finals), if (wildcard) 10 else 8, tolerance = tol)
  expect_true(all(s$make_finals >= s$make_qf_ef - tol & s$make_qf_ef >= s$make_semis - tol &
                    s$make_semis >= s$make_prelim - tol & s$make_prelim >= s$make_gf - tol &
                    s$make_gf >= s$win_league - tol))
  expect_true(all(s$Top.10 >= s$Top.4 - tol & s$Top.4 >= s$Top.2 - tol & s$Top.2 >= s$Top.1 - tol))
  expect_equal(sum(s$Margin), 0, tolerance = 1e-6)
  expect_true(all(s$Perc > 40 & s$Perc < 250))
  expect_false(all(s$Perc == 100))
  ongoing <- rd(fp("AFLM_home_away_ongoing.csv"))$home_away_ongoing
  r <- rd(fp("AFLM_results.csv")); p <- rd(fp("AFLM_predictions.csv"))
  if (isTRUE(ongoing)) {
    hna <- sum(r$Season == s$Season[1] & r$Round.Type != "Finals", na.rm = TRUE) + nrow(p)
    expect_equal(sum(s$Wins), hna, tolerance = 1e-6)
  }
  sm <- read_rds(fp("AFLM_sims.rds"))
  all <- sm$sim_data_all
  expect_equal(nrow(all) %% 18, 0)
  expect_true(all(table(all$Sim) == 18))
  expect_true(all(all$Rank >= 1 & all$Rank <= 18))
})
