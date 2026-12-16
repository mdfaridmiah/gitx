#!/usr/bin/env bats
# The git credential helper: `gitx credential get|store|erase`, its live
# fallback to the user's other helpers, and real git clone/push through it.

bats_require_minimum_version 1.5.0

GL_COMPANY="glpat-company-token-0123456789"
GL_SPARE="glpat-spare-token-0123456789ab"
GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"
OTHER_TOKEN="other-helper-secret-0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GL_COMPANY}" fmiah 42 api -
  stub_token "${GL_SPARE}" spare 43 api -
}

teardown() {
  fake_server_stop
}

# cred <operation> <request line>...: run the helper like git does.
cred() {
  printf '%s\n' "${@:2}" | gitx credential "$1"
}

# Two GitLab accounts on gitlab.com: company (fmiah) and spare (spare).
two_gitlab_accounts() {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  gitx account add gitlab spare --with-token <<<"${GL_SPARE}"
}

# The user's own helper (standing in for osxkeychain), then gitx's wiring.
wire_with_other_helper() {
  git config --global credential.helper record
  gitx git setup --yes >/dev/null
}

record_log() {
  cat "${STUB_STATE}/record.log" 2>/dev/null || true
}

@test "get: answers with the only account for the host" {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" "username=fmiah
password=${GL_COMPANY}"
}

@test "get: GitHub accounts answer with gh's token for that user" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  gitx account add github work --login farid-acme
  run --separate-stderr cred get protocol=https host=github.com
  assert_success
  assert_equal "${output}" "username=farid-acme
password=${GH_WORK}"
}

@test "get: no answer for other hosts, other schemes, or http off loopback" {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  run --separate-stderr cred get protocol=https host=example.com
  assert_success
  assert_equal "${output}" ""
  run --separate-stderr cred get protocol=http host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  run --separate-stderr cred get protocol=https host=gitlab.com:8443
  assert_equal "${output}" ""
  run --separate-stderr cred get protocol=https "host=gitlab.com/evil"
  assert_equal "${output}" ""
}

@test "get: the project assignment picks the account; ambiguity gives no answer" {
  two_gitlab_accounts
  make_repo "${HOME}/r" origin https://gitlab.com/group/x.git
  cd "${HOME}/r"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  git config gitx.account spare
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=spare
password=${GL_SPARE}"
}

@test "get: the host default and the repository owner narrow it down" {
  two_gitlab_accounts
  make_repo "${HOME}/r" origin https://gitlab.com/group/x.git
  cd "${HOME}/r"
  run --separate-stderr cred get protocol=https host=gitlab.com path=spare/project.git
  assert_equal "${output}" "username=spare
password=${GL_SPARE}"
  gitx account use company
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=fmiah
password=${GL_COMPANY}"
}

@test "get: a username in the remote URL names the account" {
  two_gitlab_accounts
  run --separate-stderr cred get protocol=https host=gitlab.com username=spare
  assert_equal "${output}" "username=spare
password=${GL_SPARE}"
  run --separate-stderr cred get protocol=https host=gitlab.com username=SomeoneElse
  assert_success
  assert_equal "${output}" ""
  # token placeholders name nobody: resolve as usual and keep the username
  gitx account use spare
  run --separate-stderr cred get protocol=https host=gitlab.com username=oauth2
  assert_equal "${output}" "username=oauth2
password=${GL_SPARE}"
}

@test "get: GITX_ACCOUNT overrides, but only for its own host" {
  two_gitlab_accounts
  GITX_ACCOUNT=company run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=fmiah
password=${GL_COMPANY}"
  gh_has_login github.com farid-acme "${GH_WORK}"
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  gitx account add github work --login farid-acme
  GITX_ACCOUNT=company run --separate-stderr cred get protocol=https host=github.com
  assert_equal "${output}" "username=farid-acme
password=${GH_WORK}"
}

@test "get: during git clone, a directory rule matches the new clone's path" {
  two_gitlab_accounts
  printf '[rule "work"]\n\tpath = ~/work\n\taccount = spare\n' >>"${CFG_DIR}/config"
  mkdir -p "${HOME}/work/new/.git"
  # git runs helpers from the parent directory with GIT_DIR set
  GIT_DIR="${HOME}/work/new/.git" run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=spare
password=${GL_SPARE}"
}

@test "get: an account without a stored token gives no answer and a hint" {
  gitx account add gitlab company --no-login
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  assert_contains "${stderr}" "gitx auth login company"
}

@test "requests with NUL or CR are refused" {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  run --separate-stderr bash -c 'printf "protocol=https\nhost=gitlab.com\r\n" | "$1" credential get' _ gitx
  assert_status 2
  assert_equal "${output}" ""
  run --separate-stderr bash -c 'printf "protocol=https\nhost=gitlab.com\0evil.com\n" | "$1" credential get' _ gitx
  assert_status 2
  assert_equal "${output}" ""
}

