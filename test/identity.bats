#!/usr/bin/env bats
# `gitx identity`: commit identities per repository, directory and account.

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
EOF
  printf '[user]\n\tname = Global Me\n\temail = me@home.example\n' >"${HOME}/.gitconfig"
  gitx identity add work --name "Farid Work" --email farid@acme.example \
    --signing-key "key::ssh-ed25519 AAAAexample" --signing-format ssh
  gitx identity add oss --name "Farid" --email farid@users.example
  make_repo "${HOME}/src/app" origin https://github.com/acme/app.git
}

@test "add stores an identity; invalid input writes nothing" {
  assert_equal "$(git config --file "${CFG_DIR}/config" identity.work.email)" "farid@acme.example"
  assert_equal "$(git config --file "${CFG_DIR}/config" identity.work.signingFormat)" "ssh"
  run --separate-stderr gitx identity add bad --name X --email not-an-email
  assert_status 2
  assert_contains "${stderr}" "identity 'bad' needs a valid email"
  run --separate-stderr gitx identity add bad --name X --email x@y.example --signing-format pgp
  assert_status 2
  assert_contains "${stderr}" "signingFormat must be openpgp, ssh or x509"
  run --separate-stderr gitx --no-input identity add bad --name X
  assert_status 2
  assert_contains "${stderr}" "needs --name and --email"
  run --separate-stderr gitx identity add work --name X --email x@y.example
  assert_status 2
  assert_contains "${stderr}" "identity 'work' already exists"
  run --separate-stderr gitx identity add 'no/slash' --name X --email x@y.example
  assert_status 2
  run git config --file "${CFG_DIR}/config" --get-regexp '^identity\.bad'
  assert_status 1
}

@test "list and show" {
  run gitx identity list
  assert_success
  assert_contains "${output}" "work      Farid Work  farid@acme.example   ssh      -        user"
  assert_contains "${output}" "oss       Farid       farid@users.example  -        -        user"
  run gitx identity list --quiet
  assert_equal "${output}" "work
oss"
  run gitx identity show work
  assert_contains "${output}" "signing key     key::ssh-ed25519 AAAAexample"
  run gitx --json identity show oss
  assert_equal "$(jq -c '[.name, .email, .signingKey, .usedBy]' <<<"${output}")" '["Farid","farid@users.example",null,[]]'
  run --separate-stderr gitx identity show nobody
  assert_status 5
}

@test "use in a repository writes user.* and records it" {
  cd "${HOME}/src/app"
  run gitx identity use work
  assert_success
  assert_equal "${output}" "~/src/app now commits as Farid Work <farid@acme.example> (identity 'work')"
  assert_equal "$(git config user.email)" "farid@acme.example"
  assert_equal "$(git config user.signingKey)" "key::ssh-ed25519 AAAAexample"
  assert_equal "$(git config gpg.format)" "ssh"
  env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
    git commit -q --allow-empty -m test --no-gpg-sign
  assert_equal "$(git log -1 --format='%an <%ae>')" "Farid Work <farid@acme.example>"
  run gitx project show
  assert_contains "${output}" "identity    Farid Work <farid@acme.example> (from .git/config)"
}

@test "switching identities leaves nothing of the previous one behind" {
  cd "${HOME}/src/app"
  gitx identity use work
  gitx identity use --project oss
  assert_equal "$(git config user.email)" "farid@users.example"
  run git config --local user.signingKey
  assert_status 1
  run git config --local gpg.format
  assert_status 1
  assert_equal "$(git config --local --get-all gitx.written | wc -l | tr -d ' ')" "2"
}

@test "use needs a repository, or a --dir / account target, and only one" {
  run --separate-stderr gitx identity use work
  assert_status 2
  assert_contains "${stderr}" "use it for a directory (--dir <dir>) or an account (-a <alias>)"
  run --separate-stderr gitx identity use work --dir ~/x --project
  assert_status 2
  assert_contains "${stderr}" "choose one of --project, --dir and --account"
  run --separate-stderr gitx identity use nobody --dir ~/x
  assert_status 5
}

@test "use -a makes it the account's identity, applied by project assign" {
  run gitx identity use work -a work
  assert_success
  assert_equal "$(git config --file "${CFG_DIR}/config" account.work.identity)" "work"
  cd "${HOME}/src/app"
  gitx project assign work
  assert_equal "$(git config user.email)" "farid@acme.example"
  run gitx identity list
  assert_contains "${output}" "account work"
}

@test "use --dir adds or updates a directory rule that git applies" {
  gitx git setup --yes >/dev/null
  run gitx identity use oss --dir ~/oss
  assert_success
  assert_contains "${output}" "repositories under ~/oss now commit as identity 'oss' (new rule 'oss')"
  make_repo "${HOME}/oss/lib"
  assert_equal "$(git -C "${HOME}/oss/lib" config user.email)" "farid@users.example"
  run gitx identity use work --dir "${HOME}/oss/"
  assert_success
  assert_contains "${output}" "(rule 'oss')"
  assert_equal "$(git -C "${HOME}/oss/lib" config user.email)" "farid@acme.example"
  printf '[rule "nixdir"]\n\tpath = ~/nixdir\n\tidentity = oss\n' >"${CFG_DIR}/declarative.config"
  run --separate-stderr gitx identity use work --dir ~/nixdir
  assert_status 8
}

@test "remove refuses while the identity is used" {
  gitx identity use work -a work
  gitx project rule add ~/w --identity work
  run --separate-stderr gitx identity remove work
  assert_status 2
  assert_contains "${stderr}" "identity 'work' is used by: account work, rule w"
  run gitx identity remove oss
  assert_success
  run gitx identity list --quiet
  assert_equal "${output}" "work"
  printf '[identity "nixid"]\n\tname = N\n\temail = n@x.example\n' >"${CFG_DIR}/declarative.config"
  run --separate-stderr gitx identity remove nixid
  assert_status 8
}

@test "an identity edited later: show flags the stale copy, undo still removes it" {
  cd "${HOME}/src/app"
  gitx identity use work
  git config --file "${CFG_DIR}/config" identity.work.email farid@new.example
  run gitx project show
  assert_contains "${output}" "stale: identity work changed since; refresh with: gitx identity use work"
  run gitx --json project show
  assert_equal "$(jq -r .identity.staleCopyOf <<<"${output}")" "work"
  # what gitx wrote is recorded, so the old copy is removed exactly
  gitx identity use work
  assert_equal "$(git config user.email)" "farid@new.example"
  run gitx project show
  refute_contains "${output}" "stale"
  git config --file "${CFG_DIR}/config" --remove-section identity.work
  gitx project unassign >/dev/null
  run git config --local --get-regexp '^(user|gpg|gitx)\.'
  assert_status 1
}
