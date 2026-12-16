#!/usr/bin/env bats
# gitx <gh|glab|bb|git> use and gitx shell: accounts per terminal, one per
# source. Plain gh runs as its account through a launcher on that
# terminal's PATH; git's credential helper, SSH and commits use git's account;
# the token never enters the shell's environment.

bats_require_minimum_version 1.5.0

GH_BOB="ghp_bobtoken0123456789abcdefghijklmnopq"
GH_ALICE="ghp_alicetoken0123456789abcdefghijklmn"
GL_TOKEN="glpat-katya-token-0123456789"
BB_TOKEN="ATATT3xFfGF0tanyatoken0123456789"

setup() {
  load helpers
  gitx_sandbox
  export GITX_KEYRING=macos
  stub_token "${GH_BOB}" bob 1000 repo -
  stub_token "${GH_ALICE}" alice 1001 repo -
  stub_token "${GL_TOKEN}" katya 42 api -
  stub_token "${BB_TOKEN}" tanya 77 - -
  gh_has_login github.com bob "${GH_BOB}" active
  gh_has_login github.com alice "${GH_ALICE}"
  write_user <<'EOF'
[gitx]
	schemaVersion = 1
	alias = gx
[account "personal"]
	host = github.com
	login = bob
[account "work"]
	host = github.com
	login = alice
	identity = work
[account "lab"]
	host = gitlab.com
	login = katya
[account "client"]
	host = bitbucket.org
	login = tanya
	email = tanya@client.example
[identity "work"]
	name = Alice O'Neil
	email = alice@acme.example
	signingKey = ~/.ssh/alice.pub
	signingFormat = ssh
EOF
  gitx_eval "cfg_ready; secret_set lab '${GL_TOKEN}'; secret_set client '${BB_TOKEN}'"
  SHIMS="${HOME}/.local/state/gitx/shims"
}

# term <script>: an interactive-like shell with gitx's integration loaded.
term() {
  # shellcheck disable=SC2016 # expanded by the inner shell
  "${GITX_TEST_BASH}" -c 'eval "$(gitx shell init bash)"; '"$1"
}

@test "gitx use without the shell integration explains how to get it" {
  SHELL=/bin/zsh run --separate-stderr gitx gh use work
  assert_status 2
  assert_contains "${stderr}" "needs gitx's shell integration"
  assert_contains "${stderr}" "hint: set it up with: gitx shell setup"
  # set up but not loaded in this terminal yet
  printf 'eval "$(gitx shell init zsh)"\n' >"${HOME}/.zshrc"
  SHELL=/bin/zsh run --separate-stderr gitx gh use work
  assert_status 2
  assert_contains "${stderr}" "this terminal has not loaded yet"
  assert_contains "${stderr}" "source ~/.zshrc"
}

@test "plain gh runs as the terminal's account; the token stays out of the shell" {
  run term '
    gitx gh use work
    gitx git use work
    printf "account=%s/%s\n" "${GITX_GH_ACCOUNT}" "${GITX_GIT_ACCOUNT}"
    command -v gh
    gh repo view
    env | grep -c ghp_ || true'
  assert_success
  assert_contains "${output}" "gitx: gh in this terminal now runs as 'work' (alice on github.com)."
  assert_contains "${output}" "gitx: git in this terminal now uses 'work' (alice on github.com). Commits: Alice O'Neil <alice@acme.example>."
  assert_contains "${output}" "account=work/work"
  assert_contains "${output}" "${SHIMS}/github/gh"
  assert_contains "${output}" "gh-stub host=github.com user=alice args=repo view"
  assert_equal "${lines[${#lines[@]} - 1]}" "0"
  # gh's own active account is untouched
  assert_equal "$(cat "${STUB_STATE}/gh/github.com/.active")" "bob"
}

