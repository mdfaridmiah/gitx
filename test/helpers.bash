# Shared bats helpers: sandboxed HOME, stubs on PATH, small assertions.
# shellcheck shell=bash

GITX_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd -P)"
GITX="${GITX_ROOT}/gitx"
# Which bash runs gitx under test. CI sets this to /bin/bash on macOS (3.2).
GITX_TEST_BASH=${GITX_TEST_BASH:-bash}

# Isolate every test: fresh HOME, no system/global git config, stubs first.
gitx_sandbox() {
  # The real Keychain test needs the real HOME (macOS locates the login
  # keychain through ~/Library); everything else uses the sandbox.
  GITX_REAL_HOME=${GITX_REAL_HOME:-${HOME}}
  export GITX_REAL_HOME
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_DATA_HOME GITX_CONFIG_DIR GITX_ACCOUNT \
    NO_COLOR DBUS_SESSION_BUS_ADDRESS NIX_STORE SSH_AUTH_SOCK SSH_AGENT_PID
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL="${HOME}/.gitconfig"
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
  # git runs `!gitx credential` through PATH: point it at the gitx under test.
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\n# gitx under test: one CLI for multiple Git hosting accounts\nexec "%s" "%s" "$@"\n' \
    "${GITX_TEST_BASH}" "${GITX}" >"${BATS_TEST_TMPDIR}/bin/gitx"
  chmod +x "${BATS_TEST_TMPDIR}/bin/gitx"
  export PATH="${BATS_TEST_TMPDIR}/bin:${GITX_ROOT}/test/stubs:${PATH}"
  export STUB_STATE="${BATS_TEST_TMPDIR}/stub-state"
  mkdir -p "${STUB_STATE}"
  export GITX_KEYRING=none
  export GITX_SECURITY_BIN="${GITX_ROOT}/test/stubs/security"
  # gitx appends the usual homes of gh and glab to its PATH: none here, so
  # tests never pick up the machine's
  export GITX_FALLBACK_PATH=""
  CFG_DIR="${HOME}/.config/gitx"
  mkdir -p "${CFG_DIR}"
  # Never run inside the developer's checkout (its remotes would leak in).
  cd "${HOME}" || return 1
}

# Run the gitx CLI (use with bats `run`).
gitx() {
  "${GITX_TEST_BASH}" "${GITX}" "$@"
}

# Call internal gitx functions in a fresh strict-mode shell, as in production.
gitx_fn() {
  # shellcheck disable=SC2016 # expanded by the inner shell
  "${GITX_TEST_BASH}" -c 'set -euo pipefail; umask 077; source "$1"; shift; cfg_init_paths; "$@"' \
    gitx-test "${GITX}" "$@"
}

# Like gitx_fn, but runs a snippet of bash after sourcing gitx.
gitx_eval() {
  # shellcheck disable=SC2016 # expanded by the inner shell
  "${GITX_TEST_BASH}" -c 'set -euo pipefail; umask 077; source "$1"; cfg_init_paths; '"$1" \
    gitx-test "${GITX}"
}

write_decl() { cat >"${CFG_DIR}/declarative.config"; }
write_user() { cat >"${CFG_DIR}/config"; }

