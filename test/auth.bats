#!/usr/bin/env bats
# Login, token health (expired, revoked, missing), logout, import from glab.

bats_require_minimum_version 1.5.0

GL_TOKEN="glpat-company-token-0123456789"
GL_OTHER="glpat-someone-else-0123456789"
GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"
BB_TOKEN="ATATT3xFfGF0clienttoken0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GL_TOKEN}" fmiah 42 api,read_user "$(date_in_days 90)"
  stub_token "${GL_OTHER}" mallory 666 api -
  stub_token "${GH_WORK}" farid-acme 1001 repo,read:org "$(date_in_days 3)"
  stub_token "${BB_TOKEN}" farid-c 77 - -
}

teardown() {
  fake_server_stop
}

# remove a token from the provider side (revocation)
revoke() {
  grep -v "^$1 " "${STUB_STATE}/tokens" >"${STUB_STATE}/tokens.new" || true
  mv "${STUB_STATE}/tokens.new" "${STUB_STATE}/tokens"
  if [[ -n ${FAKE_DIR:-} ]]; then
    fake_server_write_state
  fi
}

@test "re-login with a token of the same user succeeds" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  run gitx auth login company --with-token <<<"${GL_TOKEN}"
  assert_success
  assert_contains "${output}" "logged in: 'company' is fmiah on gitlab.com"
}

@test "re-login with another user's token is refused (ownership check)" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  run --separate-stderr gitx auth login company --with-token <<<"${GL_OTHER}"
  assert_status 3
  assert_contains "${stderr}" "this token belongs to 'mallory' on gitlab.com, but account 'company' is 'fmiah'"
  # the stored token is untouched
  assert_equal "$(cat "${STUB_STATE}/keychain/gitx.company")" "${GL_TOKEN}"
}

@test "auth login without an alias uses the account for this directory" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  make_repo "${HOME}/r" origin https://gitlab.com/fmiah/x.git
  cd "${HOME}/r"
  run gitx auth login --with-token <<<"${GL_TOKEN}"
  assert_success
  assert_contains "${output}" "'company'"
}

@test "status: healthy tokens show login, scopes and expiry" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  run gitx auth status
  assert_success
  assert_contains "${output}" "ALIAS"
  assert_contains "${output}" "company  gitlab.com  fmiah  ok"
  assert_contains "${output}" "expires in 90 days"
  assert_contains "${output}" "scopes: api, read_user"
}

@test "status: a token expiring within a week is flagged but not an error" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  gitx account add github work --login farid-acme
  run gitx auth status --json
  assert_success
  assert_equal "$(jq -r '.[0].status' <<<"${output}")" "expiring"
  assert_contains "$(jq -r '.[0].detail' <<<"${output}")" "expires in 3 days"
}

@test "status: a revoked token is invalid (exit 3)" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  revoke "${GL_TOKEN}"
  run gitx auth status company
  assert_status 3
  assert_contains "${output}" "invalid"
  assert_contains "${output}" "gitx auth login company"
}

@test "status: a missing credential is reported per account, others still checked" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  gitx account add gitlab spare --no-login
  run gitx auth status --json
  assert_status 3
  assert_equal "$(jq -r '[.[] | "\(.alias)=\(.status)"] | join(" ")' <<<"${output}")" \
    "company=ok spare=missing"
}

@test "status: tokenFile problems are reported as details, not crashes" {
  gitx account add gitlab company --no-login --token-file "~/missing-token"
  run gitx auth status --json
  assert_status 3
  assert_equal "$(jq -r '.[0].status' <<<"${output}")" "error"
  assert_contains "$(jq -r '.[0].detail' <<<"${output}")" "tokenFile does not exist"
}

@test "status: Bitbucket tokens are checked against the API; revocation is seen live" {
  fake_server_start
  printf '[host "bitbucket.org"]\n\tapiUrl = %s/2.0\n' "${FAKE_URL}" | write_user
  gitx account add bitbucket client --email c@example.com --with-token <<<"${BB_TOKEN}"
  run gitx auth status client
  assert_success
  revoke "${BB_TOKEN}"
  run gitx auth status client
  assert_status 3
}

@test "status: an unreachable provider is a network error (exit 6)" {
  printf '[host "bitbucket.org"]\n\tapiUrl = http://127.0.0.1:9/2.0\n' | write_user
  gitx account add bitbucket client --no-login --email c@example.com
  gitx_eval "cfg_ready; secret_set client '${BB_TOKEN}'"
  run gitx auth status client
  assert_status 6
  assert_contains "${output}" "error"
}

@test "logout deletes the token gitx stores; --purge also removes the account" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  run gitx auth logout company
  assert_success
  [[ ! -f ${STUB_STATE}/keychain/gitx.company ]]
  run gitx auth status company
  assert_status 3

  run gitx auth logout company --purge --yes
  assert_success
  run gitx account list --quiet
  assert_equal "${output}" ""
}

@test "logout of a gh-backed account leaves gh alone and says how to sign out there" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  gitx account add github work --login farid-acme
  run gitx auth logout work
  assert_success
  assert_contains "${output}" "gh auth logout --hostname github.com --user farid-acme"
  [[ -f ${STUB_STATE}/gh/github.com/farid-acme ]]
}

@test "import glab: copies glab's token after verifying it" {
  gitx account add gitlab company --no-login
  mkdir -p "${STUB_STATE}/glab"
  printf '%s\n' "${GL_TOKEN}" >"${STUB_STATE}/glab/gitlab.com"
  run gitx auth import glab company
  assert_success
  assert_contains "${output}" "imported glab's token for gitlab.com into 'company' (fmiah)"
  assert_equal "$(cat "${STUB_STATE}/keychain/gitx.company")" "${GL_TOKEN}"
}

@test "import glab: nothing to import is a not-found error" {
  gitx account add gitlab company --no-login
  run --separate-stderr gitx auth import glab company
  assert_status 5
  assert_contains "${stderr}" "glab has no token for gitlab.com"
}

@test "no command prints a token, even with --debug" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  gitx account add github work --login farid-acme
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  make_repo "${HOME}/r" origin https://gitlab.com/fmiah/x.git
  cd "${HOME}/r"
  local cmd
  for cmd in "account list" "account show company" "account current" "auth status" \
    "auth login company --with-token" "config show" "host list" "provider list" "glab mr list"; do
    # shellcheck disable=SC2086 # word splitting of the command is intended
    run --separate-stderr gitx --debug --json ${cmd} <<<"${GL_TOKEN}"
    refute_contains "${output}${stderr}" "${GL_TOKEN}"
    refute_contains "${output}${stderr}" "${GH_WORK}"
  done
}
