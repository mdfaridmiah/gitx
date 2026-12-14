#!/usr/bin/env bats
# Configuration: loading, layering (declarative + writable), validation,
# migrations, read-only mode.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
}

@test "no configuration is valid and lists no accounts" {
  run gitx config validate
  assert_success
  assert_contains "${output}" "configuration is valid (0 accounts)"

  run --separate-stderr gitx account list
  assert_success
  assert_contains "${stderr}" "no accounts configured yet"
}

@test "declarative and writable layers are merged" {
  write_decl <<'EOF'
[account "personal"]
	host = github.com
	login = farid
EOF
  write_user <<'EOF'
[gitx]
	schemaVersion = 1
[account "client"]
	host = bitbucket.org
	login = farid-c
EOF
  run gitx account list --json
  assert_success
  assert_equal "$(jq -r '[.[] | "\(.alias):\(.source)"] | join(",")' <<<"${output}")" \
    "personal:nix,client:user"
}

@test "writable scalars override declarative ones" {
  write_decl <<'EOF'
[gitx]
	defaultAccount = personal
[account "personal"]
	host = github.com
[account "work"]
	host = github.com
EOF
  write_user <<'EOF'
[gitx]
	defaultAccount = work
EOF
  run gitx account current --quiet
  assert_success
  assert_equal "${output}" "work"
}

@test "an entity defined in both layers is an error" {
  write_decl <<'EOF'
[account "work"]
	host = github.com
EOF
  write_user <<'EOF'
[account "work"]
	login = other
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "account 'work' is defined in both"
}

@test "unknown sections and keys are reported with their file" {
  write_user <<'EOF'
[acount "typo"]
	host = github.com
[account "ok"]
	host = github.com
	hots = typo
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "${CFG_DIR}/config: unknown section 'acount'"
  assert_contains "${stderr}" "${CFG_DIR}/config: unknown key 'account.ok.hots'"
}

@test "all problems are listed, and as JSON with --json" {
  write_user <<'EOF'
[gitx]
	credentialStore = vault
	defaultAccount = ghost
[account "a"]
	host = nowhere.example
	credential = magic
[identity "me"]
	email = not-an-email
[rule "r"]
	path = relative/path
EOF
  run --separate-stderr gitx config validate --json
  assert_status 8
  errors=$(jq -r '.error.errors[]' <<<"${stderr}")
  assert_contains "${errors}" "credentialStore must be 'keyring' or 'file'"
  assert_contains "${errors}" "unknown account 'ghost'"
  assert_contains "${errors}" "unknown host 'nowhere.example'"
  assert_contains "${errors}" "unknown credential 'magic'"
  assert_contains "${errors}" "identity 'me' needs a name"
  assert_contains "${errors}" "identity 'me' needs a valid email"
  assert_contains "${errors}" "rule 'r' path must be absolute"
  assert_contains "${errors}" "rule 'r' must set at least one of"
}

@test "self-hosted hosts need a supported provider and an https webUrl" {
  write_user <<'EOF'
[host "ghe"]
	provider = github
	webUrl = http://github.acme.corp
[host "forge"]
	provider = sourcehut
	webUrl = https://forge.example
[host "github.com"]
	provider = gitlab
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "host 'ghe' webUrl must be an https:// URL"
  assert_contains "${stderr}" "unsupported provider 'sourcehut'"
  assert_contains "${stderr}" "built in as provider 'github', not 'gitlab'"
}

@test "host defaultAccount must belong to that host" {
  write_user <<'EOF'
[host "github.com"]
	defaultAccount = lab
[account "lab"]
	host = gitlab.com
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "defaultAccount 'lab' belongs to host 'gitlab.com'"
}

@test "account ids must be unique and names valid" {
  write_user <<'EOF'
[account "one"]
	host = github.com
	id = shared
[account "two"]
	host = github.com
	id = shared
[account "bad name"]
	host = github.com
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "account id 'shared' is used by more than one account"
  assert_contains "${stderr}" "invalid account name 'bad name'"
}

