#!/usr/bin/env bats
# `gitx doctor`: offline health checks with ok / warn / fail and fix hints.

bats_require_minimum_version 1.5.0

GL_COMPANY="glpat-company-token-0123456789"
GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GL_COMPANY}" fmiah 42 api -
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  gh_has_login github.com farid-acme "${GH_WORK}" active
  gitx account add github work --login farid-acme
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
  # GUI apps (launchd) see the same PATH as this shell
  printf '%s' "${PATH}" >"${STUB_STATE}/launchd-path"
}

healthy() {
  gitx git setup --yes >/dev/null
}

# doctor_check <check> -> the status of that check from --json output
doctor_check() {
  jq -r --arg c "$1" '.checks[] | select(.check == $c) | .status' <<<"${output}"
}

@test "a healthy setup passes" {
  healthy
  run gitx doctor
  assert_success
  assert_contains "${output}" "ok    gh: 2.63.0"
  assert_contains "${output}" "ok    work: token available (gh)"
  assert_contains "${output}" "ok    credential helper: git asks gitx first for every host that has an account"
  assert_contains "${output}" "0 failures, 0 warnings"
  run gitx --quiet doctor
  assert_success
  assert_equal "${output}" ""
}

@test "not set up, and gitx missing from PATH" {
  run gitx --json doctor
  assert_success
  assert_equal "$(doctor_check "managed config")" "warn"
  healthy
  # git still runs gitx by its full path; only the shell misses it (gitx's
  # own wider PATH does not count)
  GITX_FALLBACK_PATH="${BATS_TEST_TMPDIR}/bin" PATH=$(path_without_gitx) run --separate-stderr "${GITX_TEST_BASH}" "${GITX}" doctor
  assert_contains "${output}" "WARN  gitx on PATH: not found: git runs ${BATS_TEST_TMPDIR}/bin/gitx by its full path, but your shell does not find gitx"
  # a managed config that runs gitx by name: git cannot run it at all
  sed -i.bak 's|helper = !.*gitx credential|helper = !gitx credential|' "${CFG_DIR}/git/gitconfig"
  PATH=$(path_without_gitx) run --separate-stderr "${GITX_TEST_BASH}" "${GITX}" doctor
  assert_status 1
  assert_contains "${output}" "FAIL  gitx on PATH: not found: git cannot run 'gitx credential'"
}

@test "the gitx that git runs is gone: a failure" {
  mkdir -p "${HOME}/opt"
  cp "${BATS_TEST_TMPDIR}/bin/gitx" "${HOME}/opt/gitx"
  PATH="${HOME}/opt:$(path_without_gitx)" gitx git setup --yes >/dev/null
  rm "${HOME}/opt/gitx"
  run gitx --json doctor
  assert_status 1
  assert_equal "$(doctor_check "gitx for git")" "fail"
  run gitx doctor
  assert_contains "${output}" "FAIL  gitx for git: git runs ~/opt/gitx, which is gone, so it gets no credentials for gitx hosts"
  assert_contains "${output}" "-> run: gitx git setup"
}

@test "another program named gitx on PATH is a failure" {
  healthy
  mkdir -p "${BATS_TEST_TMPDIR}/other"
  printf '#!/bin/sh\nopen -a GitX "$@"\n' >"${BATS_TEST_TMPDIR}/other/gitx"
  chmod +x "${BATS_TEST_TMPDIR}/other/gitx"
  PATH="${BATS_TEST_TMPDIR}/other:${PATH}" run "${GITX_TEST_BASH}" "${GITX}" doctor
  assert_status 1
  assert_contains "${output}" "is a different program (the GitX GUI's CLI?)"
}

@test "gh without multi-account support fails" {
  STUB_GH_VERSION=2.30.1 run gitx doctor
  assert_status 1
  assert_contains "${output}" "FAIL  gh: 2.30.1 has no multi-account support"
}

@test "macOS GUI apps without gitx on their PATH are a warning" {
  if [[ $(uname -s) != Darwin ]]; then
    skip "macOS only"
  fi
  healthy
  printf '/usr/bin:/bin' >"${STUB_STATE}/launchd-path"
  # git runs gitx by its full path: GUI apps reach it whatever their PATH
  run gitx doctor
  assert_success
  assert_contains "${output}" "ok    gitx for apps: git runs ${BATS_TEST_TMPDIR}/bin/gitx by its full path"
  refute_contains "${output}" "gitx for GUI apps"
  # a managed config that runs gitx by name (no full path to give)
  sed -i.bak 's|helper = !.*gitx credential|helper = !gitx credential|' "${CFG_DIR}/git/gitconfig"
  run gitx doctor
  assert_contains "${output}" "WARN  gitx for GUI apps: apps started from the Dock or Finder use PATH /usr/bin:/bin, without gitx"
  assert_contains "${output}" "sudo launchctl config user path"
}