@test "two terminals use two accounts at the same time" {
  local t1 t2
  term 'gitx gh use work 2>/dev/null; for i in 1 2 3; do gh repo view; done' >"${BATS_TEST_TMPDIR}/t1" &
  t1=$!
  term 'gitx gh use personal 2>/dev/null; for i in 1 2 3; do gh repo view; done' >"${BATS_TEST_TMPDIR}/t2" &
  t2=$!
  # only these two: a bare `wait` would also wait for bats' timeout watchdog
  wait "${t1}" "${t2}"
  assert_equal "$(sort -u "${BATS_TEST_TMPDIR}/t1")" "gh-stub host=github.com user=alice args=repo view"
  assert_equal "$(sort -u "${BATS_TEST_TMPDIR}/t2")" "gh-stub host=github.com user=bob args=repo view"
}

@test "switching and --off restore the terminal exactly" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term '
    before=$PATH
    gitx gh use work 2>/dev/null
    gitx git use work 2>/dev/null
    gitx gh use personal 2>/dev/null
    gitx git use personal 2>/dev/null
    gh repo view
    printf "count=%s\n" "${GIT_CONFIG_COUNT-unset}"
    gitx use 2>&1
    gitx use --off 2>&1
    [[ $PATH == "$before" ]] && echo "path restored"
    printf "account=%s count=%s\n" "${GITX_GH_ACCOUNT-unset}${GITX_GIT_ACCOUNT-unset}" "${GIT_CONFIG_COUNT-unset}"
    gh repo view
    gitx use 2>&1'
  assert_success
  assert_contains "${output}" "gh-stub host=github.com user=bob args=repo view"
  assert_contains "${output}" "count=unset"
  assert_contains "${output}" "gitx: this terminal uses 'personal' for gh and git (back to normal with: gitx use --off)"
  assert_contains "${output}" "gitx: this terminal is back to normal: gh, glab and git work as usual"
  assert_contains "${output}" "path restored"
  assert_contains "${output}" "account=unsetunset count=unset"
  assert_contains "${output}" "gh-stub host= user=none args=repo view"
  assert_contains "${output}" "gitx: this terminal uses no gitx account"
}

@test "commits use the account's identity; your own GIT_CONFIG entries stay" {
  make_repo "${HOME}/r"
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term '
    cd "$HOME/r"
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=cat
    gitx git use work 2>/dev/null
    git config user.name; git config user.email; git config user.signingKey; git config gpg.format
    git config core.pager
    gitx use --off 2>/dev/null
    printf "count=%s pager=%s\n" "$GIT_CONFIG_COUNT" "$(git config core.pager)"
    git config user.email || echo "no email"'
  assert_success
  assert_equal "${lines[0]}" "Alice O'Neil"
  assert_equal "${lines[1]}" "alice@acme.example"
  assert_equal "${lines[2]}" "~/.ssh/alice.pub"
  assert_equal "${lines[3]}" "ssh"
  assert_equal "${lines[4]}" "cat"
  assert_equal "${lines[5]}" "count=1 pager=cat"
  assert_equal "${lines[6]}" "no email"
}

@test "git's credential helper uses the terminal's account for its host only" {
  run term '
    gitx git use work 2>/dev/null
    printf "protocol=https\nhost=github.com\n\n" | gitx credential get
    printf "protocol=https\nhost=gitlab.com\n\n" | gitx credential get'
  assert_success
  assert_contains "${output}" "username=alice"
  assert_contains "${output}" "password=${GH_ALICE}"
  assert_contains "${output}" "username=katya"
}

@test "the terminal's account is skipped where it does not fit; --account is not" {
  make_repo "${HOME}/lab" origin https://gitlab.com/katya/api.git
  cd "${HOME}/lab"
  GITX_ACCOUNT=work run gitx glab mr list
  assert_success
  assert_contains "${output}" "glab-stub host=gitlab.com user=katya"
  GITX_ACCOUNT=work run gitx account current
  assert_success
  assert_contains "${output}" "lab"
  run --separate-stderr gitx -a work glab mr list
  assert_status 2
  # a GitLab account for git in this terminal: plain gh keeps gh's own account
  run term 'gitx git use lab 2>/dev/null; gh repo view'
  assert_success
  assert_contains "${output}" "gh-stub host= user=none args=repo view"
}

