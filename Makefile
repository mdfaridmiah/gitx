# Developer entry points. `nix develop` provides every tool used here.

SHELL_FILES := gitx docs/gen-cli-reference test/helpers.bash $(wildcard test/stubs/*)
# A hanging test fails instead of stalling the run.
export BATS_TEST_TIMEOUT ?= 60
BATS_FILES := $(wildcard test/*.bats)

.PHONY: all lint fmt docs changelog test test-bash32 test-contract test-hm check

all: lint test

lint:
	shellcheck $(SHELL_FILES) $(BATS_FILES)
	shfmt -d $(SHELL_FILES) $(BATS_FILES)

# docs/cli.md is generated from gitx's help text.
docs:
	docs/gen-cli-reference

# CHANGELOG.md is generated from the conventional commits (cliff.toml).
changelog:
	git-cliff --config cliff.toml --output CHANGELOG.md

fmt:
	shfmt -w $(SHELL_FILES) $(BATS_FILES)

test:
	bats test/

# Stock macOS bash 3.2 (the oldest bash gitx supports).
test-bash32:
	GITX_TEST_BASH=/bin/bash bats test/

# Contract tests against the real gh/glab (installed, e.g. via nix develop).
test-contract:
	GITX_TEST_REAL_CLIS=1 bats test/contract.bats

# programs.gitx end to end with Home Manager's real activation (needs Nix).
test-hm:
	nix run .#e2e-home-manager

check:
	nix flake check -L
