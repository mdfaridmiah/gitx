#!/usr/bin/env bats
# gitx gh / glab / bb / exec: the provider CLI runs as the right account,
# with the token only in that process's environment.

bats_require_minimum_version 1.5.0

GH_WORK="ghp_worktoken0123456789abcdefghijklmnop"
GH_PERSONAL="ghp_personaltoken0123456789abcdefghij"
GHE_TOKEN="ghp_enterprisetoken0123456789abcdefgh"
GL_TOKEN="glpat-company-token-0123456789"
BB_TOKEN="ATATT3xFfGF0clienttoken0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GH_WORK}" farid-acme 1001 repo -
  stub_token "${GH_PERSONAL}" farid 1000 repo -
  stub_token "${GHE_TOKEN}" fmiah 5 repo -
  stub_token "${GL_TOKEN}" fmiah 42 api -
  stub_token "${BB_TOKEN}" farid-c 77 - -
  gh_has_login github.com farid "${GH_PERSONAL}" active
  gh_has_login github.com farid-acme "${GH_WORK}"
  gh_has_login github.acme.corp fmiah "${GHE_TOKEN}" active
  write_decl <<'EOF'
[gitx]
	defaultAccount = personal
[account "personal"]
	host = github.com
	login = farid
[account "work"]
	host = github.com
	login = farid-acme
[account "ghe"]
	host = ghe
	login = fmiah
[account "company"]
	host = gitlab.com
	login = fmiah
[account "client"]
	host = bitbucket.org
	login = farid-c
	email = farid@client.example
[host "ghe"]
	provider = github
	webUrl = https://github.acme.corp
EOF
  gitx_eval "cfg_ready; secret_set company '${GL_TOKEN}'; secret_set client '${BB_TOKEN}'"
  make_repo "${HOME}/acme" origin git@github.com:farid-acme/tool.git
  make_repo "${HOME}/lab" origin https://gitlab.com/fmiah/api.git
}

@test "gitx gh runs gh as the account for this repository" {
  cd "${HOME}/acme"
  run gitx gh repo view
  assert_success
  assert_equal "${output}" "gh-stub host=github.com user=farid-acme args=repo view"
  refute_contains "$(cat "${STUB_STATE}/gh.argv")" "${GH_WORK}"
}

@test "flags after the command belong to the provider CLI" {
  cd "${HOME}/acme"
  run gitx gh pr list --json title -q x --account nope
  assert_success
  assert_contains "${output}" "args=pr list --json title -q x --account nope"
}

@test "GitHub Enterprise gets its token via GH_ENTERPRISE_TOKEN" {
  run gitx -a ghe gh repo list
  assert_success
  assert_equal "${output}" "gh-stub host=github.acme.corp user=fmiah args=repo list"

  run gitx -a ghe exec -- env
  assert_contains "${output}" "GH_ENTERPRISE_TOKEN=${GHE_TOKEN}"
  assert_contains "${output}" "GH_HOST=github.acme.corp"
  refute_contains "${output}" "GH_TOKEN="
}

@test "gitx gh inside a GitLab repository uses a GitHub account" {
  cd "${HOME}/lab"
  run gitx gh repo list
  assert_success
  assert_contains "${output}" "user=farid "
}

@test "gitx glab and gitx bb pick their provider's account" {
  cd "${HOME}/lab"
  run gitx glab mr list
  assert_success
  assert_equal "${output}" "glab-stub host=gitlab.com user=fmiah args=mr list"

  run gitx bb pull-requests query
  assert_success
  assert_equal "${output}" "twg-stub email=farid@client.example user=farid-c args=bitbucket pull-requests query"
  refute_contains "$(cat "${STUB_STATE}/twg.argv")" "${BB_TOKEN}"
}

@test "an explicit account is used even in another provider's repository" {
  cd "${HOME}/lab"
  run gitx -a work gh repo list
  assert_success
  assert_contains "${output}" "user=farid-acme"
}

@test "an explicit account of the wrong provider is a usage error" {
  run --separate-stderr gitx -a company gh repo list
  assert_status 2
  assert_contains "${stderr}" "account 'company' is a GitLab account; this command needs GitHub"
}

@test "a missing credential is an auth error with a hint" {
  gitx_eval 'cfg_ready; secret_delete company'
  cd "${HOME}/lab"
  run --separate-stderr gitx glab mr list
  assert_status 3
  assert_contains "${stderr}" "gitx auth login company"
}

@test "gitx exec passes the account's credentials to any command" {
  cd "${HOME}/lab"
  run gitx exec -- env
  assert_success
  assert_contains "${output}" "GITX_ACCOUNT=company"
  assert_contains "${output}" "GITX_PROVIDER=gitlab"
  assert_contains "${output}" "GITX_HOST=gitlab.com"
  assert_contains "${output}" "GITX_LOGIN=fmiah"
  assert_contains "${output}" "GITX_TOKEN=${GL_TOKEN}"
  assert_contains "${output}" "GITLAB_TOKEN=${GL_TOKEN}"
}

@test "gitx exec without a command is a usage error" {
  run --separate-stderr gitx exec --
  assert_status 2
}

@test "no scratch directories are left behind, even after exec" {
  export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
  mkdir -p "${TMPDIR}"
  cd "${HOME}/acme"
  run gitx gh repo view
  run gitx account list
  run gitx auth status
  run gitx exec -- true
  assert_equal "$(find "${TMPDIR}" -mindepth 1 -maxdepth 1 -name 'gitx.*' | wc -l | tr -d ' ')" "0"
}
