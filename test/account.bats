#!/usr/bin/env bats
# Account management: add (with login and verification), use, rename, remove.

bats_require_minimum_version 1.5.0

GL_TOKEN="glpat-company-token-0123456789"
GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"
GH_PERSONAL="ghp_personaltoken0123456789abcdefghij"
BB_TOKEN="ATATT3xFfGF0clienttoken0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GL_TOKEN}" fmiah 42 api,read_user "$(date_in_days 90)"
  stub_token "${GH_WORK}" farid-acme 1001 repo,read:org -
  stub_token "${GH_PERSONAL}" farid 1000 repo -
  stub_token "${BB_TOKEN}" farid-c 77 - -
}

teardown() {
  fake_server_stop
}

user_config() {
  cat "${CFG_DIR}/config"
}

@test "acc is a short form of account, help included" {
  gh_has_login github.com farid-acme "${GH_WORK}" active
  run gitx acc add github work --login farid-acme
  assert_success
  assert_contains "${output}" "added account 'work'"
  run gitx acc ls --quiet
  assert_success
  assert_equal "${output}" "work"
  run gitx account list --quiet
  assert_equal "${output}" "work"

  run gitx acc --help
  assert_success
  assert_contains "${output}" "Usage: gitx account"
  run gitx help acc
  assert_success
  assert_contains "${output}" "gitx acc <command>"
}

@test "add github: adopts an existing gh login without changing gh's active account" {
  gh_has_login github.com farid "${GH_PERSONAL}" active
  gh_has_login github.com farid-acme "${GH_WORK}"
  run gitx account add github work --login farid-acme
  assert_success
  assert_contains "${output}" "added account 'work' (GitHub, github.com, farid-acme)"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.host)" "github.com"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.userid)" "1001"
  assert_equal "$(gh_active github.com)" "farid"
  # GitHub tokens stay in gh: nothing in gitx's keyring
  [[ ! -d ${STUB_STATE}/keychain ]] || [[ -z $(ls "${STUB_STATE}/keychain") ]]
}

@test "add github --with-token: logs gh in and restores the previously active account" {
  gh_has_login github.com farid "${GH_PERSONAL}" active
  run --separate-stderr gitx account add github work --with-token <<<"${GH_WORK}"
  assert_success
  assert_contains "${stderr}" "restored gh's active account on github.com to 'farid'"
  assert_equal "$(gh_active github.com)" "farid"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.login)" "farid-acme"
  refute_contains "$(cat "${STUB_STATE}/gh.argv")" "${GH_WORK}"
}

@test "add github: a gh login for another user is refused and rolled back" {
  gh_has_login github.com farid "${GH_PERSONAL}" active
  run --separate-stderr gitx account add github work --login farid-acme --with-token <<<"${GH_PERSONAL}"
  assert_status 3
  assert_contains "${stderr}" "this token belongs to 'farid'"
  assert_contains "${stderr}" "account 'work' was not added"
  refute_contains "$(user_config)" "[account \"work\"]"
}

@test "add gitlab --with-token: verified with glab and stored in the keyring" {
  run gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  assert_success
  assert_contains "${output}" "added account 'company' (GitLab, gitlab.com, fmiah)"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.company.userid)" "42"
  assert_equal "$(cat "${STUB_STATE}/keychain/gitx.company")" "${GL_TOKEN}"
  refute_contains "$(cat "${STUB_STATE}/glab.argv")" "${GL_TOKEN}"
  refute_contains "$(cat "${STUB_STATE}/security.argv")" "${GL_TOKEN}"
}

@test "add gitlab with a rejected token: auth error, nothing left behind" {
  run --separate-stderr gitx account add gitlab company --with-token <<<"glpat-not-a-valid-token-xyz"
  assert_status 3
  assert_contains "${stderr}" "rejected the token for 'company'"
  refute_contains "$(user_config)" "company"
  [[ ! -f ${STUB_STATE}/keychain/gitx.company ]]
}

@test "add without an OS keyring: explains the options and rolls back" {
  export GITX_KEYRING=none
  run --separate-stderr gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  assert_status 3
  assert_contains "${stderr}" "no OS keyring available"
  refute_contains "$(user_config)" "company"
}

@test "add bitbucket: email + API token, verified against the API" {
  fake_server_start
  printf '[host "bitbucket.org"]\n\tapiUrl = %s/2.0\n' "${FAKE_URL}" | write_user
  run gitx account add bitbucket client --email farid@client.example --with-token <<<"${BB_TOKEN}"
  assert_success
  assert_contains "${output}" "added account 'client' (Bitbucket Cloud, bitbucket.org, farid-c)"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.client.email)" "farid@client.example"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.client.userid)" "{77}"
  assert_contains "$(cat "${FAKE_DIR}/log")" "GET /2.0/user farid-c"
}

@test "add bitbucket without an email in non-interactive mode is a usage error" {
  run --separate-stderr gitx account add bitbucket client --no-input --with-token <<<"${BB_TOKEN}"
  assert_status 2
  assert_contains "${stderr}" "need the Atlassian account email"
}