@test "gh and git use different accounts in one terminal; each turns off alone" {
  make_repo "${HOME}/r"
  run term '
    cd "$HOME/r"
    gitx gh use work 2>&1
    gitx git use personal 2>&1
    gh repo view
    printf "protocol=https\nhost=github.com\n\n" | gitx credential get
    git config user.email || echo "no email"
    gitx use 2>&1
    gitx gh use 2>&1
    gitx gh use --off 2>&1
    gh repo view
    gitx use 2>&1
    gitx git use 2>&1'
  assert_success
  assert_contains "${output}" "gitx: gh in this terminal now runs as 'work' (alice on github.com)."
  assert_contains "${output}" "gitx: git in this terminal now uses 'personal' (bob on github.com)."
  assert_contains "${output}" "gitx: git over SSH to github.com keeps your ssh config; give 'personal' a key with: gitx ssh key personal <key>"
  assert_contains "${output}" "gh-stub host=github.com user=alice args=repo view"
  assert_contains "${output}" "username=bob"
  # work's identity is not git's: git uses personal, which has none
  assert_contains "${output}" "no email"
  assert_contains "${output}" "gitx: this terminal uses 'work' for gh and 'personal' for git (back to normal with: gitx use --off)"
  assert_contains "${output}" "gitx: gh in this terminal runs as 'work' (back to normal with: gitx gh use --off)"
  assert_contains "${output}" "gitx: gh in this terminal is back to normal"
  assert_contains "${output}" "gh-stub host= user=none args=repo view"
  assert_contains "${output}" "gitx: this terminal uses 'personal' for git (back to normal with: gitx use --off)"
  assert_contains "${output}" "gitx: git in this terminal uses 'personal' (back to normal with: gitx git use --off)"
}

@test "a source needs an account of its provider; the terminal stays unchanged" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term 'before=$PATH; gitx gh use lab; echo "rc=$?"; [[ $PATH == "$before" && -z ${GITX_GH_ACCOUNT-} ]] && echo unchanged'
  assert_contains "${output}" "error: 'lab' is a GitLab account, and gh needs a GitHub account"
  assert_contains "${output}" "hint: for glab: gitx glab use lab"
  assert_contains "${output}" "rc=2"
  assert_contains "${output}" "unchanged"
  run term 'gitx glab use lab 2>&1; command -v glab; gh repo view'
  assert_contains "${output}" "gitx: glab in this terminal now runs as 'lab' (katya on gitlab.com)."
  assert_contains "${output}" "${SHIMS}/gitlab/glab"
  assert_contains "${output}" "gh-stub host= user=none args=repo view"
}

@test "gitx use with an account asks for a source; the terminal stays unchanged" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term 'before=$PATH; gitx use work; echo "rc=$?"; [[ $PATH == "$before" && -z ${GITX_GH_ACCOUNT-}${GITX_GIT_ACCOUNT-} ]] && echo unchanged
    gitx use client 2>&1'
  assert_contains "${output}" "error: gitx use needs a source: which tool should run as 'work'?"
  assert_contains "${output}" "hint: run: gitx gh use work (plain gh), or gitx git use work (git push, pull, commits)"
  assert_contains "${output}" "rc=2"
  assert_contains "${output}" "unchanged"
  assert_contains "${output}" "hint: run: gitx bb use client (plain twg), or gitx git use client (git push, pull, commits)"
}

