#!/usr/bin/env bats
# Self-hosted instances and provider metadata.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
}

@test "host add records a self-hosted instance with a derived id" {
  run gitx host add gitlab https://gitlab.acme.io/
  assert_success
  assert_contains "${output}" "added host 'gitlab.acme.io'"
  assert_equal "$(git config --file "${CFG_DIR}/config" host.gitlab.acme.io.provider)" "gitlab"
  assert_equal "$(git config --file "${CFG_DIR}/config" host.gitlab.acme.io.weburl)" "https://gitlab.acme.io"
}

@test "host add with id, ssh host and API URL; show and JSON" {
  run gitx host add github https://github.acme.corp --id ghe --ssh-host ssh.github.acme.corp:2222
  assert_success
  run gitx host show ghe --json
  assert_success
  assert_equal "$(jq -r '"\(.provider) \(.webUrl) \(.apiUrl) \(.sshHost)"' <<<"${output}")" \
    "github https://github.acme.corp https://github.acme.corp/api/v3 ssh.github.acme.corp:2222"
}

@test "host add: ports become part of the id" {
  run gitx host add gitlab https://git.example.com:8443
  assert_success
  assert_contains "${output}" "added host 'git.example.com-8443'"
  run gitx host show git.example.com-8443 --json
  assert_equal "$(jq -r .authority <<<"${output}")" "git.example.com:8443"
}

@test "host add refuses plain http except for localhost" {
  run --separate-stderr gitx host add gitlab http://gitlab.acme.io
  assert_status 2
  assert_contains "${stderr}" "must be https://"

  run gitx host add gitlab http://127.0.0.1:8080 --id local
  assert_success
}

@test "host add: unsupported provider, duplicates, built-in names" {
  run --separate-stderr gitx host add gitea https://gitea.example
  assert_status 7
  gitx host add gitlab https://gitlab.acme.io
  run --separate-stderr gitx host add gitlab https://gitlab.acme.io
  assert_status 2
  run --separate-stderr gitx host add github https://github.com
  assert_status 2
}

@test "host list shows built-in and configured hosts with their accounts" {
  gitx host add gitlab https://gitlab.acme.io
  gitx account add gitlab.acme.io company --no-login
  run gitx host list
  assert_success
  assert_contains "${output}" "github.com"
  assert_contains "${output}" "bitbucket.org"
  assert_contains "${output}" "gitlab.acme.io  gitlab"
  assert_contains "${output}" "company"
  run gitx host list --json
  assert_equal "$(jq -r '.[] | select(.host == "gitlab.acme.io") | .accounts[0]' <<<"${output}")" "company"
}

@test "host remove refuses hosts with accounts, then removes" {
  gitx host add gitlab https://gitlab.acme.io
  gitx account add gitlab.acme.io company --no-login
  run --separate-stderr gitx host remove gitlab.acme.io --yes
  assert_status 2
  assert_contains "${stderr}" "still has accounts: company"
  gitx account remove company --yes
  run gitx host remove gitlab.acme.io --yes
  assert_success
  run --separate-stderr gitx host show gitlab.acme.io
  assert_status 5
}

@test "provider list and show report the CLI and capabilities" {
  run gitx provider list
  assert_success
  assert_contains "${output}" "github     gh"
  assert_contains "${output}" "bitbucket  twg"
  run gitx provider show gitlab --json
  assert_success
  assert_equal "$(jq -r '.capabilities | join(",")' <<<"${output}")" "whoami,git_username,exec"
  assert_equal "$(jq -r .cli <<<"${output}")" "glab"
}
