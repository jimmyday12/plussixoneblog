# Model v2 tests. Kept out of tests/testthat/ so the live workflow's
# tests/run_tests.R (data_process.yaml) never runs them.
# Run: Rscript tests/model_v2/run_tests.R
library(testthat)
library(here)

test_dir(here::here("tests", "model_v2"), reporter = "progress", stop_on_failure = TRUE)
