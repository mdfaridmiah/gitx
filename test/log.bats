#!/usr/bin/env bats
# Secret redaction: every diagnostic passes through log_scrub.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
}

scrub() {
  gitx_fn log_scrub "$1"
}

@test "redacts well-known token shapes" {
  run scrub "a ghp_abcdefghijklmnopqrstuvwxyz0123456789 b"
  assert_equal "${output}" "a ghp_[REDACTED] b"

  run scrub "github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz"
  assert_equal "${output}" "github_pat_[REDACTED]"

  run scrub "glpat-abcdefghij1234567890"
  assert_equal "${output}" "glpat-[REDACTED]"

  run scrub "ATATT3xFfGF0abcdefghijklmnopqrstuvwxyz"
  assert_equal "${output}" "ATATT[REDACTED]"

  run scrub "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
  assert_equal "${output}" "[REDACTED-JWT]"
}

@test "redacts headers, URL passwords and key=value secrets" {
  run scrub "Authorization: Bearer abc.def-123"
  assert_equal "${output}" "Authorization: Bearer [REDACTED]"

  run scrub "PRIVATE-TOKEN: sekrit-value"
  assert_equal "${output}" "PRIVATE-TOKEN: [REDACTED]"

  run scrub "https://user:hunter2@example.com/repo.git"
  assert_equal "${output}" "https://user:[REDACTED]@example.com/repo.git"

  run scrub "password=hunter22 GH_TOKEN=abc123xyz"
  assert_equal "${output}" "password=[REDACTED] GH_TOKEN=[REDACTED]"
}

@test "leaves ordinary text alone" {
  run scrub "using account 'work' (repository owner 'acme' matches login)"
  assert_equal "${output}" "using account 'work' (repository owner 'acme' matches login)"
}

@test "redacts registered secret values of any shape" {
  run --separate-stderr gitx_eval '
    OPT_DEBUG=1
    log_register_secret "plain-canary-value-42"
    log_debug "token is plain-canary-value-42!"'
  assert_success
  assert_contains "${stderr}" "token is [REDACTED]!"
  refute_contains "${stderr}" "plain-canary-value-42"
}

@test "error messages are scrubbed too" {
  run --separate-stderr gitx_eval 'die 3 "bad token ghp_abcdefghijklmnopqrstuvwxyz0123456789"'
  assert_status 3
  refute_contains "${stderr}" "abcdefghijklmnopqrstuvwxyz0123456789"
}