@test "add with --token-file: verified, nothing stored by gitx" {
  mkdir -p "${HOME}/secrets"
  printf '%s\n' "${GL_TOKEN}" >"${HOME}/secrets/gl"
  chmod 600 "${HOME}/secrets/gl"
  run gitx account add gitlab company --token-file "~/secrets/gl"
  assert_success
  assert_equal "$(git config --file "${CFG_DIR}/config" account.company.tokenfile)" "~/secrets/gl"
  assert_equal "$(git config --file "${CFG_DIR}/config" account.company.login)" "fmiah"
  [[ ! -f ${STUB_STATE}/keychain/gitx.company ]]
}

@test "add --no-login only records the account" {
  run gitx account add gitlab company --no-login --login fmiah
  assert_success
  assert_equal "$(git config --file "${CFG_DIR}/config" account.company.login)" "fmiah"
  [[ ! -f ${STUB_STATE}/glab.argv ]]
}

@test "add: argument validation" {
  run --separate-stderr gitx account add sourcehut x --no-login
  assert_status 5
  assert_contains "${stderr}" "unknown provider or host 'sourcehut'"

  run --separate-stderr gitx account add github "bad alias" --no-login
  assert_status 2

  gitx account add github dup --no-login
  run --separate-stderr gitx account add gitlab dup --no-login
  assert_status 2
  assert_contains "${stderr}" "already exists"

  run --separate-stderr gitx account add github
  assert_status 2
}

@test "add to a self-hosted host" {
  run gitx host add gitlab https://gitlab.acme.io
  assert_success
  run gitx account add gitlab.acme.io company --with-token <<<"${GL_TOKEN}"
  assert_success
  assert_contains "$(cat "${STUB_STATE}/glab.argv")" "api user"
}

@test "add --json reports the result" {
  run gitx account add gitlab company --with-token --json <<<"${GL_TOKEN}"
  assert_success
  assert_equal "$(jq -r '.added | "\(.alias) \(.provider) \(.host) \(.login)"' <<<"${output}")" \
    "company gitlab gitlab.com fmiah"
}

@test "read-only configuration refuses account add" {
  printf '[gitx]\n\tmutable = false\n' | write_decl
  run --separate-stderr gitx account add gitlab company --no-login
  assert_status 8
  assert_contains "${stderr}" "read-only"
}

@test "use: sets the host default (and optionally the global default)" {
  gitx account add github personal --no-login --login farid
  gitx account add github work --no-login --login farid-acme
  make_repo "${HOME}/r" origin https://github.com/someorg/x.git
  cd "${HOME}/r"
  run --separate-stderr gitx account current
  assert_status 4

  run gitx account use work
  assert_success
  assert_contains "${output}" "'work' is now the default account for github.com"
  run gitx account current --quiet
  assert_equal "${output}" "work"

  cd "${HOME}"
  run gitx account use personal --global
  assert_success
  assert_equal "$(git config --file "${CFG_DIR}/config" gitx.defaultaccount)" "personal"
}

@test "use works for accounts and hosts declared in Nix" {
  write_decl <<'EOF'
[host "gitlab.acme.io"]
	provider = gitlab
	webUrl = https://gitlab.acme.io
	defaultAccount = a
[account "a"]
	host = gitlab.acme.io
[account "b"]
	host = gitlab.acme.io
EOF
  run gitx account use b
  assert_success
  run gitx config validate
  assert_success
}

@test "rename keeps the stable id, the stored token and every reference" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  gitx account use company --global
  printf '[rule "acme"]\n\tpath = ~/acme\n\taccount = company\n' >>"${CFG_DIR}/config"
  make_repo "${HOME}/r" origin https://gitlab.com/fmiah/x.git
  git -C "${HOME}/r" config --local gitx.account company

  run gitx account rename company acme
  assert_success
  assert_contains "${output}" "id stays 'company'"
  assert_equal "$(git config --file "${CFG_DIR}/config" gitx.defaultaccount)" "acme"
  assert_equal "$(git config --file "${CFG_DIR}/config" rule.acme.account)" "acme"
  assert_equal "$(git config --file "${CFG_DIR}/config" host.gitlab.com.defaultaccount)" "acme"
  run gitx_eval 'cfg_ready; secret_get acme t; printf "%s\n" "${t}"'
  assert_equal "${output}" "${GL_TOKEN}"
  cd "${HOME}/r"
  run gitx account current --quiet
  assert_equal "${output}" "acme"
}

@test "remove: deletes the stored token and default references" {
  gitx account add gitlab company --with-token <<<"${GL_TOKEN}"
  gitx account use company --global
  run --separate-stderr gitx account remove company --no-input
  assert_status 2
  assert_contains "${stderr}" "pass --yes"

  run gitx account remove company --yes
  assert_success
  [[ ! -f ${STUB_STATE}/keychain/gitx.company ]]
  refute_contains "$(user_config)" "company"
  run gitx config validate
  assert_success
}

@test "remove refuses accounts used by rules, or declared in Nix" {
  gitx account add gitlab company --no-login
  printf '[rule "acme"]\n\tpath = ~/acme\n\taccount = company\n' >>"${CFG_DIR}/config"
  run --separate-stderr gitx account remove company --yes
  assert_status 2
  assert_contains "${stderr}" "used by directory rule(s): acme"

  printf '[account "declared"]\n\thost = github.com\n' | write_decl
  run --separate-stderr gitx account remove declared --yes
  assert_status 8
  assert_contains "${stderr}" "defined in your Nix configuration"
}
