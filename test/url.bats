#!/usr/bin/env bats
# Remote URL parsing.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
}

# parse <url> -> "scheme|user|host|port|owner|repo"
parse() {
  gitx_eval "git_parse_url '$1' && printf '%s|%s|%s|%s|%s|%s\n' \
    \"\${GIT_URL_SCHEME}\" \"\${GIT_URL_USER}\" \"\${GIT_URL_HOST}\" \
    \"\${GIT_URL_PORT}\" \"\${GIT_URL_OWNER}\" \"\${GIT_URL_REPO}\""
}

@test "https URLs" {
  run parse "https://github.com/acme/tool.git"
  assert_equal "${output}" "https||github.com||acme|tool"

  run parse "https://farid@GitHub.com/acme/tool"
  assert_equal "${output}" "https|farid|github.com||acme|tool"

  run parse "https://gitlab.acme.io:8443/group/sub/project.git/"
  assert_equal "${output}" "https||gitlab.acme.io|8443|group/sub|project"
}

@test "passwords in userinfo are discarded" {
  run parse "https://farid:hunter2@github.com/acme/tool.git"
  assert_equal "${output}" "https|farid|github.com||acme|tool"
  refute_contains "${output}" "hunter2"
}

@test "ssh and scp-like URLs" {
  run parse "git@github.com:acme/tool.git"
  assert_equal "${output}" "ssh|git|github.com||acme|tool"

  run parse "ssh://git@ssh.github.com:443/acme/tool.git"
  assert_equal "${output}" "ssh|git|ssh.github.com|443|acme|tool"

  run parse "github.com-work:acme/tool"
  assert_equal "${output}" "ssh||github.com-work||acme|tool"
}

@test "local paths and other schemes are not remotes" {
  run parse "/srv/git/tool.git"
  assert_status 1
  run parse "file:///srv/git/tool.git"
  assert_status 1
  run parse "./relative"
  assert_status 1
}
