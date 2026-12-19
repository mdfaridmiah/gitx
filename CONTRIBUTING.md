# Contributing to gitx

Thanks for helping. gitx manages credentials, so correctness and safety come
before features: every change keeps the tests, lint and security rules green.

## Setup

Everything you need comes from the Nix dev shell:

```sh
nix develop      # bash, bats, shellcheck, shfmt, jq, git, gh, glab, git-cliff, ...
```

Without Nix, install bash, git (2.30+), jq, curl, bats-core, shellcheck,
shfmt, python3 and OpenSSH yourself.

## Checks

| Command | What it runs |
|---|---|
| `make build` | build `gitx` from `src/` (`make lint`, `test` and `docs` build first) |
| `make lint` | shellcheck on `gitx`, `shfmt -d` on `src/`, and both on test helpers, stubs and tests |
| `make test` | the bats suite (bash 5 in the dev shell) |
| `make test-bash32` | the suite under stock macOS `/bin/bash` 3.2, the oldest bash gitx supports |
| `make test-contract` | contract tests against the real gh and glab |
| `make test-hm` | `programs.gitx` end to end with Home Manager's real activation |
| `nix flake check` | lint, package build, tests, Home Manager module checks, Nix formatting |
| `make docs` | regenerate `docs/cli.md` from `gitx help` |
| `make changelog` | regenerate `CHANGELOG.md` from the commit history |

A change is ready when `make lint test test-bash32` and `nix flake check` pass.
CI runs the same on Ubuntu and macOS.

## Where things are

- `src/` is the program, in files by layer: `core/` (`util_ log_ err_ run_
  prompt_ out_`), `config/` (`cfg_ host_ account_ secret_`), `providers/` (one
  file per provider), `auth.bash`, `resolve.bash`, `git/` (`git_ cred_ gitcfg_
  block_ project_ ssh_`), `commands/` (one file per command, with its help
  text), `sources/` (`gitx <source> use`), `cli/` and `main.bash`. The rules at
  the top of `src/gitx.bash` apply to every line.
- `gitx` is generated from them by `src/build` (`make build`): one file, so
  every install channel ships one script. Never edit it by hand; a test fails
  when it is stale. A new file in `src/` goes into the list in `src/build`.
- `test/*.bats` are the tests, one file per area; `test/stubs/` fake gh, glab,
  twg, ssh, security and secret-tool; `test/support/fake_server.py` is a local
  Git hosting server (APIs and smart HTTP) for real `git push` tests.
- `nix/package.nix`, `nix/hm-module.nix` and `nix/tests/` are the package, the
  Home Manager module and its checks.
- `docs/architecture.md` explains the design and its decisions. Read the parts
  you touch first.

## Rules for the script

- **bash 3.2:** no associative arrays, `mapfile`, `${var,,}`, `declare -n`,
  `|&` or negative indices. Expand possibly empty arrays as
  `${arr[@]+"${arr[@]}"}`. `errexit` does not reach into `$(...)` on bash 3.2,
  so follow a command substitution that may fail with `|| return $?`.
- **Secrets:** never `set -x`, `eval` or `source` of data. Tokens go to other
  programs only through their environment or stdin, never their arguments.
  Every message goes through `log_*` / `err_report`, which redact them.
  `test/leak.bats` must stay green.
- **No silent wrong account:** when unsure, gitx reports the ambiguity (CLI) or
  answers nothing (credential helper). It never guesses.
- **Your files are the user's:** gitx changes them only with consent, a backup
  and an exact undo, and never writes `/nix/store` paths into them.
- **Output:** human text, `--json` (built with `jq`) and `--quiet` for every
  command; errors use the documented exit codes.

## Tests

Every behavior change comes with a test, and every bug fix with a test that
failed before the fix. Prefer end-to-end tests that run gitx the way a user
does (`gitx …`, real `git`, the fake server) over testing internal functions.
Tests must not depend on the machine: they run in a sandboxed `HOME` with
`GIT_CONFIG_NOSYSTEM`, and never touch real credentials or the network.

## Documentation

- `docs/cli.md` is generated from the help text: change the help (`help_<topic>`
  in `src/`), then run `make docs`. A test fails when the file is stale.
- `CHANGELOG.md` is generated from commits; never edit it by hand.
- Update `docs/multiple-accounts.md`, `docs/configuration.md`,
  `docs/security.md` or `docs/troubleshooting.md` when behavior they describe
  changes, and record design decisions in `docs/architecture.md`.

## Commits

Use [Conventional Commits](https://www.conventionalcommits.org): the changelog
is built from them.

```
type(scope): short imperative subject under 60 characters

- what changed
- why
```

Types: `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `build`, `ci`, `ops`,
`chore`, `style`, `revert`. The scope is the area, e.g. `credential`, `ssh`,
`hm-module`. Mark breaking changes with `!` (`feat(config)!: ...`). `feat`,
`fix`, `perf`, `refactor`, `revert` and `docs` appear in the changelog; the
rest do not.

## Reporting security issues

Do not open a public issue. Use GitHub's
[private vulnerability reporting](https://github.com/mdfaridmiah/gitx/security/advisories/new);
see [docs/security.md](docs/security.md).
