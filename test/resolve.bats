#!/usr/bin/env bats
# Account resolution: explicit > project assignment > directory rule >
# remote detection > defaults > clear error. Never a silent wrong account.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
  write_decl <<'EOF'
[gitx]
	schemaVersion = 1
[account "personal"]
	host = github.com
	login = farid
[account "work"]
	host = github.com
	login = farid-acme
[account "company"]
	host = gitlab.acme.io
	login = fmiah
[account "company-ops"]
	host = gitlab.acme.io
	login = fmiah-ops
[account "ghe"]
	host = ghe
	login = fmiah
[account "client"]
	host = bitbucket.org
	login = farid-c
[host "gitlab.acme.io"]
	provider = gitlab
	webUrl = https://gitlab.acme.io
[host "ghe"]
	provider = github
	webUrl = https://github.acme.corp
	sshHost = ssh.github.acme.corp:2222
EOF
  REPOS="${HOME}/Developer"
}

current() {
  gitx account current --quiet "$@"
}

# --- remote detection -------------------------------------------------------

@test "multiple GitHub accounts: repository owner selects the account" {
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  run current
  assert_success
  assert_equal "${output}" "work"

  git remote set-url origin https://github.com/farid/dotfiles.git
  run current
  assert_equal "${output}" "personal"
}

@test "multiple GitHub accounts: username in the remote URL wins over owner" {
  make_repo "${REPOS}/a" origin https://farid-acme@github.com/farid/fork.git
  cd "${REPOS}/a"
  run gitx account current --json
  assert_success
  assert_equal "$(jq -r .alias <<<"${output}")" "work"
  assert_equal "$(jq -r .reason <<<"${output}")" "username 'farid-acme' in remote URL"
}

@test "multiple GitHub accounts: unknown owner and no default is ambiguous" {
  make_repo "${REPOS}/a" origin https://github.com/someorg/tool.git
  cd "${REPOS}/a"
  run --separate-stderr gitx account current --json
  assert_status 4
  assert_equal "$(jq -r .error.code <<<"${stderr}")" "ambiguous_account"
  assert_equal "$(jq -r '.error.candidates | join(",")' <<<"${stderr}")" "personal,work"
  assert_contains "$(jq -r .error.hint <<<"${stderr}")" "gitx project assign"
}

@test "multiple GitLab accounts on a self-hosted instance" {
  make_repo "${REPOS}/b" origin git@gitlab.acme.io:fmiah-ops/infra/deploy.git
  cd "${REPOS}/b"
  run current
  assert_success
  assert_equal "${output}" "company-ops"
}

@test "GitHub and GitLab accounts side by side: the remote host decides" {
  make_repo "${REPOS}/gh" origin git@github.com:farid/x.git
  make_repo "${REPOS}/gl" origin https://gitlab.acme.io/fmiah/y.git
  make_repo "${REPOS}/bb" origin git@bitbucket.org:clientco/z.git
  cd "${REPOS}/gh" && run current && assert_equal "${output}" "personal"
  cd "${REPOS}/gl" && run current && assert_equal "${output}" "company"
  cd "${REPOS}/bb" && run current && assert_equal "${output}" "client"
}

@test "multiple hosts for one provider: github.com vs GitHub Enterprise" {
  make_repo "${REPOS}/e" origin https://github.acme.corp/platform/api.git
  cd "${REPOS}/e"
  run current
  assert_equal "${output}" "ghe"

  # the configured SSH host (with port) is recognised too
  git remote set-url origin ssh://git@ssh.github.acme.corp:2222/platform/api.git
  run current
  assert_equal "${output}" "ghe"
}

@test "GitHub's ssh-over-443 hostname counts as github.com" {
  make_repo "${REPOS}/a" origin ssh://git@ssh.github.com:443/farid-acme/tool.git
  cd "${REPOS}/a"
  run current
  assert_equal "${output}" "work"
}

@test "a host without accounts is a not-found error" {
  make_repo "${REPOS}/c" origin https://codeberg.org/someone/thing.git
  cd "${REPOS}/c"
  run --separate-stderr current
  assert_status 5
  assert_contains "${stderr}" "no account configured for codeberg.org"
}