@test "tokenFile must be absolute and agree with credential" {
  write_user <<'EOF'
[account "a"]
	host = gitlab.com
	tokenFile = secrets/token
[account "b"]
	host = gitlab.com
	credential = keyring
	tokenFile = /run/secrets/token
[account "c"]
	host = gitlab.com
	credential = gh
EOF
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "account 'a' tokenFile must be an absolute path"
  assert_contains "${stderr}" "account 'b' sets tokenFile but credential is 'keyring'"
  assert_contains "${stderr}" "account 'c' uses credential 'gh' but its provider is 'gitlab'"
}

@test "a malformed config file is a config error naming the file" {
  printf '[account "x"\n  host = github.com\n' >"${CFG_DIR}/config"
  run --separate-stderr gitx account list
  assert_status 8
  assert_contains "${stderr}" "invalid config file ${CFG_DIR}/config"
}

@test "values are taken literally (no globbing, no word splitting)" {
  touch "${HOME}/xa" "${HOME}/xb"
  write_user <<'EOF'
[account "star"]
	host = github.com
	login = x*
EOF
  cd "${HOME}"
  run gitx account show star --json
  assert_success
  assert_equal "$(jq -r .login <<<"${output}")" "x*"
}

@test "a newer schema is refused" {
  write_user <<'EOF'
[gitx]
	schemaVersion = 99
EOF
  run --separate-stderr gitx account list
  assert_status 8
  assert_contains "${stderr}" "schema v99"
  assert_contains "${stderr}" "upgrade gitx"
}

@test "migrations run in order, bump the version and keep a backup" {
  write_user <<'EOF'
[gitx]
	schemaVersion = 1
[account "a"]
	host = github.com
	user = old-key-name
EOF
  run --separate-stderr gitx_eval '
    GITX_SCHEMA_VERSION=2
    cfg_migrate_v1_to_v2() {
      local v
      v=$(git config --file "$1" --get account.a.user)
      git config --file "$1" --unset account.a.user
      git config --file "$1" account.a.login "${v}"
    }
    cfg_ready
    cfg_get account.a.login'
  assert_success
  assert_equal "${output}" "old-key-name"
  assert_contains "${stderr}" "migrating config from schema v1 to v2"
  assert_equal "$(git config --file "${CFG_DIR}/config" --get gitx.schemaversion)" "2"
  backup=$(find "${HOME}/.local/state/gitx/backups" -name config -type f)
  assert_contains "$(cat "${backup}")" "user = old-key-name"
}

@test "read-only mode (gitx.mutable = false) refuses writes" {
  write_decl <<'EOF'
[gitx]
	mutable = false
EOF
  run --separate-stderr gitx_fn cfg_set gitx.defaultAccount x
  assert_status 8
  assert_contains "${stderr}" "configuration is read-only"
  assert_contains "${stderr}" "programs.gitx"
  [[ ! -e ${CFG_DIR}/config ]]

  run --separate-stderr gitx config edit --no-input
  assert_status 8
}

@test "the writable config is created private (0700 dir, 0600 file)" {
  rmdir "${CFG_DIR}"
  run gitx_eval 'cfg_load; cfg_set gitx.defaultAccount someone'
  assert_success
  assert_equal "$(gitx_fn util_file_mode "${CFG_DIR}")" "700"
  assert_equal "$(gitx_fn util_file_mode "${CFG_DIR}/config")" "600"
  assert_equal "$(git config --file "${CFG_DIR}/config" --get gitx.schemaversion)" "1"
}

@test "config show lists entries with their source" {
  write_decl <<'EOF'
[account "personal"]
	host = github.com
EOF
  run gitx config show
  assert_success
  assert_contains "${output}" "account.personal.host"
  assert_contains "${output}" "(nix)"

  run gitx config show --json
  assert_equal "$(jq -r '.entries[0] | "\(.key)=\(.value)@\(.source)"' <<<"${output}")" \
    "account.personal.host=github.com@nix"
}

@test "a built-in host's webUrl cannot be changed" {
  printf '[host "github.com"]\n\twebUrl = https://evil.example\n' | write_user
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "host 'github.com' is built in; its webUrl cannot be changed"
}
