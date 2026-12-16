#!/usr/bin/env bash
#
# gitx - one CLI for multiple Git hosting accounts.
# https://github.com/mdfaridmiah/gitx
# SPDX-License-Identifier: MIT
#
# Compatibility: bash >= 3.2 (stock macOS). Do not use associative arrays,
# mapfile/readarray, ${var,,}, ${var^^}, declare -n, |&, or negative array
# indices. Expand possibly-empty arrays as ${arr[@]+"${arr[@]}"} (set -u).
# errexit is NOT inherited by $(...) in bash 3.2 (no inherit_errexit), so a
# command substitution that calls a function which may fail or die must be
# followed by an explicit `|| return $?` (or be checked with if).
#
# Security rules (see docs/architecture.md, "Security model"):
#   - never `set -x`, never `eval`, never `source` data files
#   - secrets never appear in argv of external commands; use stdin or env
#   - every log line goes through log_scrub
#
# Layout (src/), inner layers first; src/build joins the files into gitx:
#   core/      util_ log_ err_ run_ prompt_ out_ self_
#   config/    cfg_ host_ account_ secret_
#   providers/ provider_ and one file per provider
#   auth.bash resolve.bash, git/ (git_ cred_ gitcfg_ block_ project_ ssh_)
#   commands/  one file per command; sources/ gitx <source> use; cli/; main

GITX_VERSION="0.1.0-dev"
GITX_SCHEMA_VERSION=1
GITX_KEYRING_SERVICE="gitx"
GITX_HOMEPAGE="https://github.com/mdfaridmiah/gitx"

# Exit codes are a documented contract; not every code is used by every build.
# shellcheck disable=SC2034
EX_OK=0
EX_ERROR=1
EX_USAGE=2
EX_AUTH=3
EX_AMBIGUOUS=4
EX_NOTFOUND=5
EX_NETWORK=6
EX_UNSUPPORTED=7
EX_CONFIG=8
EX_INTERRUPTED=130

# Global options, set once by cli_parse_args.
OPT_ACCOUNT=""
# Set when gitx runs as a launcher of gitx use (see main).
GITX_LAUNCHED_AS=""
OPT_JSON=0
OPT_QUIET=0
OPT_VERBOSE=0
OPT_DEBUG=0
OPT_NO_INPUT=0
OPT_COLOR="auto"
OPT_YES=0

# Scratch return register for functions that avoid subshells.
REPLY=""

# The name gitx was started as (an alias such as "gx" when run through one).
# Help, hints and messages show it; anything that names the program itself
# (git's "gitx credential", ~/.config/gitx, gitx.* keys) stays "gitx".
GITX_PROG="gitx"
# Commands whose name follows the program name in user-facing text.
GITX_SUBCOMMANDS="account|auth|host|provider|project|identity|ssh|git|gh|glab|bb|exec|config|doctor|completion|version|help|alias|use|shell"
