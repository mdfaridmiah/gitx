#!/usr/bin/env bats
# `gitx project`: assignment (.git/config), detect, show, list, directory rules.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
  write_user <<'EOF'
[gitx]
	schemaVersion = 1
[account "work"]
	host = github.com
	login = farid-acme
	identity = work
	sshKey = ~/.ssh/id_work
[account "personal"]
	host = github.com
	login = farid
[account "company"]
	host = gitlab.com
	login = fmiah
[identity "work"]
	name = Farid Work
	email = farid@acme.example
EOF
  printf '[user]\n\tname = Global Me\n\temail = me@home.example\n' >"${HOME}/.gitconfig"
  make_repo "${HOME}/src/app" origin https://github.com/acme/app.git
  cd "${HOME}/src/app" || return 1
}

@test "project commands that need a repository say so outside one" {
  cd "${HOME}"
  run --separate-stderr gitx project show
  assert_status 2
  assert_contains "${stderr}" "not inside a git working tree"
}

@test "assign binds the account id, with its identity and SSH key" {
  run gitx project assign work
  assert_success
  assert_equal "${output}" "assigned ~/src/app to 'work', identity 'work', SSH key ~/.ssh/id_work"
  assert_equal "$(git config --local gitx.account)" "work"
  assert_equal "$(git config user.email)" "farid@acme.example"
  assert_equal "$(git config core.sshCommand)" "ssh -i ~/'.ssh/id_work' -o IdentitiesOnly=yes"
  run gitx account current
  assert_equal "${output}" "work (github.com, farid-acme) - project assignment in .git/config"
}

@test "an assignment survives renaming the account (it stores the stable id)" {
  gitx project assign work
  gitx account rename work job
  assert_equal "$(git config --local gitx.account)" "work"
  run gitx account current
  assert_success
  assert_contains "${output}" "job (github.com, farid-acme)"
}

@test "assign refuses unknown accounts and accounts for another host" {
  run --separate-stderr gitx project assign nobody
  assert_status 5
  run --separate-stderr gitx project assign company
  assert_status 2
  assert_contains "${stderr}" "account 'company' is for gitlab.com, but this repository's remote (origin) is on github.com"
  run git config --local gitx.account
  assert_status 1
}

@test "unassign removes exactly what assign wrote" {
  gitx project assign work
  run gitx project unassign
  assert_success
  assert_equal "${output}" "~/src/app is no longer assigned to 'work'"
  run git config --local --get-regexp '^(gitx|user|core\.sshcommand)'
  assert_status 1
  assert_equal "$(git config user.email)" "me@home.example"
  run gitx project unassign
  assert_success
  assert_contains "${output}" "is not assigned to an account"
}

@test "values the user set are reported when replaced and kept when changed later" {
  git config --local user.email mine@local.example
  run --separate-stderr gitx project assign work
  assert_success
  assert_contains "${stderr}" "replaced user.email in .git/config (was: mine@local.example)"
  git config --local user.name "Hand Edited"
  run --separate-stderr gitx project unassign
  assert_success
  assert_contains "${stderr}" "kept user.name = Hand Edited (changed since gitx set it)"
  assert_equal "$(git config --local user.name)" "Hand Edited"
  run git config --local user.email
  assert_status 1
}

@test "switching accounts replaces the previous account's identity" {
  gitx project assign work
  gitx project assign personal
  assert_equal "$(git config --local gitx.account)" "personal"
  assert_equal "$(git config user.email)" "me@home.example"
  run git config --local core.sshCommand
  assert_status 1
}

@test "an assignment is shared by all worktrees of a repository" {
  git commit -q --allow-empty -m init
  git worktree add -q "${HOME}/src/app-wt"
  cd "${HOME}/src/app-wt"
  gitx project assign personal
  cd "${HOME}/src/app" || return 1
  run gitx account current --quiet
  assert_equal "${output}" "personal"
  run gitx project list
  assert_equal "$(grep -c personal <<<"${output}")" "1"
}

@test "show explains the account, identity and SSH command with their sources" {
  run gitx project show
  assert_success
  assert_contains "${output}" "account     - several accounts match github.com: work, personal"
  assert_contains "${output}" "identity    Global Me <me@home.example> (from ~/.gitconfig)"
  assert_contains "${output}" "gitx project assign <alias>"
  gitx project assign work
  run gitx project show
  assert_contains "${output}" "assigned     work"
  assert_contains "${output}" "account      work (github.com, farid-acme) - project assignment in .git/config"
  assert_contains "${output}" "identity     Farid Work <farid@acme.example> (from .git/config)"
  assert_contains "${output}" "ssh command  ssh -i ~/'.ssh/id_work' -o IdentitiesOnly=yes (from .git/config)"
  run gitx --json project show
  assert_equal "$(jq -c '[.assigned.alias, .account, .identity.email, .identity.emailFrom, .host]' <<<"${output}")" \
    '["work","work","farid@acme.example",".git/config","github.com"]'
}

