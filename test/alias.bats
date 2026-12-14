#!/usr/bin/env bats
# Extra command names (aliases) such as gx: what they show, `gitx alias`,
# completion, doctor.

bats_require_minimum_version 1.5.0

setup() {
  load helpers
  gitx_sandbox
  # gx: the gitx script started under another name (as a symlink, or through
  # the Nix wrapper, both give gitx that name)
  mkdir -p "${BATS_TEST_TMPDIR}/alias"
  ln -s "${GITX}" "${BATS_TEST_TMPDIR}/alias/gx"
  export PATH="${HOME}/.local/bin:${PATH}"
}

gx() {
  "${GITX_TEST_BASH}" "${BATS_TEST_TMPDIR}/alias/gx" "$@"
}

@test "started as gx: help, hints and errors use gx" {
  run gx help
  assert_contains "${output}" "Usage: gx [flags] <command> [args]"
  assert_contains "${output}" "Run 'gx help <command>' for details."
  run --separate-stderr gx account current
  assert_status 5
  assert_equal "${stderr}" "gx: error: no accounts configured
  hint: add one with: gx account add <provider> <alias>"
  run --separate-stderr gx --json account current
  assert_equal "$(jq -r .error.hint <<<"${stderr}")" "add one with: gx account add <provider> <alias>"
  run gx help git
  # git itself always runs gitx; paths and keys keep their names
  assert_contains "${output}" "git asks 'gitx credential' for HTTPS"
  assert_contains "${output}" "see 'gx account current'"
  assert_contains "${output}" "gitx.helperFallback"
}

@test "started as gx: generated files and previews keep gitx" {
  write_user <<'EOF'
[account "c"]
	host = gitlab.com
EOF
  run gx git setup --dry-run
  assert_contains "${output}" "helper = !gitx credential"
  assert_contains "${output}" "# Regenerate with: gitx git setup"
  gx git setup --yes >/dev/null
  refute_contains "$(cat "${CFG_DIR}/git/gitconfig" "${HOME}/.gitconfig")" "gx"
  run gx git status
  assert_contains "${output}" "~/.config/gitx/git/gitconfig (up to date)"
}

@test "started as gx: completion covers both names" {
  run gx completion bash
  assert_contains "${output}" "complete -F _gitx gitx gx"
  run gitx completion zsh --name gs2
  assert_equal "$(head -1 <<<"${output}")" "#compdef gitx gs2"
}

@test "alias add links the name to the gitx on PATH and records it" {
  run gitx alias add gx
  assert_success
  assert_contains "${output}" "added alias 'gx' (~/.local/bin/gx -> "
  [[ -L ${HOME}/.local/bin/gx ]]
  assert_equal "$(readlink "${HOME}/.local/bin/gx")" "$(type -P gitx)"
  assert_equal "$(git config --file "${CFG_DIR}/config" --get-all gitx.alias)" "gx"
  run "${HOME}/.local/bin/gx" version
  assert_success
  run gitx alias list
  assert_contains "${output}" "gx     ok (~/.local/bin/gx)  user"
  run gitx completion bash
  assert_contains "${output}" "complete -F _gitx gitx gx"
  run --separate-stderr gitx alias add gx
  assert_status 2
  assert_contains "${stderr}" "alias 'gx' already exists"
}

@test "alias add refuses names that are taken, invalid, or would overwrite" {
  mkdir -p "${BATS_TEST_TMPDIR}/other"
  printf '#!/bin/sh\necho ghostscript\n' >"${BATS_TEST_TMPDIR}/other/gs"
  chmod +x "${BATS_TEST_TMPDIR}/other/gs"
  PATH="${BATS_TEST_TMPDIR}/other:${PATH}" run --separate-stderr gitx alias add gs
  assert_status 2
  assert_contains "${stderr}" "'gs' is already a command (${BATS_TEST_TMPDIR}/other/gs)"
  assert_contains "${stderr}" "pass --force"
  [[ ! -e ${HOME}/.local/bin/gs ]]
  run --separate-stderr gitx alias add cd
  assert_status 2
  assert_contains "${stderr}" "'cd' is a shell builtin"
  for bad in gitx "a/b" "-x"; do
    run --separate-stderr gitx alias add -- "${bad}"
    assert_status 2
  done
  mkdir -p "${HOME}/tools"
  printf 'mine\n' >"${HOME}/tools/gz"
  run --separate-stderr gitx alias add gz --dir ~/tools
  assert_status 2
  assert_contains "${stderr}" "~/tools/gz already exists; gitx never overwrites files"
  assert_equal "$(cat "${HOME}/tools/gz")" "mine"
  run git config --file "${CFG_DIR}/config" --get-all gitx.alias
  assert_status 1
}

@test "alias add --force and --dir; a directory off PATH is a warning" {
  mkdir -p "${BATS_TEST_TMPDIR}/other"
  printf '#!/bin/sh\n' >"${BATS_TEST_TMPDIR}/other/gs"
  chmod +x "${BATS_TEST_TMPDIR}/other/gs"
  PATH="${BATS_TEST_TMPDIR}/other:${PATH}" run --separate-stderr gitx alias add gs --force --dir ~/bin
  assert_success
  assert_contains "${stderr}" "~/bin is not on your PATH"
  [[ -L ${HOME}/bin/gs ]]
}

@test "alias remove deletes only its own link" {
  gitx alias add gx
  run gitx alias remove gx
  assert_success
  assert_equal "${output}" "removed alias 'gx' (deleted ~/.local/bin/gx)"
  [[ ! -e ${HOME}/.local/bin/gx ]]
  run git config --file "${CFG_DIR}/config" --get-all gitx.alias
  assert_status 1
  run --separate-stderr gitx alias remove gx
  assert_status 5
  printf '[gitx]\n\talias = nixgx\n' >"${CFG_DIR}/declarative.config"
  run --separate-stderr gitx alias remove nixgx
  assert_status 8
  assert_contains "${stderr}" "programs.gitx.aliases"
}

@test "doctor checks every alias" {
  gitx alias add gx
  run gitx doctor
  assert_contains "${output}" "ok    alias gx: ~/.local/bin/gx"
  mkdir -p "${BATS_TEST_TMPDIR}/other"
  printf '#!/bin/sh\n' >"${BATS_TEST_TMPDIR}/other/gx"
  chmod +x "${BATS_TEST_TMPDIR}/other/gx"
  PATH="${BATS_TEST_TMPDIR}/other:${PATH}" run "${GITX_TEST_BASH}" "${GITX}" doctor
  assert_status 1
  assert_contains "${output}" "FAIL  alias gx: runs another program: ${BATS_TEST_TMPDIR}/other/gx"
  rm "${HOME}/.local/bin/gx"
  run gitx doctor
  assert_contains "${output}" "WARN  alias gx: not on PATH"
}

@test "gitx.alias is validated" {
  printf '[gitx]\n\talias = gitx\n\talias = ok\n\talias = ok\n\talias = "bad name"\n' | write_user
  run --separate-stderr gitx config validate
  assert_status 8
  assert_contains "${stderr}" "gitx.alias 'gitx' is not a valid command name"
  assert_contains "${stderr}" "gitx.alias 'ok' is defined more than once"
  assert_contains "${stderr}" "gitx.alias 'bad name' is not a valid command name"
}
