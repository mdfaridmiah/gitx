# gitx shell: init, setup, rollback of the shell integration

SHELL_MARK_BEGIN="# >>> gitx shell integration (remove with: gitx shell rollback) >>>"
SHELL_MARK_END="# <<< gitx shell integration <<<"
SHELLS="zsh bash"

# gitx help shell
help_shell() {
  cat <<'EOF'
Usage: gitx shell <command>

Commands:
  setup [zsh|bash] [--dry-run]
                Add the integration to ~/.zshrc or ~/.bashrc (default: your
                login shell), after a backup. With Home Manager, use
                programs.gitx.enableZshIntegration instead
  rollback [--dry-run]
                Remove what gitx shell setup added
  init <zsh|bash>
                Print the integration: gitx use, and completion. For your
                own startup file: eval "$(gitx shell init zsh)"

The integration defines a function per name (gitx and each alias) that runs
'use' in the current shell and everything else unchanged. zsh completion
needs compinit loaded before it.
EOF
}

# gitx shell <command>
cmd_shell() {
  local sub=${1:-}
  shift || true
  case ${sub} in
    init) cmd_shell_init "$@" ;;
    setup) cmd_shell_setup "$@" ;;
    rollback) cmd_shell_rollback "$@" ;;
    "" | help) cli_help shell ;;
    *) die "${EX_USAGE}" "unknown shell command '${sub}'" "run: gitx help shell" ;;
  esac
}

shell__check() {
  case $1 in
    zsh | bash) ;;
    "") die "${EX_USAGE}" "which shell? (supported: zsh, bash)" "e.g.: gitx shell setup zsh" ;;
    *) die "${EX_UNSUPPORTED}" "no shell integration for '$1' (supported: zsh, bash)" ;;
  esac
}

# The shell to set up when none is named: the login shell.
shell__default() {
  local name
  name=$(basename -- "${SHELL:-}")
  case ${name} in
    zsh | bash) printf '%s\n' "${name}" ;;
    *) printf '\n' ;;
  esac
}

# The startup file an interactive shell reads.
shell__rc_file() {
  case $1 in
    zsh) printf '%s/.zshrc\n' "${ZDOTDIR:-${HOME}}" ;;
    *) printf '%s/.bashrc\n' "${HOME}" ;;
  esac
}

# The startup file that loads the integration, for the current login shell
# (REPLY; empty when none does).
shell__loaded_from() {
  local shell file
  REPLY=""
  shell=$(shell__default)
  if [[ -z ${shell} ]]; then
    return 0
  fi
  file=$(shell__rc_file "${shell}")
  if [[ -f ${file} ]] && grep -qF -- "gitx shell init" "${file}"; then
    REPLY=${file}
  fi
}

shell__state_file() {
  printf '%s/shell-setup-%s\n' "${GITX_STATE_DIR}" "$1"
}

shell__block() {
  REPLY="${SHELL_MARK_BEGIN}"$'\n'
  REPLY+="if command -v gitx >/dev/null 2>&1; then eval \"\$(gitx shell init $1)\"; fi"$'\n'
  REPLY+="${SHELL_MARK_END}"$'\n'
}

# gitx shell init <zsh|bash>: the integration script. For gitx and each alias
# a function that runs `use` through the shell (so it can change this
# terminal) and everything else unchanged, plus completion.
cmd_shell_init() {
  local shell=${1:-} names name
  if (($# > 1)); then
    die "${EX_USAGE}" "usage: gitx shell init <zsh|bash>"
  fi
  shell__check "${shell}"
  names="gitx ${GITX_PROG} $( (cfg_load && alias_names) 2>/dev/null | tr '\n' ' ' || true)"
  REPLY=""
  for name in ${names}; do
    if util_valid_name "${name}" && [[ " ${REPLY} " != *" ${name} "* ]]; then
      REPLY+="${REPLY:+ }${name}"
    fi
  done
  names=${REPLY}
  printf '# gitx shell integration for %s: gitx [gh|glab|bb|git] use <account> sets the account of this terminal.\n' "${shell}"
  for name in ${names}; do
    # gitx prints only shell code on stdout here (see main).
    # shellcheck disable=SC2016 # shell code for the user's shell
    printf '%s() {\n  case "${1-}:${2-}" in\n    use:* | gh:use | glab:use | bb:use | git:use)\n      local __gitx_code\n      __gitx_code=$(GITX_SHELL_PATH=$PATH command %s "$@") || return\n      eval "$__gitx_code"\n      ;;\n    *) command %s "$@" ;;\n  esac\n}\n' \
      "${name}" "${name}" "${name}"
  done
  case ${shell} in
    zsh) completion_zsh "${names}" ;;
    *) completion_bash "${names}" ;;
  esac
}

