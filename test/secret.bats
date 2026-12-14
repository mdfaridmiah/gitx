#!/usr/bin/env bats
# Credential storage backends. Tokens must never reach an external argv.

bats_require_minimum_version 1.5.0

CANARY="canary-token-value-0123456789"

setup() {
  load helpers
  gitx_sandbox
}

# account_with <gitx-section-line> <account-line>
account_with() {
  printf '[gitx]\n\tschemaVersion = 1\n\t%s\n[account "acct"]\n\thost = gitlab.com\n\tlogin = me\n\t%s\n' \
    "$1" "$2" | write_user
}

roundtrip() {
  gitx_eval "
    cfg_ready
    secret_set acct '${CANARY}'
    secret_get acct tok
    printf 'got=%s\n' \"\${tok}\"
    secret_delete acct
    rc=0
    secret_get acct tok || rc=\$?
    printf 'after-delete=%s rc=%s\n' \"\${tok}\" \"\${rc}\""
}

private_token_file() {
  mkdir -p "$(dirname "$1")"
  printf '%s' "${CANARY}" >"$1"
  chmod 600 "$1"
}

@test "keyring: macOS Keychain via security -i keeps the token out of argv" {
  account_with "" ""
  GITX_KEYRING=macos run roundtrip
  assert_success
  assert_contains "${output}" "got=${CANARY}"
  assert_contains "${output}" "after-delete= rc=3"
  argv=$(cat "${STUB_STATE}/security.argv")
  refute_contains "${argv}" "${CANARY}"
  hex=$(printf '%s' "${CANARY}" | od -An -v -tx1 | tr -d ' \n')
  refute_contains "${argv}" "${hex}"
}

@test "keyring: Secret Service via secret-tool keeps the token out of argv" {
  account_with "" ""
  GITX_KEYRING=secret-service run roundtrip
  assert_success
  assert_contains "${output}" "got=${CANARY}"
  assert_contains "${output}" "after-delete= rc=3"
  refute_contains "$(cat "${STUB_STATE}/secret-tool.argv")" "${CANARY}"
}

@test "keyring: items are keyed by the stable account id" {
  account_with "" "id = acc-1234"
  GITX_KEYRING=macos run gitx_eval "cfg_ready; secret_set acct '${CANARY}'"
  assert_success
  [[ -f ${STUB_STATE}/keychain/gitx.acc-1234 ]]
}

@test "no keyring available: refuse and explain the options" {
  account_with "" ""
  run --separate-stderr gitx_eval "cfg_ready; secret_set acct '${CANARY}'"
  assert_status 3
  assert_contains "${stderr}" "no OS keyring available"
  assert_contains "${stderr}" "tokenFile"
  assert_contains "${stderr}" "credentialStore file"
}

@test "opt-in file store: private files, round trip" {
  account_with "credentialStore = file" ""
  run roundtrip
  assert_success
  assert_contains "${output}" "got=${CANARY}"
  assert_contains "${output}" "after-delete= rc=3"

  run gitx_eval "cfg_ready; secret_set acct '${CANARY}'"
  assert_success
  dir="${HOME}/.local/share/gitx/credentials"
  assert_equal "$(gitx_fn util_file_mode "${dir}")" "700"
  assert_equal "$(gitx_fn util_file_mode "${dir}/acct")" "600"
  refute_contains "$(cat "${CFG_DIR}/config")" "${CANARY}"
}

@test "tokenFile: reads a private file and trims the trailing newline / CR" {
  mkdir -p "${HOME}/secrets"
  printf '%s\r\n' "${CANARY}" >"${HOME}/secrets/tok"
  chmod 600 "${HOME}/secrets/tok"
  account_with "" "tokenFile = ~/secrets/tok"
  run gitx_eval 'cfg_ready; secret_get acct tok; printf "[%s]\n" "${tok}"'
  assert_success
  assert_equal "${output}" "[${CANARY}]"
}

@test "tokenFile: follows symlinks (sops-nix layout)" {
  private_token_file "${HOME}/secrets.d/1/tok"
  ln -s secrets.d/1 "${HOME}/secrets"
  account_with "" "tokenFile = ~/secrets/tok"
  run gitx_eval 'cfg_ready; secret_get acct tok; printf "%s\n" "${tok}"'
  assert_success
  assert_equal "${output}" "${CANARY}"
}