@test "unknown operations are ignored; a nested call never answers" {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  run --separate-stderr cred capability protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  GITX_CREDENTIAL_FALLBACK=1 run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
}

@test "fallback: other helpers answer when gitx has none, and store only their own" {
  two_gitlab_accounts
  wire_with_other_helper
  printf 'username=someone\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  # ambiguous here: gitx gives no answer, so the user's helper is asked
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" "username=someone
password=${OTHER_TOKEN}"
  assert_contains "$(record_log)" "get protocol=https host=gitlab.com"
  # git then asks every helper to store it: forwarded, since it is not gitx's
  run --separate-stderr cred store protocol=https host=gitlab.com username=someone "password=${OTHER_TOKEN}"
  assert_success
  assert_contains "$(record_log)" "store protocol=https host=gitlab.com username=someone password=${OTHER_TOKEN}"
}

@test "fallback: a token gitx served is never shown to the other helpers" {
  two_gitlab_accounts
  wire_with_other_helper
  gitx account use company
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=fmiah
password=${GL_COMPANY}"
  run --separate-stderr cred store protocol=https host=gitlab.com username=fmiah "password=${GL_COMPANY}"
  assert_success
  run --separate-stderr cred erase protocol=https host=gitlab.com username=fmiah "password=${GL_COMPANY}"
  assert_success
  assert_equal "$(record_log)" ""
}

@test "fallback: an account gitx picked but cannot load is never answered as another" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  gitx account add github work --login farid-acme
  wire_with_other_helper
  # gh cannot run (a tool started git with a minimal PATH): no token for work
  printf 'username=petya\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  PATH=$(path_without gh) run --separate-stderr cred get protocol=https host=github.com
  assert_success
  assert_equal "${output}" ""
  assert_contains "${stderr}" "a credential helper answered for 'petya', not 'work''s login 'farid-acme'; ignoring it"
  # the other helper was asked for work's login only
  assert_contains "$(record_log)" "get protocol=https host=github.com username=farid-acme"
  # a credential the other helper holds for that same login is fine
  printf 'username=farid-acme\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  PATH=$(path_without gh) run --separate-stderr cred get protocol=https host=github.com
  assert_equal "${output}" "username=farid-acme
password=${OTHER_TOKEN}"
}

@test "git with a minimal PATH: gitx finds gh in the usual places, after PATH" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  gitx account add github work --login farid-acme
  gitx git setup --yes >/dev/null
  mkdir -p "${BATS_TEST_TMPDIR}/usual"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "${GITX_ROOT}/test/stubs/gh" >"${BATS_TEST_TMPDIR}/usual/gh"
  chmod +x "${BATS_TEST_TMPDIR}/usual/gh"
  # neither gitx nor gh on git's PATH (as Homebrew runs git); gh in a usual place
  minimal=$(PATH=$(path_without gh) path_without gitx)
  run bash -c 'printf "protocol=https\nhost=github.com\n\n" | GITX_FALLBACK_PATH="$1" PATH="$2" GIT_TERMINAL_PROMPT=0 git credential fill' _ \
    "${BATS_TEST_TMPDIR}/usual" "${minimal}"
  assert_success
  assert_contains "${output}" "username=farid-acme"
  assert_contains "${output}" "password=${GH_WORK}"
  # nowhere to be found: no answer, never another account
  run bash -c 'printf "protocol=https\nhost=github.com\n\n" | PATH="$1" GIT_TERMINAL_PROMPT=0 git credential fill' _ "${minimal}"
  assert_failure
  refute_contains "${output}" "password="
}

@test "fallback: an account whose git username names no account gets no fallback" {
  gitx account add gitlab company --no-login
  wire_with_other_helper
  printf 'username=oauth2\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  assert_contains "${stderr}" "gitx auth login company"
  assert_equal "$(record_log)" ""
}

@test "fallback: gitx.helperFallback = before asks the other helpers first" {
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  wire_with_other_helper
  git config --file "${CFG_DIR}/config" gitx.helperFallback before
  printf 'username=someone\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=someone
password=${OTHER_TOKEN}"
  rm "${STUB_STATE}/record.answer"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_equal "${output}" "username=fmiah
password=${GL_COMPANY}"
}

@test "fallback: gitx.helperFallback = off never runs other helpers" {
  two_gitlab_accounts
  wire_with_other_helper
  git config --file "${CFG_DIR}/config" gitx.helperFallback off
  printf 'username=someone\npassword=%s\n' "${OTHER_TOKEN}" >"${STUB_STATE}/record.answer"
  run --separate-stderr cred get protocol=https host=gitlab.com
  assert_success
  assert_equal "${output}" ""
  assert_equal "$(record_log)" ""
}