@test "Nix store paths in mutable git and ssh config are flagged, Home Manager files are not" {
  healthy
  # shellcheck disable=SC2030 # each test sets its own fake store
  export NIX_STORE="${BATS_TEST_TMPDIR}/nix/store"
  mkdir -p "${NIX_STORE}/abc-hm"
  # Home Manager style: the global config itself is a store file; store paths
  # inside it are fine (regenerated on every switch). It includes gitx's file
  # and a mutable local file.
  {
    printf '[credential "https://example.com"]\n\thelper = !%s/abc-gh/bin/gh auth git-credential\n' "${NIX_STORE}"
    printf '[include]\n\tpath = ~/.config/gitx/git/gitconfig\n\tpath = ~/.gitconfig.local\n'
  } >"${NIX_STORE}/abc-hm/gitconfig"
  rm "${HOME}/.gitconfig"
  ln -s "${NIX_STORE}/abc-hm/gitconfig" "${HOME}/.gitconfig"
  run gitx doctor
  assert_success
  assert_contains "${output}" "ok    Nix store paths: none in your git or ssh config"
  git config --file "${HOME}/.gitconfig.local" core.pager "${NIX_STORE}/abc-less/bin/less"
  mkdir -p "${HOME}/.ssh"
  printf 'Host *\n  IdentityFile %s/abc-keys/id\n' "${NIX_STORE}" >"${HOME}/.ssh/config"
  run gitx doctor
  assert_success
  assert_contains "${output}" "WARN  Nix store paths: core.pager = ${NIX_STORE}/abc-less/bin/less (in ~/.gitconfig.local), IdentityFile ${NIX_STORE}/abc-keys/id (in ~/.ssh/config)"
}

@test "a Home Manager git config without the include fails with the Nix line" {
  healthy
  # shellcheck disable=SC2031 # each test sets its own fake store
  export NIX_STORE="${BATS_TEST_TMPDIR}/nix/store"
  mkdir -p "${NIX_STORE}/abc-hm"
  printf '[user]\n\tname = Nix\n' >"${NIX_STORE}/abc-hm/gitconfig"
  rm "${HOME}/.gitconfig"
  ln -s "${NIX_STORE}/abc-hm/gitconfig" "${HOME}/.gitconfig"
  run gitx doctor
  assert_status 1
  assert_contains "${output}" "FAIL  include: ~/.gitconfig is managed by Home Manager and does not include gitx's config"
  assert_contains "${output}" 'programs.git.includes = [ { path = "~/.config/gitx/git/gitconfig"; } ];'
}

@test "credentials, file permissions and SSH keys" {
  healthy
  gitx account add gitlab spare --no-login
  mkdir -p "${HOME}/s"
  printf 'tok\n' >"${HOME}/s/tf"
  chmod 644 "${HOME}/s/tf"
  gitx account add gitlab tf --no-login --token-file ~/s/tf
  chmod 644 "${CFG_DIR}/config"
  gitx ssh keygen work --no-passphrase >/dev/null
  chmod 644 "${HOME}/.ssh/gitx_work"
  gitx project rule add ~/x --ssh-key ~/.ssh/nope >/dev/null 2>&1
  run gitx --json doctor
  assert_status 1
  assert_equal "$(doctor_check spare)" "warn"
  assert_equal "$(doctor_check tf)" "fail"
  assert_contains "$(jq -r '.checks[] | select(.check == "tf") | .detail' <<<"${output}")" "accessible by other users (mode 644)"
  assert_equal "$(doctor_check "config file")" "warn"
  assert_equal "$(doctor_check "account work")" "fail"
  assert_equal "$(doctor_check "rule x")" "fail"
  assert_equal "$(jq -c '[.ok, .failures]' <<<"${output}")" '[false,3]'
}

@test "an invalid configuration is reported, the other checks are skipped" {
  printf '[gitx]\n\thelperFallback = sometimes\n' >>"${CFG_DIR}/config"
  run gitx doctor
  assert_status 1
  assert_contains "${output}" "FAIL  configuration: gitx.helperFallback must be 'after', 'before' or 'off'"
  refute_contains "${output}" "providers"
}

@test "inside a repository: the account and a stale identity" {
  healthy
  make_repo "${HOME}/r" origin https://github.com/someone/x.git
  cd "${HOME}/r"
  gitx identity add w --name W --email w@x.example
  gitx identity use w >/dev/null
  git config --file "${CFG_DIR}/config" identity.w.email new@x.example
  run gitx doctor
  assert_success
  assert_contains "${output}" "ok    account: work - only account for github.com"
  assert_contains "${output}" "WARN  identity: the copy of identity 'w' in .git/config is stale"
}

@test "a missing provider CLI fails only when it is the token source" {
  healthy
  mkdir -p "${BATS_TEST_TMPDIR}/nostubs"
  for f in "${GITX_ROOT}"/test/stubs/*; do
    case ${f##*/} in
      gh | glab) ;;
      *) ln -s "${f}" "${BATS_TEST_TMPDIR}/nostubs/${f##*/}" ;;
    esac
  done
  # every PATH entry, minus any that provides gh or glab
  local dir path=""
  local IFS=:
  for dir in ${PATH//"${GITX_ROOT}/test/stubs"/"${BATS_TEST_TMPDIR}/nostubs"}; do
    if [[ ! -x ${dir}/gh && ! -x ${dir}/glab ]]; then
      path+="${path:+:}${dir}"
    fi
  done
  unset IFS
  PATH=${path} run "${GITX_TEST_BASH}" "${GITX}" doctor
  assert_status 1
  assert_contains "${output}" "FAIL  gh: not found, but GitHub accounts take their token from gh"
  assert_contains "${output}" "WARN  glab: not found; git works, but not 'gitx auth login/status' or 'gitx glab' for GitLab"
}
