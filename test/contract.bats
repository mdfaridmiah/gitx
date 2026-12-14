#!/usr/bin/env bats
# Contract tests against the REAL provider CLIs (not the stubs), so changes in
# their flags, env handling or output are caught. Opt-in: GITX_TEST_REAL_CLIS=1
# (nix flake check enables it). They talk only to the local fake server.

bats_require_minimum_version 1.5.0

GL_TOKEN="glpat-company-token-0123456789"

setup() {
  load helpers
  if [[ ${GITX_TEST_REAL_CLIS:-} != 1 ]]; then
    skip "set GITX_TEST_REAL_CLIS=1 to test against the real gh/glab"
  fi
  REAL_PATH=${PATH}
  gitx_sandbox
  # the real CLIs, not the stubs
  export PATH=${REAL_PATH}
  export GITX_KEYRING=none GH_NO_UPDATE_NOTIFIER=1
  printf '[gitx]\n\tcredentialStore = file\n' | write_user
  stub_token "${GL_TOKEN}" fmiah 42 api,read_user "$(date_in_days 30)"
}

teardown() {
  fake_server_stop
}

real_glab() {
  if ! command -v glab >/dev/null; then
    skip "glab is not installed"
  fi
  fake_server_start
  export GLAB_CONFIG_DIR="${HOME}/glab"
  mkdir -p "${GLAB_CONFIG_DIR}"
  # no update checks (no network); glab uses https unless told otherwise per
  # host, and the fake server is http.
  glab config set --global check_update false >/dev/null
  glab config set --global api_protocol http --host "127.0.0.1:${FAKE_PORT}" >/dev/null
  gitx host add gitlab "${FAKE_URL}" --id fake >/dev/null
}

@test "real glab: account add verifies the token via 'glab api user'" {
  real_glab
  run gitx account add fake company --with-token <<<"${GL_TOKEN}"
  assert_success
  assert_contains "${output}" "fmiah"
  assert_contains "$(cat "${FAKE_DIR}/log")" "GET /api/v4/user fmiah"
}

@test "real glab: a rejected token is classified as an auth error" {
  real_glab
  run --separate-stderr gitx account add fake company --with-token <<<"glpat-wrong-wrong-wrong-0000"
  assert_status 3
}

@test "real glab: auth status reads scopes and expiry from personal_access_tokens/self" {
  real_glab
  gitx account add fake company --with-token <<<"${GL_TOKEN}"
  run gitx auth status company --json
  assert_success
  assert_equal "$(jq -r '.[0].status' <<<"${output}")" "ok"
  assert_contains "$(jq -r '.[0].detail' <<<"${output}")" "expires in 30 days"
  assert_contains "$(jq -r '.[0].detail' <<<"${output}")" "scopes: api, read_user"
}

@test "real glab: import glab reads the token glab stored" {
  real_glab
  printf '%s' "${GL_TOKEN}" | glab auth login --hostname "127.0.0.1:${FAKE_PORT}" --api-protocol http --stdin >/dev/null 2>&1
  gitx account add fake company --no-login
  run gitx auth import glab company
  assert_success
  assert_contains "${output}" "(fmiah)"
}

@test "real glab: gitx glab runs glab as the account" {
  real_glab
  gitx account add fake company --with-token <<<"${GL_TOKEN}"
  run gitx -a company glab api user
  assert_success
  assert_equal "$(jq -r .username <<<"${output}")" "fmiah"
}

@test "real gh: auth status --json hosts is parseable without any login" {
  if ! command -v gh >/dev/null; then
    skip "gh is not installed"
  fi
  export GH_CONFIG_DIR="${HOME}/gh"
  run gitx_eval 'auth__gh_active github.com; echo "[done]"'
  assert_success
  assert_equal "${output}" "[done]"
}
