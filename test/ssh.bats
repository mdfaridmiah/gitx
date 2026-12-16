#!/usr/bin/env bats
# `gitx ssh`: per-account keys (real ssh-keygen / ssh-agent, fake ssh server).

bats_require_minimum_version 1.5.0

GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"
GL_COMPANY="glpat-company-token-0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GH_WORK}" farid-acme 1001 repo,admin:public_key -
  stub_token "${GL_COMPANY}" fmiah 42 api -
  gh_has_login github.com farid-acme "${GH_WORK}" active
  gitx account add github work --login farid-acme
  gitx account add gitlab company --with-token <<<"${GL_COMPANY}"
}

teardown() {
  if [[ -n ${SSH_AGENT_PID:-} ]]; then
    kill "${SSH_AGENT_PID}" 2>/dev/null || true
  fi
  if [[ -n ${AGENT_DIR:-} ]]; then
    rm -rf "${AGENT_DIR}"
  fi
}

# register_key <login> <host> <public-key-file>: as if added on the website
register_key() {
  local type b64
  read -r type b64 _ <"$3"
  printf '%s %s %s %s\n' "$1" "$2" "${type}" "${b64}" >>"${STUB_STATE}/ssh-keys"
}

@test "keygen creates an ed25519 key and makes it the account's key" {
  run gitx ssh keygen work --no-passphrase
  assert_success
  assert_contains "${output}" "Add this public key to https://github.com/settings/ssh/new"
  assert_contains "${output}" "account 'work' uses ~/.ssh/gitx_work"
  [[ -f ${HOME}/.ssh/gitx_work && -f ${HOME}/.ssh/gitx_work.pub ]]
  assert_equal "$(cut -d' ' -f1 "${HOME}/.ssh/gitx_work.pub")" "ssh-ed25519"
  assert_contains "$(cat "${HOME}/.ssh/gitx_work.pub")" "farid-acme@github.com (gitx work)"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.sshKey)" "~/.ssh/gitx_work"
}

@test "keygen never overwrites a key and needs a terminal for a passphrase" {
  mkdir -p "${HOME}/.ssh"
  printf 'precious\n' >"${HOME}/.ssh/gitx_work"
  run --separate-stderr gitx ssh keygen work --no-passphrase
  assert_status 2
  assert_contains "${stderr}" "~/.ssh/gitx_work already exists; gitx never overwrites keys"
  assert_contains "${stderr}" "gitx ssh key work ~/.ssh/gitx_work"
  assert_equal "$(cat "${HOME}/.ssh/gitx_work")" "precious"
  run --separate-stderr gitx --no-input ssh keygen work --path ~/.ssh/other
  assert_status 2
  assert_contains "${stderr}" "pass --no-passphrase"
  [[ ! -e ${HOME}/.ssh/other ]]
}

@test "keygen --upload registers the key as the account, and ssh test passes" {
  run gitx ssh keygen work --no-passphrase --upload
  assert_success
  assert_contains "${output}" "added the public key to work on github.com"
  refute_contains "$(cat "${STUB_STATE}/gh.argv")" "${GH_WORK}"
  run gitx ssh test work
  assert_success
  assert_equal "${output}" "ok: ~/.ssh/gitx_work signs in to github.com as 'farid-acme' (account 'work')"
  run gitx ssh keygen company --no-passphrase --upload
  assert_success
  run gitx ssh test company
  assert_success
  assert_contains "${output}" "signs in to gitlab.com as 'fmiah'"
  assert_contains "$(cat "${STUB_STATE}/ssh.argv")" "-i ${HOME}/.ssh/gitx_company -o IdentitiesOnly=yes git@gitlab.com"
}

@test "ssh test: a rejected key and a key of another user are auth errors" {
  gitx ssh keygen work --no-passphrase >/dev/null
  run --separate-stderr gitx ssh test work
  assert_status 3
  assert_contains "${stderr}" "github.com rejected ~/.ssh/gitx_work for 'work'"
  assert_contains "${stderr}" "https://github.com/settings/ssh/new"
  register_key someone-else github.com "${HOME}/.ssh/gitx_work.pub"
  run --separate-stderr gitx ssh test work
  assert_status 3
  assert_contains "${stderr}" "signs in to github.com as 'someone-else', but account 'work' is 'farid-acme'"
}

@test "ssh test without an alias uses the account that applies here" {
  gitx ssh keygen company --no-passphrase >/dev/null
  register_key fmiah gitlab.com "${HOME}/.ssh/gitx_company.pub"
  make_repo "${HOME}/r" origin git@gitlab.com:fmiah/x.git
  cd "${HOME}/r"
  run gitx ssh test
  assert_success
  assert_contains "${output}" "(account 'company')"
}

@test "ssh test uses a self-hosted instance's sshHost and port" {
  gitx host add gitlab https://git.acme.example --id acme --ssh-host ssh.acme.example:2222 >/dev/null
  gitx account add acme me --no-login --login me-acme
  gitx ssh keygen me --no-passphrase >/dev/null
  register_key me-acme ssh.acme.example "${HOME}/.ssh/gitx_me.pub"
  run gitx ssh test me
  assert_success
  assert_contains "$(tail -1 "${STUB_STATE}/ssh.argv")" "-p 2222 git@ssh.acme.example"
}