# --- project assignment -----------------------------------------------------

@test "project assignment in .git/config beats remote detection" {
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  git config --local gitx.account personal
  run gitx account current --json
  assert_success
  assert_equal "$(jq -r .alias <<<"${output}")" "personal"
  assert_equal "$(jq -r .reason <<<"${output}")" "project assignment in .git/config"
}

@test "project assignment may use the stable account id" {
  printf '[account "renamed"]\n\thost = bitbucket.org\n\tid = old-alias\n' | write_user
  make_repo "${REPOS}/a" origin git@bitbucket.org:x/y.git
  cd "${REPOS}/a"
  git config --local gitx.account old-alias
  run current
  assert_equal "${output}" "renamed"
}

@test "project assignment applies to every worktree of the repository" {
  make_repo "${REPOS}/main" origin git@github.com:someorg/tool.git
  cd "${REPOS}/main"
  git commit -q --allow-empty -m init
  git config --local gitx.account work
  git worktree add -q "${REPOS}/wt" -b feature
  cd "${REPOS}/wt"
  run current
  assert_success
  assert_equal "${output}" "work"
}

@test "a project assigned to an unknown account is a config error" {
  make_repo "${REPOS}/a" origin git@github.com:farid/x.git
  cd "${REPOS}/a"
  git config --local gitx.account ghost
  run --separate-stderr current
  assert_status 8
  assert_contains "${stderr}" "assigned to unknown account 'ghost'"
}

@test "a project assignment that contradicts the remote host is refused" {
  make_repo "${REPOS}/a" origin git@github.com:farid/x.git
  cd "${REPOS}/a"
  git config --local gitx.account company
  run --separate-stderr current
  assert_status 8
  assert_contains "${stderr}" "assigned to 'company' (gitlab.acme.io), but its remote is on github.com"
}

@test "gitx.account in the global git config is ignored (local only)" {
  git config --global gitx.account personal
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  run current
  assert_equal "${output}" "work"
}

# --- conflicting remotes ----------------------------------------------------

@test "conflicting remotes: origin is preferred" {
  make_repo "${REPOS}/m" upstream https://gitlab.acme.io/fmiah/y.git origin git@github.com:farid/y.git
  cd "${REPOS}/m"
  run current
  assert_equal "${output}" "personal"
}

@test "conflicting remotes: the branch's upstream remote is preferred over origin" {
  make_repo "${REPOS}/m" origin git@github.com:farid/y.git upstream https://gitlab.acme.io/fmiah/y.git
  cd "${REPOS}/m"
  git commit -q --allow-empty -m init
  git config "branch.$(git symbolic-ref --short HEAD).remote" upstream
  run current
  assert_equal "${output}" "company"
}

@test "conflicting remotes without origin are ambiguous; --remote resolves" {
  make_repo "${REPOS}/m" gh git@github.com:farid/y.git gl https://gitlab.acme.io/fmiah/y.git
  cd "${REPOS}/m"
  run --separate-stderr current
  assert_status 4
  assert_contains "${stderr}" "remotes on different hosts"

  run current --remote gl
  assert_success
  assert_equal "${output}" "company"

  run --separate-stderr current --remote nope
  assert_status 5
}

@test "several remotes on one host are not a conflict" {
  make_repo "${REPOS}/m" fork git@github.com:farid-acme/y.git mine git@github.com:farid-acme/z.git
  cd "${REPOS}/m"
  run current
  assert_success
  assert_equal "${output}" "work"
}

# --- explicit override ------------------------------------------------------

@test "--account and GITX_ACCOUNT override everything" {
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  git config --local gitx.account work
  run current --account personal
  assert_equal "${output}" "personal"
  GITX_ACCOUNT=personal run current
  assert_equal "${output}" "personal"
}

@test "--account for the wrong host or an unknown account is refused" {
  make_repo "${REPOS}/a" origin git@github.com:farid/tool.git
  cd "${REPOS}/a"
  run --separate-stderr current --account company
  assert_status 2
  assert_contains "${stderr}" "account 'company' is for gitlab.acme.io"

  run --separate-stderr current --account nobody
  assert_status 5
}

# --- directory rules --------------------------------------------------------