@test "gitx gh -- use reaches gh; help inside the integration is printed, not run" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term '
    gitx -a work gh -- use x
    gitx use --help 2>&1 | head -1
    gitx gh use --help 2>&1 | head -1
    printf "account=%s\n" "${GITX_GH_ACCOUNT-unset}"'
  assert_success
  assert_contains "${output}" "gh-stub host=github.com user=alice args=use x"
  assert_equal "${lines[1]}" "Usage: gitx <gh|glab|bb|git> use [<account> | --off]"
  assert_equal "${lines[2]}" "Usage: gitx <gh|glab|bb|git> use [<account> | --off]"
  assert_contains "${output}" "account=unset"
}

@test "gitx git use says when git does not ask gitx for the account's host" {
  run term 'gitx git use work 2>&1'
  assert_contains "${output}" "gitx: warning: git asks no credential helper for https://github.com, not gitx, so git over HTTPS does not use 'work' yet"
  assert_contains "${output}" "hint: wire git once with: gitx git setup"
  gitx git setup --yes >/dev/null
  run term 'gitx git use work 2>&1'
  assert_success
  refute_contains "${output}" "credential helper"
}

@test "git over SSH uses the account's key for its host; other hosts keep theirs" {
  mkdir -p "${HOME}/.ssh"
  ssh-keygen -q -t ed25519 -N "" -C alice -f "${HOME}/.ssh/alice"
  gitx ssh key work ~/.ssh/alice >/dev/null
  make_repo "${HOME}/r" origin git@github.com:acme/tool.git lab git@gitlab.com:katya/api.git
  git -C "${HOME}/r" config core.sshCommand "ssh -o Mine=yes"
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term '
    cd "$HOME/r"
    gitx git use work 2>&1
    git ls-remote origin >/dev/null 2>&1
    git ls-remote lab >/dev/null 2>&1
    gitx ssh command -p 2222 -o SendEnv=GIT_PROTOCOL git@github.com "git-upload-pack x"
    gitx git use --off 2>&1
    git config core.sshCommand'
  assert_success
  assert_contains "${output}" "SSH key: ~/.ssh/alice."
  assert_contains "${output}" "ssh -i ~/'.ssh/alice' -o IdentitiesOnly=yes"
  assert_equal "${lines[${#lines[@]} - 1]}" "ssh -o Mine=yes"
  run cat "${STUB_STATE}/ssh.argv"
  assert_equal "${lines[0]}" "-i ${HOME}/.ssh/alice -o IdentitiesOnly=yes -o SendEnv=GIT_PROTOCOL git@github.com git-upload-pack 'acme/tool.git'"
  assert_equal "${lines[1]}" "-o Mine=yes -o SendEnv=GIT_PROTOCOL git@gitlab.com git-upload-pack 'katya/api.git'"
  # outside a repository, without a key: plain ssh
  GITX_GIT_ACCOUNT=personal run gitx ssh command git@github.com
  assert_equal "${output}" "ssh"
}

@test "plain twg runs as the terminal's Bitbucket account" {
  run term 'gitx bb use client 2>&1; command -v twg; twg bitbucket workspace list'
  assert_success
  assert_contains "${output}" "gitx: twg in this terminal now runs as 'client' (tanya on bitbucket.org)."
  assert_contains "${output}" "${SHIMS}/bitbucket/twg"
  assert_contains "${output}" "twg-stub email=tanya@client.example user=tanya args=bitbucket workspace list"
}

@test "gh's commands for its own logins bypass the terminal's account" {
  run term 'gitx gh use work 2>/dev/null; printf "%s\n" "'"${GH_ALICE}"'" | gh auth login --hostname github.com --with-token'
  assert_success
  assert_equal "$(cat "${STUB_STATE}/gh/github.com/.active")" "alice"
}

@test "gitx never runs its own launchers" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term 'gitx gh use work 2>/dev/null; gitx -a work exec -- sh -c "printf %s \"\$PATH\""'
  assert_success
  refute_contains "${output}" "${SHIMS}"
}

