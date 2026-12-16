#!/usr/bin/env bats
# No token ever leaks: every command, with --debug, in human and JSON mode,
# including error paths and the credential helper. Tokens of every backend
# (gh, keyring, tokenFile, Bitbucket over curl) are canaries.

bats_require_minimum_version 1.5.0

GH_TOKEN_CANARY="ghp_CANARYgithubtoken0123456789abcdefgh"
GL_TOKEN_CANARY="glpat-CANARYgitlabtoken012345"
BB_TOKEN_CANARY="ATATT3xFfGF0CANARYbitbucket0123456789"
TF_TOKEN_CANARY="CANARYtokenfilevalue0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GH_TOKEN_CANARY}" farid-acme 1001 repo -
  stub_token "${GL_TOKEN_CANARY}" fmiah 42 api "$(date_in_days 30)"
  stub_token "${BB_TOKEN_CANARY}" farid-c 77 - -
  stub_token "${TF_TOKEN_CANARY}" tf-user 88 api -
  fake_server_start
  gh_has_login github.com farid-acme "${GH_TOKEN_CANARY}" active
  printf '[host "bitbucket.org"]\n\tapiUrl = %s/2.0\n' "${FAKE_URL}" | write_user
  gitx --debug account add github work --login farid-acme 2>"${BATS_TEST_TMPDIR}/add.err"
  gitx --debug account add gitlab company --with-token <<<"${GL_TOKEN_CANARY}" 2>>"${BATS_TEST_TMPDIR}/add.err"
  gitx --debug account add bitbucket client --email c@example.com --with-token \
    <<<"${BB_TOKEN_CANARY}" 2>>"${BATS_TEST_TMPDIR}/add.err"
  mkdir -p "${HOME}/secrets"
  printf '%s\n' "${TF_TOKEN_CANARY}" >"${HOME}/secrets/tf"
  chmod 600 "${HOME}/secrets/tf"
  gitx --debug account add gitlab tf --no-login --token-file ~/secrets/tf 2>>"${BATS_TEST_TMPDIR}/add.err"
  gitx identity add work --name "Farid" --email f@acme.example
  gitx project rule add ~/rules --identity work --ssh-key ~/.ssh/k >/dev/null 2>&1
  gitx git setup --yes >/dev/null 2>&1
  make_repo "${HOME}/r" origin https://gitlab.com/fmiah/x.git
  cd "${HOME}/r" || return 1
  git config gitx.account company
}

teardown() {
  fake_server_stop
}

# refute_canaries <text> <what>
refute_canaries() {
  local c
  for c in "${GH_TOKEN_CANARY}" "${GL_TOKEN_CANARY}" "${BB_TOKEN_CANARY}" "${TF_TOKEN_CANARY}"; do
    if [[ $1 == *"${c}"* ]]; then
      printf 'token leaked in %s:\n%s\n' "$2" "$1" >&2
      return 1
    fi
  done
}

@test "no command prints a token, with --debug, in human or JSON mode" {
  local mode cmd
  refute_canaries "$(cat "${BATS_TEST_TMPDIR}/add.err")" "account add --debug"
  # as the shell integration runs `gitx gh use`: its stdout is shell code
  export GITX_SHELL_PATH=${PATH}
  for mode in "--debug" "--debug --json" "--debug --verbose"; do
    for cmd in "version" "config show" "config validate" "config path" \
      "account list" "account show company" "account current" \
      "auth status" "auth status work" "auth status client" "auth status tf" \
      "host list" "host show gitlab.com" "provider list" "provider show bitbucket" \
      "project show" "project detect" "project list" "project rule list" \
      "identity list" "identity show work" "ssh list" "git status" "git setup --dry-run" \
      "-a work gh api user" "glab api user" "-a client bb repo list" \
      "gh use work" "git use work" "bb use client" "glab use tf" "git use tf" "use --off" "shell init zsh" "shell setup zsh --dry-run"; do
      # shellcheck disable=SC2086 # word splitting of the command is intended
      run --separate-stderr gitx ${mode} ${cmd}
      refute_canaries "${output}" "stdout of: gitx ${mode} ${cmd}"
      refute_canaries "${stderr}" "stderr of: gitx ${mode} ${cmd}"
    done
  done
}

@test "error paths never print a token" {
  run --separate-stderr gitx --debug account add gitlab bad --with-token <<<"glpat-CANARYgitlabtoken012345-wrong"
  assert_status 3
  refute_contains "${stderr}" "glpat-CANARYgitlabtoken012345-wrong"
  run --separate-stderr gitx --debug --json auth login company --with-token <<<"${GH_TOKEN_CANARY}"
  assert_status 3
  refute_canaries "${output}${stderr}" "auth login with another user's token"
  chmod 644 "${HOME}/secrets/tf"
  run --separate-stderr gitx --debug auth status tf
  assert_status 3
  refute_canaries "${output}${stderr}" "tokenFile with loose permissions"
}

@test "the credential helper prints a token only as its protocol answer" {
  run --separate-stderr bash -c 'printf "protocol=https\nhost=gitlab.com\n" | GITX_DEBUG=1 gitx credential get'
  assert_success
  assert_equal "${output}" "username=fmiah
password=${GL_TOKEN_CANARY}"
  refute_canaries "${stderr}" "credential get stderr"
  for op in store erase; do
    run --separate-stderr bash -c "printf 'protocol=https\nhost=gitlab.com\nusername=fmiah\npassword=%s\n' '${GL_TOKEN_CANARY}' | GITX_DEBUG=1 gitx credential ${op}"
    assert_success
    refute_canaries "${output}${stderr}" "credential ${op}"
  done
}

@test "tokens never reach any process argument list or gitx's own files" {
  gitx -a work gh api user >/dev/null
  gitx glab api user >/dev/null
  gitx -a client bb repo list >/dev/null
  gitx auth status >/dev/null 2>&1 || true
  local f
  for f in "${STUB_STATE}"/*.argv; do
    refute_canaries "$(cat "${f}")" "argv log ${f##*/}"
  done
  refute_canaries "$(cat "${FAKE_DIR}/log")" "fake server log"
  refute_canaries "$(cat "${CFG_DIR}/config" "${CFG_DIR}/git/gitconfig" "${HOME}/.gitconfig" .git/config)" "config files"
  refute_canaries "$(find "${HOME}/.local/state" -type f -exec cat {} + 2>/dev/null)" "state files"
}
