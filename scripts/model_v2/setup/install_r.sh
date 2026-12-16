#!/usr/bin/env bash
# Model v2 environment setup (Ubuntu 24.04 "noble" cloud container).
# What Phase 0 installed, in order. Idempotent; safe to use as an
# environment setup script. Run as root.
set -euo pipefail

# 1. R (Ubuntu's r-base, R 4.3.3 on noble) and system libraries for the
#    tidyverse / arrow / curl / xml2 / textshaping stack.
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  r-base-core r-base-dev \
  libcurl4-openssl-dev libssl-dev libxml2-dev \
  libfontconfig1-dev libharfbuzz-dev libfribidi-dev libfreetype6-dev \
  libpng-dev libtiff5-dev libjpeg-dev

# 2. CRAN binaries from Posit Package Manager (much faster than source builds).
#    The HTTPUserAgent option is what makes PPM serve Linux binaries.
cat > /root/.Rprofile <<'RPROFILE'
local({
  options(repos = c(CRAN = "https://packagemanager.posit.co/cran/__linux__/noble/latest"),
          HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(),
            paste(getRversion(), R.version["platform"], R.version["arch"], R.version["os"])),
          Ncpus = 4)
})
RPROFILE

# 3. R packages. `qs` is archived on CRAN for R 4.3, so caching uses arrow
#    (parquet). fitzRoy comes from CRAN (1.8.0); the live workflow installs
#    github::jimmyday12/fitzRoy, which is not needed for model v2.
Rscript -e 'install.packages(c("tidyverse", "fitzRoy", "here", "arrow", "testthat",
                               "lubridate", "jsonlite", "httr", "cli",
                               "tibbletime", "elo", "fst"))'

# 4. Phase 1 (residual ML layer): tidymodels, xgboost, glmnet; lightgbm and
#    bonsai for later experiments.
Rscript -e 'install.packages(c("tidymodels", "xgboost", "glmnet", "lightgbm", "bonsai"))'
