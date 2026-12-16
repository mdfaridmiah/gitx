# Developer entry points. `nix develop` provides every tool used here.

SHELL_FILES := gitx src/build docs/gen-cli-reference test/helpers.bash $(wildcard test/stubs/*)
# Parts of gitx: formatted one by one, linted as the whole gitx.
SRC_FILES := $(shell find src -name '*.bash' | LC_ALL=C sort)
# A hanging test fails instead of stalling the run.
export BATS_TEST_TIMEOUT ?= 60
BATS_FILES := $(wildcard test/*.bats)

.PHONY: all build lint fmt docs changelog test test-bash32 test-contract test-hm check

all: lint test

# gitx is generated from src/ (committed, so every install channel ships one
# file); test/cli.bats fails when it is stale.
build:
	src/build

lint: build
	shellcheck $(SHELL_FILES) $(BATS_FILES)
	shfmt -d $(SHELL_FILES) $(SRC_FILES) $(BATS_FILES)

# docs/cli.md is generated from gitx's help text.
docs: build
	docs/gen-cli-reference

# CHANGELOG.md is generated from the conventional commits (cliff.toml).
changelog:
	git-cliff --config cliff.toml --output CHANGELOG.md

fmt:
	shfmt -w $(SRC_FILES) $(filter-out gitx,$(SHELL_FILES)) $(BATS_FILES)
	src/build

test: build
	bats test/

# Stock macOS bash 3.2 (the oldest bash gitx supports).
test-bash32: build
	GITX_TEST_BASH=/bin/bash bats test/

# Contract tests against the real gh/glab (installed, e.g. via nix develop).
test-contract: build
	GITX_TEST_REAL_CLIS=1 bats test/contract.bats

# programs.gitx end to end with Home Manager's real activation (needs Nix).
test-hm:
	nix run .#e2e-home-manager

check:
	nix flake check -L