@test "fallback: gitx runs exactly the helpers git would have run, in git's order" {
  two_gitlab_accounts
  local log='"${STUB_STATE}/order"'
  git config --global --add credential.helper "!f() { echo generic >>${log}; }; f"
  git config --global --add credential.https://gitlab.com.helper "!f() { echo host >>${log}; }; f"
  git config --global --add credential.https://*.example.com.helper "!f() { echo wildcard >>${log}; }; f"
  git config --global --add credential.https://gitlab.com/some/path.helper "!f() { echo path >>${log}; }; f"
  git config --global --add credential.https://other@gitlab.com.helper "!f() { echo user >>${log}; }; f"
  # what git itself runs before gitx is wired in
  printf 'protocol=https\nhost=gitlab.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >/dev/null 2>&1 || true
  expected=$(cat "${STUB_STATE}/order")
  rm "${STUB_STATE}/order"
  assert_equal "${expected}" "generic
host"
  gitx git setup --yes >/dev/null
  # two accounts and no repository: gitx has no answer, so it runs the same
  # helpers itself, in the same order (git itself now runs only gitx)
  printf 'protocol=https\nhost=gitlab.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill >/dev/null 2>&1 || true
  assert_equal "$(cat "${STUB_STATE}/order")" "${expected}"
  run gitx --json git status
  assert_equal "$(jq -c '.hosts[0] | [.gitx, .gitHelpers, (.fallback | length)]' <<<"${output}")" '[true,[],2]'
}

# --- real git against a local smart-HTTP server ---------------------------------

# A self-hosted GitLab at the fake server, accounts alice and bob, a bare repo
# both may push to, and gitx wired into git next to the user's own helper.
server_with_accounts() {
  stub_token glpat-alice-token-0123456789 alice 1 api -
  stub_token glpat-bob-token-0123456789ab bob 2 api -
  export FAKE_REPOS="proj:alice,bob"
  fake_server_start
  git init -q --bare "${FAKE_DIR}/git/proj.git"
  gitx host add gitlab "${FAKE_URL}" --id lab >/dev/null
  gitx account add lab alice --with-token <<<"glpat-alice-token-0123456789"
  gitx account add lab bob --with-token <<<"glpat-bob-token-0123456789ab"
  wire_with_other_helper
  export GIT_TERMINAL_PROMPT=0
}

push_log() {
  grep '/git/proj' "${FAKE_DIR}/log" || true
}

@test "push: git push authenticates as the repository's account" {
  server_with_accounts
  make_repo "${HOME}/r" origin "${FAKE_URL}/git/proj.git"
  cd "${HOME}/r"
  git commit -q --allow-empty -m one
  git config gitx.account bob
  run git push -q origin HEAD:main
  assert_success
  assert_contains "$(push_log)" "POST /git/proj bob"
  refute_contains "$(push_log)" "alice"
  # the user's helper was never asked, and never stored bob's token
  assert_equal "$(record_log)" ""
}

@test "clone: a directory rule's account clones into its directory" {
  server_with_accounts
  printf '[rule "alice-dir"]\n\tpath = ~/alice\n\taccount = alice\n' >>"${CFG_DIR}/config"
  mkdir -p "${HOME}/alice"
  cd "${HOME}/alice"
  run git clone -q "${FAKE_URL}/git/proj.git" proj
  assert_success
  assert_contains "$(push_log)" "/git/proj alice"
  refute_contains "$(push_log)" "bob"
}

@test "push: a rejected token is recorded for auth status; other helpers stay out of it" {
  server_with_accounts
  make_repo "${HOME}/r" origin "${FAKE_URL}/git/proj.git"
  cd "${HOME}/r"
  git commit -q --allow-empty -m one
  git config gitx.account bob
  # bob's token is valid, but the server refuses it for this repository
  FAKE_REPOS="proj:alice" fake_server_write_state
  run git push -q origin HEAD:main
  assert_failure
  assert_contains "${output}" "rejected the token of account 'bob'; log in again with: gitx auth login bob"
  run gitx auth status bob
  assert_status 3
  assert_contains "${output}" "git rejected it at"
  # once git succeeds with the token again, the mark is cleared
  fake_server_write_state
  run git push -q origin HEAD:main
  assert_success
  run gitx auth status bob
  assert_success
  assert_equal "$(record_log)" ""
}

@test "push: without an account for the repository, the user's helper still works" {
  server_with_accounts
  make_repo "${HOME}/r" origin "${FAKE_URL}/git/proj.git"
  cd "${HOME}/r"
  git commit -q --allow-empty -m one
  # carol is no gitx account; the user's own helper knows her token
  stub_token carol-token-0123456789abcdef carol 3 - -
  FAKE_REPOS="proj:alice,bob,carol" fake_server_write_state
  printf 'username=carol\npassword=carol-token-0123456789abcdef\n' >"${STUB_STATE}/record.answer"
  run git push -q origin HEAD:main
  assert_success
  assert_contains "$(push_log)" "POST /git/proj carol"
  assert_contains "$(record_log)" "get "
  assert_contains "$(record_log)" "store protocol=http host=127.0.0.1:${FAKE_PORT} username=carol"
}