# make_repo <dir> [<remote-name> <url>]...
make_repo() {
  local dir=$1
  shift
  mkdir -p "${dir}"
  git -C "${dir}" init -q
  while (($# >= 2)); do
    git -C "${dir}" remote add "$1" "$2"
    shift 2
  done
}

assert_success() {
  if ((status != 0)); then
    printf 'expected success, got status %s\noutput: %s\nstderr: %s\n' \
      "${status}" "${output}" "${stderr:-}" >&2
    return 1
  fi
}

assert_failure() {
  if ((status == 0)); then
    printf 'expected failure, got success\noutput: %s\n' "${output}" >&2
    return 1
  fi
}

assert_status() {
  if ((status != $1)); then
    printf 'expected status %s, got %s\noutput: %s\nstderr: %s\n' \
      "$1" "${status}" "${output}" "${stderr:-}" >&2
    return 1
  fi
}

assert_equal() {
  if [[ $1 != "$2" ]]; then
    printf 'expected: %s\nactual:   %s\n' "$2" "$1" >&2
    return 1
  fi
}

assert_contains() {
  if [[ $1 != *"$2"* ]]; then
    printf 'expected to find: %s\nin: %s\n' "$2" "$1" >&2
    return 1
  fi
}

refute_contains() {
  if [[ $1 == *"$2"* ]]; then
    printf 'did not expect to find: %s\nin: %s\n' "$2" "$1" >&2
    return 1
  fi
}

# --- provider fakes -----------------------------------------------------------

# stub_token <token> <login> <id> [scopes,comma,separated] [YYYY-MM-DD]
# Registers a token the fake gh/glab/twg (and fake server) accept.
stub_token() {
  printf '%s %s %s %s %s\n' "$1" "$2" "$3" "${4:--}" "${5:--}" >>"${STUB_STATE}/tokens"
}

# gh_has_login <host> <user> <token> [active]: a login inside the fake gh.
gh_has_login() {
  mkdir -p "${STUB_STATE}/gh/$1"
  printf '%s' "$3" >"${STUB_STATE}/gh/$1/$2"
  if [[ ${4:-} == active ]]; then
    printf '%s' "$2" >"${STUB_STATE}/gh/$1/.active"
  fi
}

gh_active() {
  cat "${STUB_STATE}/gh/$1/.active" 2>/dev/null || true
}

# date_in_days <n> -> YYYY-MM-DD, n days from today (UTC); BSD or GNU date.
date_in_days() {
  local n=$1
  if [[ ${n} != -* ]]; then
    n="+${n}"
  fi
  date -u -v"${n}"d +%Y-%m-%d 2>/dev/null || date -u -d "${n} days" +%Y-%m-%d
}

# fake_server_start: serve test/support/fake_server.py on 127.0.0.1.
# Sets FAKE_DIR, FAKE_PID, FAKE_PORT and FAKE_URL for the calling test.
# State: tokens from $STUB_STATE/tokens, repos from $FAKE_REPOS ("repo:login,login ...").
# shellcheck disable=SC2034 # FAKE_* are read by the test files
fake_server_start() {
  FAKE_DIR="${BATS_TEST_TMPDIR}/fake-server"
  mkdir -p "${FAKE_DIR}/git"
  fake_server_write_state
  python3 "${GITX_ROOT}/test/support/fake_server.py" "${FAKE_DIR}/state.json" \
    "${FAKE_DIR}/port" "${FAKE_DIR}/log" 3>&- &
  FAKE_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    if [[ -f ${FAKE_DIR}/port ]]; then
      FAKE_PORT=$(cat "${FAKE_DIR}/port")
      FAKE_URL="http://127.0.0.1:${FAKE_PORT}"
      return 0
    fi
    sleep 0.05
  done
  echo "fake server did not start" >&2
  return 1
}

# Rewrite the server state (tokens can be revoked live between requests).
fake_server_write_state() {
  local tok login id scopes expires tokens="" repos="" entry repo users
  if [[ -f ${STUB_STATE}/tokens ]]; then
    while read -r tok login id scopes expires; do
      tokens+=$(printf '"%s":{"login":"%s","id":%s,"scopes":"%s","expires_at":"%s"},' \
        "${tok}" "${login}" "${id}" "${scopes}" "${expires}")
    done <"${STUB_STATE}/tokens"
  fi
  for entry in ${FAKE_REPOS:-}; do
    repo=${entry%%:*}
    users=${entry#*:}
    repos+=$(printf '"%s":["%s"],' "${repo}" "${users//,/\",\"}")
  done
  printf '{"tokens":{%s},"repos":{%s},"git_root":"%s"}\n' "${tokens%,}" "${repos%,}" \
    "${FAKE_DIR}/git" >"${FAKE_DIR}/state.json.tmp"
  mv "${FAKE_DIR}/state.json.tmp" "${FAKE_DIR}/state.json"
}

fake_server_stop() {
  if [[ -n ${FAKE_PID:-} ]]; then
    kill "${FAKE_PID}" 2>/dev/null || true
    wait "${FAKE_PID}" 2>/dev/null || true
    FAKE_PID=""
  fi
}

# path_without <command>: PATH without that command, including one installed
# on the machine running the tests: a directory holding it is mirrored
# without it (every other command there stays).
path_without() {
  local cmd=$1 dir out="" n=0 f
  local -a dirs
  IFS=: read -r -a dirs <<<"${PATH}"
  for dir in "${dirs[@]}"; do
    if [[ -e ${dir}/${cmd} ]]; then
      n=$((n + 1))
      mkdir -p "${BATS_TEST_TMPDIR}/without-${cmd}/${n}"
      for f in "${dir}"/*; do
        [[ ${f##*/} == "${cmd}" ]] || ln -sf "${f}" "${BATS_TEST_TMPDIR}/without-${cmd}/${n}/"
      done
      dir="${BATS_TEST_TMPDIR}/without-${cmd}/${n}"
    fi
    out+="${out:+:}${dir}"
  done
  printf '%s\n' "${out}"
}

# PATH without any gitx: as tools that run git with a minimal PATH see it.
path_without_gitx() {
  path_without gitx
}