@test "tokenFile: rejects files readable by group or others" {
  private_token_file "${HOME}/tok"
  chmod 640 "${HOME}/tok"
  account_with "" "tokenFile = ~/tok"
  run --separate-stderr gitx_eval 'cfg_ready; secret_get acct tok'
  assert_status 3
  assert_contains "${stderr}" "accessible by other users (mode 640)"
  assert_contains "${stderr}" "chmod 600"
}

@test "tokenFile: rejects paths inside the Nix store" {
  export NIX_STORE="${HOME}/fake-store"
  private_token_file "${NIX_STORE}/abc-secret/tok"
  ln -s "${NIX_STORE}/abc-secret/tok" "${HOME}/tok-link"
  account_with "" "tokenFile = ~/tok-link"
  run --separate-stderr gitx_eval 'cfg_ready; secret_get acct tok'
  assert_status 8
  assert_contains "${stderr}" "resolves into the Nix store"
}

@test "tokenFile: a missing file is an auth error with a hint" {
  account_with "" "tokenFile = ~/nope"
  run --separate-stderr gitx_eval 'cfg_ready; secret_get acct tok'
  assert_status 3
  assert_contains "${stderr}" "tokenFile does not exist"
  assert_contains "${stderr}" "sops-nix"
}

@test "tokenFile: a file with more than one token is rejected" {
  printf 'one two\n' >"${HOME}/two"
  chmod 600 "${HOME}/two"
  account_with "" "tokenFile = ~/two"
  run --separate-stderr gitx_eval 'cfg_ready; secret_get acct tok'
  assert_status 3
  assert_contains "${stderr}" "exactly one token"
}

@test "tokenFile accounts are read-only to gitx" {
  account_with "" "tokenFile = /run/secrets/tok"
  run --separate-stderr gitx_eval "cfg_ready; secret_set acct '${CANARY}'"
  assert_status 2
  assert_contains "${stderr}" "gitx does not store it"
}

@test "gh: GitHub accounts read the token of the right gh user" {
  printf '[account "work"]\n\thost = github.com\n\tlogin = farid-acme\n' | write_user
  mkdir -p "${STUB_STATE}/gh/github.com"
  printf '%s' "${CANARY}" >"${STUB_STATE}/gh/github.com/farid-acme"
  run gitx_eval 'cfg_ready; secret_get work tok; printf "%s\n" "${tok}"'
  assert_success
  assert_equal "${output}" "${CANARY}"
  assert_contains "$(cat "${STUB_STATE}/gh.argv")" "auth token --hostname github.com --user farid-acme"
}

@test "gh: a missing gh login is an auth result, not a crash" {
  printf '[account "work"]\n\thost = github.com\n\tlogin = farid-acme\n' | write_user
  run gitx_eval 'cfg_ready; rc=0; secret_get work tok || rc=$?; echo "rc=${rc}"'
  assert_success
  assert_equal "${output}" "rc=3"
}

@test "loaded tokens are redacted from debug output" {
  private_token_file "${HOME}/secrets/tok"
  account_with "" "tokenFile = ~/secrets/tok"
  run --separate-stderr gitx_eval 'OPT_DEBUG=1; cfg_ready; secret_get acct tok; log_debug "value ${tok}"'
  assert_success
  refute_contains "${stderr}" "${CANARY}"
  assert_contains "${stderr}" "value [REDACTED]"
}

@test "real macOS Keychain round trip (opt-in: GITX_TEST_REAL_KEYRING=1)" {
  if [[ ${GITX_TEST_REAL_KEYRING:-} != 1 || $(uname -s) != Darwin ]]; then
    skip "set GITX_TEST_REAL_KEYRING=1 on macOS to use the real Keychain"
  fi
  id="gitx-test-$$-${RANDOM}"
  account_with "" "id = ${id}"
  real_security="${BATS_TEST_TMPDIR}/real-security"
  printf '#!/bin/sh\nHOME=%s exec /usr/bin/security "$@"\n' "'${GITX_REAL_HOME}'" >"${real_security}"
  chmod +x "${real_security}"
  GITX_KEYRING=macos GITX_SECURITY_BIN=${real_security} run roundtrip
  GITX_SECURITY_BIN=${real_security} gitx_fn secret__macos_delete "${id}"
  assert_success
  assert_contains "${output}" "got=${CANARY}"
  assert_contains "${output}" "after-delete= rc=3"
}