@test "directory rules: longest matching prefix wins, path-boundary aware" {
  printf '[rule "dev"]\n\tpath = ~/Developer\n\taccount = personal\n[rule "acme"]\n\tpath = ~/Developer/Acme\n\taccount = work\n' | write_user
  make_repo "${REPOS}/Acme/api" origin https://github.com/someorg/api.git
  make_repo "${REPOS}/AcmeX/api" origin https://github.com/someorg/api.git
  cd "${REPOS}/Acme/api" && run current && assert_equal "${output}" "work"
  cd "${REPOS}/AcmeX/api" && run current && assert_equal "${output}" "personal"
}

@test "directory rules apply outside repositories too" {
  printf '[rule "acme"]\n\tpath = ~/Developer/Acme\n\taccount = work\n' | write_user
  mkdir -p "${REPOS}/Acme/notes"
  cd "${REPOS}/Acme/notes"
  run gitx account current --json
  assert_equal "$(jq -r .alias <<<"${output}")" "work"
  assert_equal "$(jq -r .inRepository <<<"${output}")" "false"
}

@test "a directory rule is skipped when its account cannot serve the remote" {
  printf '[rule "acme"]\n\tpath = ~/Developer/Acme\n\taccount = company\n' | write_user
  make_repo "${REPOS}/Acme/gh-mirror" origin git@github.com:farid-acme/m.git
  cd "${REPOS}/Acme/gh-mirror"
  run current
  assert_success
  assert_equal "${output}" "work"
}

# --- defaults ---------------------------------------------------------------

@test "per-host default beats the global default" {
  printf '[gitx]\n\tdefaultAccount = personal\n[host "github.com"]\n\tdefaultAccount = work\n' | write_user
  make_repo "${REPOS}/a" origin https://github.com/someorg/tool.git
  cd "${REPOS}/a"
  run gitx account current --json
  assert_equal "$(jq -r .alias <<<"${output}")" "work"
  assert_equal "$(jq -r .reason <<<"${output}")" "default account for github.com"
}

@test "the global default is never used for a different host" {
  printf '[gitx]\n\tdefaultAccount = client\n' | write_user
  make_repo "${REPOS}/a" origin https://github.com/someorg/tool.git
  cd "${REPOS}/a"
  run --separate-stderr current
  assert_status 4
}

@test "helper mode never falls back to the global default" {
  printf '[gitx]\n\tdefaultAccount = personal\n' | write_user
  run gitx_eval '
    cfg_ready
    resolve_reset
    RES_HOST=github.com RES_OWNER=someorg
    rc=0; resolve_account helper || rc=$?; echo "helper rc=${rc} alias=${RES_ALIAS}"
    rc=0; resolve_account cli || rc=$?; echo "cli rc=${rc} alias=${RES_ALIAS}"'
  assert_success
  assert_contains "${output}" "helper rc=4 alias="
  assert_contains "${output}" "cli rc=0 alias=personal"
}

@test "outside a repository: global default, else the only account, else ambiguous" {
  cd "${HOME}"
  run --separate-stderr current
  assert_status 4

  printf '[gitx]\n\tdefaultAccount = client\n' | write_user
  run current
  assert_equal "${output}" "client"

  rm "${CFG_DIR}/declarative.config"
  printf '[account "solo"]\n\thost = github.com\n' | write_user
  run gitx account current --json
  assert_equal "$(jq -r .reason <<<"${output}")" "only configured account"

  rm "${CFG_DIR}/config"
  run --separate-stderr current
  assert_status 5
  assert_contains "${stderr}" "no accounts configured"
}

@test "account list marks the account that applies here" {
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  run gitx account list
  assert_success
  assert_contains "${output}" "* work"
  run gitx account list --json
  assert_equal "$(jq -r '.[] | select(.current) | .alias' <<<"${output}")" "work"
}

@test "--verbose explains the decision on stderr" {
  make_repo "${REPOS}/a" origin git@github.com:farid-acme/tool.git
  cd "${REPOS}/a"
  run --separate-stderr gitx account current --verbose
  assert_success
  assert_contains "${stderr}" "using account 'work' (repository owner 'farid-acme' matches login)"
}