@test "unknown account: an error, and the terminal is unchanged" {
  # shellcheck disable=SC2016 # expanded by the inner shell
  run term 'before=$PATH; gitx gh use nobody; echo "rc=$?"; [[ $PATH == "$before" && -z ${GITX_GH_ACCOUNT-} ]] && echo unchanged'
  assert_contains "${output}" "account 'nobody' not found"
  assert_contains "${output}" "rc=5"
  assert_contains "${output}" "unchanged"
}

@test "aliases get the integration too" {
  ln -s "${BATS_TEST_TMPDIR}/bin/gitx" "${BATS_TEST_TMPDIR}/bin/gx"
  run term 'gx gh use work 2>/dev/null; gh repo view; complete -p gx'
  assert_success
  assert_contains "${output}" "user=alice"
  assert_contains "${output}" "complete -F _gitx"
}

@test "shell init is valid zsh and bash" {
  run gitx shell init bash
  assert_success
  "${GITX_TEST_BASH}" -n <(gitx shell init bash)
  if command -v zsh >/dev/null; then
    zsh -n <(gitx shell init zsh)
    # without compinit, completion is skipped instead of failing
    run zsh -f -c 'eval "$(gitx shell init zsh)" && echo loaded'
    assert_equal "${output}" "loaded"
  fi
  run --separate-stderr gitx shell init fish
  assert_status 7
}

@test "shell setup appends one block; rollback restores the file byte for byte" {
  export ZDOTDIR="${HOME}/zdot"
  mkdir -p "${ZDOTDIR}"
  printf 'export EDITOR=vi' >"${ZDOTDIR}/.zshrc"
  cp "${ZDOTDIR}/.zshrc" "${BATS_TEST_TMPDIR}/zshrc.orig"
  run gitx shell setup zsh --dry-run
  assert_contains "${output}" "Would append this block to ~/zdot/.zshrc"
  cmp "${ZDOTDIR}/.zshrc" "${BATS_TEST_TMPDIR}/zshrc.orig"
  run gitx shell setup zsh --yes
  assert_success
  assert_equal "$(cat "${ZDOTDIR}/.zshrc")" 'export EDITOR=vi

# >>> gitx shell integration (remove with: gitx shell rollback) >>>
if command -v gitx >/dev/null 2>&1; then eval "$(gitx shell init zsh)"; fi
# <<< gitx shell integration <<<'
  run gitx shell setup zsh --yes
  assert_contains "${output}" "already loads gitx's shell integration"
  run gitx shell rollback --yes
  assert_success
  cmp "${ZDOTDIR}/.zshrc" "${BATS_TEST_TMPDIR}/zshrc.orig"
  run gitx shell rollback --yes
  assert_contains "${output}" "nothing to roll back"
}

@test "shell rollback removes a file it created and keeps later edits" {
  SHELL=/bin/bash gitx shell setup --yes >/dev/null
  run gitx shell rollback --yes
  assert_success
  [[ ! -e ${HOME}/.bashrc ]]
  printf 'alias ll="ls -l"\n' >"${HOME}/.bashrc"
  gitx shell setup bash --yes >/dev/null
  printf 'export PAGER=less\n' >>"${HOME}/.bashrc"
  run gitx shell rollback --yes
  assert_success
  assert_equal "$(cat "${HOME}/.bashrc")" 'alias ll="ls -l"

export PAGER=less'
}

@test "shell setup leaves a Nix-managed startup file alone" {
  [[ -d /nix/store ]] || skip "needs a Nix store"
  ln -s "$(find /nix/store -maxdepth 1 -name '*.drv' -print -quit)" "${HOME}/.zshrc"
  run gitx shell setup zsh --yes
  assert_success
  assert_contains "${output}" "~/.zshrc is managed by Nix (Home Manager); gitx does not edit it"
  assert_contains "${output}" "programs.gitx.enableZshIntegration = true;"
  [[ -L ${HOME}/.zshrc ]]
}