# A startup file gitx must not edit: Nix-managed (a link into the store) or
# not writable.
shell__rc_mode() {
  local real
  if [[ -L $1 ]]; then
    real=$(util_resolve_file "$1" 2>/dev/null || true)
    if [[ ${real} == /nix/store/* ]]; then
      printf 'nix\n'
      return 0
    fi
  fi
  if [[ -e $1 && ! -w $1 ]] || [[ ! -e $1 && ! -w $(dirname -- "$1") ]]; then
    printf 'readonly\n'
    return 0
  fi
  printf 'writable\n'
}

cmd_shell_setup() {
  local shell="" dry=0 target block mode
  while (($# > 0)); do
    case $1 in
      --dry-run | -n) dry=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for shell setup" "run: gitx help shell" ;;
      *)
        if [[ -n ${shell} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        shell=$1
        ;;
    esac
    shift
  done
  shell=${shell:-$(shell__default)}
  shell__check "${shell}"
  target=$(shell__rc_file "${shell}")
  if [[ -f ${target} ]] && grep -qF -- "gitx shell init" "${target}"; then
    out_done "$(util_tilde "${target}") already loads gitx's shell integration" \
      "$(jq -cn --arg file "${target}" '{changed: false, file: $file}')"
    return 0
  fi
  mode=$(shell__rc_mode "${target}")
  case ${mode} in
    nix)
      log_warn "$(util_tilde "${target}") is managed by Nix (Home Manager); gitx does not edit it"
      if [[ ${OPT_QUIET} != 1 && ${OPT_JSON} != 1 ]]; then
        printf '\nLoad it from your Home Manager configuration, then switch:\n'
        printf '    programs.gitx.enable%sIntegration = true;    # the default with the gitx module, or:\n' \
          "$([[ ${shell} == zsh ]] && printf Zsh || printf Bash)"
        printf '    programs.%s.%s = %s;\n' "${shell}" \
          "$([[ ${shell} == zsh ]] && printf initContent || printf initExtra)" \
          "''eval \"\$(gitx shell init ${shell})\"''"
      fi
      return 0
      ;;
    readonly)
      die "${EX_ERROR}" "$(util_tilde "${target}") is not writable" \
        "add this line to it yourself: eval \"\$(gitx shell init ${shell})\""
      ;;
    *) ;;
  esac
  shell__block "${shell}"
  block=${REPLY}
  if [[ ${OPT_QUIET} != 1 && ${OPT_JSON} != 1 ]]; then
    printf '%s this block to %s%s:\n' "$( ((dry)) && printf 'Would append' || printf 'Appending')" \
      "$(util_tilde "${target}")" "$([[ -e ${target} ]] && printf ' (after a backup)')"
    printf '    %s\n' "${block%$'\n'}" | sed 's/^\([^ ]\)/    \1/'
  fi
  if ((dry)); then
    return 0
  fi
  confirm_or_die "Add it to $(util_tilde "${target}")?"
  block_append "${target}" "${block}" "$(shell__state_file "${shell}")"
  out_done "gitx's shell integration is set up in $(util_tilde "${target}"); open a new terminal (or run: source $(util_tilde "${target}")), then: gitx gh use <account> or gitx git use <account>" \
    "$(jq -cn --arg file "${target}" '{changed: true, file: $file}')"
}

cmd_shell_rollback() {
  local dry shell state target any=0 files="[]"
  cli_dry_run "shell rollback" "$@"
  dry=${REPLY}
  for shell in ${SHELLS}; do
    state=$(shell__state_file "${shell}")
    target=$(git config --file "${state}" --get setup.file 2>/dev/null || true)
    if [[ -z ${target} ]]; then
      continue
    fi
    any=1
    files=$(jq -c --arg f "${target}" '. + [$f]' <<<"${files}")
    if ((dry)); then
      if [[ ${OPT_JSON} != 1 ]]; then
        printf 'Would remove the gitx shell integration from %s\n' "$(util_tilde "${target}")"
      fi
      continue
    fi
    block_remove "${state}" "gitx shell integration"
    rm -f -- "${state}"
  done
  if ((any == 0)); then
    out_done "nothing to roll back: gitx shell setup has not been run" '{"rolledBack": false}'
    return 0
  fi
  if ((dry)); then
    if [[ ${OPT_JSON} == 1 ]]; then
      jq -cn --argjson files "${files}" '{dryRun: true, removeFrom: $files}'
    fi
    return 0
  fi
  out_done "rolled back gitx's shell integration; open a new terminal for it to take effect" \
    "$(jq -cn --argjson files "${files}" '{rolledBack: true, files: $files}')"
}