@test "detect lists candidates, picks by repository owner, and --assign binds it" {
  git remote set-url origin https://github.com/farid-acme/app.git
  run gitx project detect
  assert_success
  assert_contains "${output}" "* work       farid-acme  login is the repository owner"
  assert_contains "${output}" "detected: work - repository owner 'farid-acme' matches login"
  assert_contains "${output}" "assign it with: gitx project detect --assign"
  run gitx project detect --assign
  assert_success
  assert_contains "${output}" "assigned ~/src/app to 'work'"
  assert_equal "$(git config --local gitx.account)" "work"
}

@test "detect ignores an existing assignment; an ambiguous --assign fails" {
  gitx project assign personal
  run gitx --json project detect
  assert_equal "$(jq -c '[.detected, .candidates]' <<<"${output}")" '[null,["work","personal"]]'
  run --separate-stderr gitx project detect --assign
  assert_status 4
  assert_contains "${stderr}" "cannot detect an account: several accounts match github.com"
  assert_equal "$(git config --local gitx.account)" "personal"
}

@test "list shows assigned repositories and prunes missing ones" {
  gitx project assign work
  make_repo "${HOME}/src/other" origin https://github.com/farid/x.git
  (cd "${HOME}/src/other" && gitx project assign personal)
  make_repo "${HOME}/src/gone" origin https://github.com/farid/y.git
  (cd "${HOME}/src/gone" && gitx project assign personal)
  rm -rf "${HOME}/src/gone"
  git -C "${HOME}/src/other" config --local --unset gitx.account
  run gitx project list
  assert_success
  assert_contains "${output}" "work      ~/src/app    ok"
  assert_contains "${output}" "personal  ~/src/other  unassigned"
  assert_contains "${output}" "personal  ~/src/gone   missing"
  run gitx project list --prune
  assert_success
  run gitx --json project list
  assert_equal "$(jq -c '[.[] | [.alias, .status]]' <<<"${output}")" '[["work","ok"]]'
}

@test "removing an account warns about repositories still assigned to it" {
  gitx project assign work
  run --separate-stderr gitx account remove work --yes
  assert_success
  assert_contains "${stderr}" "1 repositories are assigned to 'work'"
}

@test "rule add, list and remove" {
  mkdir -p "${HOME}/oss"
  run gitx project rule add ~/oss --account personal
  assert_success
  assert_equal "${output}" "added rule 'oss' for ~/oss"
  cd "${HOME}/src"
  run gitx project rule add ./client/../acme --name acme -a work --identity work --ssh-key "${HOME}/.ssh/id_acme"
  assert_success
  assert_contains "${output}" "added rule 'acme' for ~/src/acme"
  assert_equal "$(git config --file "${CFG_DIR}/config" rule.acme.sshKey)" "~/.ssh/id_acme"
  run gitx project rule list
  assert_contains "${output}" "oss   ~/oss       personal  -         -               user"
  assert_contains "${output}" "acme  ~/src/acme  work      work      ~/.ssh/id_acme  user"
  make_repo "${HOME}/oss/lib" origin https://github.com/someone/lib.git
  cd "${HOME}/oss/lib"
  run gitx account current
  assert_equal "${output}" "personal (github.com, farid) - directory rule 'oss' (~/oss)"
  run gitx project rule remove oss
  assert_success
  run --separate-stderr gitx account current
  assert_status 4
}

@test "rule add validates its input and never half-writes a rule" {
  run --separate-stderr gitx project rule add ~/x
  assert_status 2
  assert_contains "${stderr}" "needs at least one of --account, --identity, --ssh-key"
  run --separate-stderr gitx project rule add ~/x --identity nosuch
  assert_status 2
  assert_contains "${stderr}" "unknown identity 'nosuch'"
  run --separate-stderr gitx project rule add ~/x -a nobody
  assert_status 5
  run git config --file "${CFG_DIR}/config" --get-regexp '^rule\.'
  assert_status 1
  gitx project rule add ~/x -a work
  run --separate-stderr gitx project rule add ~/x -a work
  assert_status 2
  assert_contains "${stderr}" "rule 'x' already exists"
  printf '[rule "nixrule"]\n\tpath = ~/n\n\taccount = work\n' >"${CFG_DIR}/declarative.config"
  run --separate-stderr gitx project rule remove nixrule
  assert_status 8
}

@test "rules regenerate gitx's managed git config once git is set up" {
  gitx git setup --yes >/dev/null
  gitx project rule add ~/acme --identity work
  make_repo "${HOME}/acme/app"
  assert_equal "$(git -C "${HOME}/acme/app" config user.email)" "farid@acme.example"
  cd "${HOME}/acme/app"
  run gitx project show
  assert_contains "${output}" "(from directory rule 'acme')"
  gitx project rule remove acme
  assert_equal "$(git -C "${HOME}/acme/app" config user.email)" "me@home.example"
}