@test "key adopts an existing key; bad keys are refused" {
  mkdir -p "${HOME}/.ssh"
  ssh-keygen -q -t ed25519 -N "" -f "${HOME}/.ssh/id_mine" -C mine
  run gitx ssh key work ~/.ssh/id_mine.pub
  assert_success
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.sshKey)" "~/.ssh/id_mine"
  printf 'not a key\n' >"${HOME}/.ssh/junk"
  run --separate-stderr gitx ssh key work ~/.ssh/junk
  assert_status 2
  assert_contains "${stderr}" "is not an SSH private key"
  run --separate-stderr gitx ssh key work ~/.ssh/nothing
  assert_status 5
  chmod 644 "${HOME}/.ssh/id_mine"
  run --separate-stderr gitx ssh key company ~/.ssh/id_mine
  assert_success
  assert_contains "${stderr}" "accessible by other users (mode 644)"
}

@test "changing an account's key updates its assigned repositories" {
  make_repo "${HOME}/r" origin git@github.com:acme/x.git
  (cd "${HOME}/r" && gitx project assign work >/dev/null)
  run git -C "${HOME}/r" config core.sshCommand
  assert_status 1
  run gitx ssh keygen work --no-passphrase
  assert_contains "${output}" "updated core.sshCommand in 1 repositories assigned to 'work'"
  assert_equal "$(git -C "${HOME}/r" config core.sshCommand)" "ssh -i ~/'.ssh/gitx_work' -o IdentitiesOnly=yes"
  mkdir -p "${HOME}/.ssh"
  ssh-keygen -q -t ed25519 -N "" -f "${HOME}/.ssh/second" -C second
  gitx ssh key work ~/.ssh/second
  assert_equal "$(git -C "${HOME}/r" config core.sshCommand)" "ssh -i ~/'.ssh/second' -o IdentitiesOnly=yes"
  assert_equal "$(git -C "${HOME}/r" config --local --get-all gitx.written | grep -c sshCommand)" "1"
}

@test "a key that ssh-agent holds and the ssh config gives the host is reported" {
  gitx ssh keygen work --no-passphrase >/dev/null
  ssh-keygen -q -t ed25519 -N "" -C other -f "${HOME}/.ssh/other"
  # shellcheck disable=SC2088 # ssh -G prints the config's own ~ path
  printf '~/.ssh/other\n' >"${STUB_STATE}/ssh-config-identities"
  run gitx doctor
  assert_contains "${output}" "ok    account work: ~/.ssh/gitx_work"
  AGENT_DIR=$(mktemp -d /tmp/gitx-agent.XXXXXX)
  eval "$(ssh-agent -s -a "${AGENT_DIR}/s")" >/dev/null
  ssh-add -q "${HOME}/.ssh/other" 2>/dev/null
  run gitx doctor
  assert_contains "${output}" "WARN  account work: ssh offers ~/.ssh/other before ~/.ssh/gitx_work: ssh-agent holds it and your ssh config gives it to the same host"
  assert_contains "${output}" "or the key from ssh-agent: ssh-add -d ~/.ssh/other"
  # gitx git use says so too
  run "${GITX_TEST_BASH}" -c 'eval "$(gitx shell init bash)"; gitx git use work'
  assert_contains "${output}" "warning: ssh offers ~/.ssh/other before ~/.ssh/gitx_work"
  assert_contains "${output}" "  hint: remove that IdentityFile line from your ssh config"
}

@test "list shows keys of accounts and rules, permissions and ssh-agent state" {
  gitx ssh keygen work --no-passphrase >/dev/null
  gitx project rule add ~/oss --ssh-key ~/.ssh/missing_key >/dev/null 2>&1
  # a short socket path: Unix sockets have a ~104 byte limit, test dirs are long
  AGENT_DIR=$(mktemp -d /tmp/gitx-agent.XXXXXX)
  eval "$(ssh-agent -s -a "${AGENT_DIR}/s")" >/dev/null
  ssh-add -q "${HOME}/.ssh/gitx_work" 2>/dev/null
  fp=$(ssh-keygen -lf "${HOME}/.ssh/gitx_work" | cut -d' ' -f2)
  run gitx ssh list
  assert_success
  assert_contains "${output}" "account work  ~/.ssh/gitx_work    ok       ${fp}  yes"
  assert_contains "${output}" "rule oss      ~/.ssh/missing_key  missing  -"
  chmod 644 "${HOME}/.ssh/gitx_work"
  run gitx --json ssh list
  assert_equal "$(jq -c '.[0] | [.status, .inAgent]' <<<"${output}")" '["mode 644 (chmod 600)",true]'
}

@test "Bitbucket keys cannot be uploaded; the settings page is named" {
  stub_token ATATT3xFfGF0clienttoken0123456789 farid-c 77 - -
  fake_server_start
  printf '[host "bitbucket.org"]\n\tapiUrl = %s/2.0\n' "${FAKE_URL}" >>"${CFG_DIR}/config"
  gitx account add bitbucket client --email c@example.com --with-token <<<"ATATT3xFfGF0clienttoken0123456789"
  run --separate-stderr gitx ssh keygen client --no-passphrase --upload
  assert_status 7
  assert_contains "${stderr}" "https://bitbucket.org/account/settings/ssh-keys/"
  # the key itself was created and recorded before the upload step
  assert_equal "$(git config --file "${CFG_DIR}/config" account.client.sshKey)" "~/.ssh/gitx_client"
  fake_server_stop
}
