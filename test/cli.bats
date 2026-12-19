#!/usr/bin/env bats
# CLI surface: dispatch, global flags, output modes, exit codes, completion.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
}

@test "version prints name, version and homepage" {
  run gitx version
  assert_success
  assert_contains "${output}" "gitx 0.1.0-dev (https://github.com/mdfaridmiah/gitx)"
}

@test "--version, --quiet and --json variants" {
  run gitx --version
  assert_success
  assert_contains "${output}" "gitx 0.1.0-dev"

  run gitx version --quiet
  assert_equal "${output}" "0.1.0-dev"

  run gitx version --json
  assert_success
  assert_equal "$(jq -r .version <<<"${output}")" "0.1.0-dev"
  assert_equal "$(jq -r .schemaVersion <<<"${output}")" "1"
}

@test "help lists only implemented commands" {
  run gitx help
  assert_success
  assert_contains "${output}" "account"
  assert_contains "${output}" "config"
  assert_contains "${output}" "completion"
  # hidden plumbing commands are not advertised
  refute_contains "${output}" $'\n  credential'
  assert_contains "${output}" $'\n  auth '

  run gitx
  assert_success
  assert_contains "${output}" "Usage: gitx"
}

@test "per-command help via help <cmd> and --help" {
  run gitx help config
  assert_success
  assert_contains "${output}" "Usage: gitx config"

  run gitx account --help
  assert_success
  assert_contains "${output}" "Usage: gitx account"
}

@test "unknown command exits 2 with a hint" {
  run --separate-stderr gitx frobnicate
  assert_status 2
  assert_contains "${stderr}" "unknown command 'frobnicate'"
  assert_contains "${stderr}" "hint: run: gitx help"
}

@test "errors are JSON on stderr with --json" {
  run --separate-stderr gitx frobnicate --json
  assert_status 2
  assert_equal "${output}" ""
  assert_equal "$(jq -r .error.code <<<"${stderr}")" "usage"
  assert_equal "$(jq -r .error.exit <<<"${stderr}")" "2"
  assert_equal "$(jq -r .error.hint <<<"${stderr}")" "run: gitx help"
}

@test "unknown global flag before the command is a usage error" {
  run --separate-stderr gitx --bogus version
  assert_status 2
  assert_contains "${stderr}" "unknown flag '--bogus'"
}

@test "--account requires a value" {
  run --separate-stderr gitx --account
  assert_status 2
  assert_contains "${stderr}" "needs an account alias"
}

@test "global flags are accepted after the command" {
  run gitx config path --json
  assert_success
  assert_equal "$(jq -r .config <<<"${output}")" "${HOME}/.config/gitx/config"
}

@test "config path honours XDG and GITX_CONFIG_DIR" {
  XDG_CONFIG_HOME="${HOME}/xdg" run gitx config path --quiet
  assert_equal "${output}" "${HOME}/xdg/gitx/config"

  GITX_CONFIG_DIR="${HOME}/custom" run gitx config path --quiet
  assert_equal "${output}" "${HOME}/custom/config"
}

@test "subcommands reject unexpected arguments" {
  run --separate-stderr gitx config path extra
  assert_status 2
  assert_contains "${stderr}" "takes no arguments"
}

@test "bash completion is valid bash and completes commands" {
  run gitx completion bash
  assert_success
  bash -n <<<"${output}"
  assert_contains "${output}" "complete -F _gitx gitx"
}

@test "bash completion completes subcommands after account and acc" {
  local script
  script=$(gitx completion bash)
  run bash -c "${script}"'
    for cmd in account acc; do
      COMP_WORDS=(gitx "${cmd}" re) COMP_CWORD=2 COMPREPLY=()
      _gitx
      printf "%s:%s\n" "${cmd}" "${COMPREPLY[*]}"
    done'
  assert_success
  assert_contains "${output}" "account:rename remove"
  assert_contains "${output}" "acc:rename remove"
}

@test "zsh completion is valid zsh" {
  if ! command -v zsh >/dev/null; then
    skip "zsh not installed"
  fi
  run gitx completion zsh
  assert_success
  zsh -n <<<"${output}"
  assert_contains "${output}" "#compdef gitx"
}

@test "completion for an unsupported shell exits 7" {
  run --separate-stderr gitx completion fish
  assert_status 7
}

@test "runs under the configured bash (3.2 on stock macOS in CI)" {
  run gitx version --json
  assert_success
  expected=$("${GITX_TEST_BASH}" -c 'printf %s "${BASH_VERSION}"')
  assert_equal "$(jq -r .bash <<<"${output}")" "${expected}"
}

@test "gitx is built from the current src/" {
  "${GITX_ROOT}/src/build" "${BATS_TEST_TMPDIR}/gitx"
  if ! diff -u "${GITX_ROOT}/gitx" "${BATS_TEST_TMPDIR}/gitx"; then
    echo "gitx is stale; run: make build" >&2
    return 1
  fi
}

@test "docs/cli.md is generated from the current help text" {
  cp -R "${GITX_ROOT}/gitx" "${GITX_ROOT}/docs" "${BATS_TEST_TMPDIR}/"
  "${BATS_TEST_TMPDIR}/docs/gen-cli-reference"
  if ! diff -u "${GITX_ROOT}/docs/cli.md" "${BATS_TEST_TMPDIR}/docs/cli.md"; then
    echo "docs/cli.md is stale; run: make docs" >&2
    return 1
  fi
}
