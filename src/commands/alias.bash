# gitx alias: extra command names such as "gx"

# gitx help alias
help_alias() {
  cat <<'EOF'
Usage: gitx alias <command>

Extra names for gitx, e.g. gx. An alias runs gitx itself: help, hints and
messages show the name you typed; git keeps running 'gitx credential'.

Commands:
  add <name> [--dir <dir>] [--force]
                Link <dir>/<name> (default ~/.local/bin) to the gitx on your
                PATH. Refuses a name another command already has (gs is
                Ghostscript) unless --force; never overwrites a file
  list          Aliases and whether they run gitx
  remove <name> Remove the alias and its link
  sync [--dir <dir>] [--force]
                Make the links match the configuration: link every gitx.alias
                that does not run gitx yet, delete the links gitx made for
                names you removed. Edit the config file, then run sync

In ~/.config/gitx/config, one line per name:
  [gitx]
    alias = gx

With Nix: programs.gitx.aliases = [ "gx" ]; (Home Manager), or
gitx.override { aliases = [ "gx" ]; } for the package. Shell completion covers
every alias: reload it after adding one.
EOF
}

cmd_alias() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    add) cmd_alias_add "$@" ;;
    list | ls) cmd_alias_list "$@" ;;
    remove | rm) cmd_alias_remove "$@" ;;
    sync) cmd_alias_sync "$@" ;;
    "" | help) cli_help alias ;;
    *) die "${EX_USAGE}" "unknown alias command '${sub}'" "run: gitx help alias" ;;
  esac
}

# Configured alias names (both layers, first-seen order).
alias_names() {
  local name seen=$'\n'
  while IFS= read -r name; do
    if [[ -n ${name} ]] && ! util_line_in "${name}" "${seen}"; then
      seen+="${name}"$'\n'
      printf '%s\n' "${name}"
    fi
  done < <(cfg_get_all gitx.alias)
}

# Source layer of an alias (REPLY = nix|user).
alias__source() {
  local i n=${#CFG_KEYS[@]}
  REPLY=""
  for ((i = 0; i < n; i++)); do
    if [[ ${CFG_KEYS[i]} == gitx.alias && ${CFG_VALS[i]} == "$1" ]]; then
      REPLY=${CFG_SRCS[i]}
    fi
  done
}

# State of an alias on PATH (REPLY): ok, missing, or other:<path>.
alias__state() {
  local path
  path=$(command -v "$1" 2>/dev/null || true)
  if [[ -z ${path} || ${path} != /* ]]; then
    REPLY="missing"
  elif doc__is_gitx "${path}"; then
    REPLY="ok"
  else
    REPLY="other:${path}"
  fi
}

# The gitx an alias links to: the one on PATH, by its stable path (e.g.
# ~/.nix-profile/bin/gitx), never a Nix store path.
alias__target() {
  local target
  target=$(command -v gitx 2>/dev/null || true)
  if [[ -z ${target} ]]; then
    die "${EX_NOTFOUND}" "gitx is not on PATH, so an alias would have nothing to run" \
      "install gitx on PATH first (see: gitx doctor)"
  fi
  if ! doc__is_gitx "${target}"; then
    die "${EX_ERROR}" "the gitx on PATH (${target}) is a different program"
  fi
  if util_in_nix_store "${target}"; then
    die "${EX_USAGE}" "gitx is on PATH from the Nix store (${target}); a link to it breaks after an upgrade" \
      "install gitx into a profile (nix profile install), or use programs.gitx.aliases with Home Manager"
  fi
  printf '%s\n' "${target}"
}

# ~/.local/state/gitx/aliases ("<name>\t<link>" lines) records the links gitx
# made, so `alias sync` and `alias remove` delete those and nothing else.
alias__record_file() {
  printf '%s/aliases\n' "${GITX_STATE_DIR}"
}

alias__recorded() {
  local file
  file=$(alias__record_file)
  if [[ -f ${file} ]]; then
    cat -- "${file}"
  fi
}

# alias__record <name> [link]: forget the name's link, then record <link>
# when given.
alias__record() {
  local name=$1 link=${2:-} file tmp line
  if [[ ${link} == *[$'\t\n']* ]]; then
    return 0
  fi
  file=$(alias__record_file)
  mkdir -p -- "$(dirname -- "${file}")"
  tmp="${file}.tmp.$$"
  : >"${tmp}"
  if [[ -f ${file} ]]; then
    while IFS= read -r line; do
      if [[ -n ${line} && ${line%%$'\t'*} != "${name}" ]]; then
        printf '%s\n' "${line}" >>"${tmp}"
      fi
    done <"${file}"
  fi
  if [[ -n ${link} ]]; then
    printf '%s\t%s\n' "${name}" "${link}" >>"${tmp}"
  fi
  mv -f -- "${tmp}" "${file}"
}

# A link gitx may delete: a symlink that runs gitx, or one whose target is
# gone (gitx moved).
alias__is_own_link() {
  [[ -L $1 ]] && { doc__is_gitx "$1" || [[ ! -e $1 ]]; }
}

# alias__link <name> <dir> <force> <target>: make <dir>/<name> a link to
# <target> and record it. Sets REPLY to the link and ALIAS_MADE to 1 when it
# created the link (0 when it was already there). On refusal returns the exit
# code with ALIAS_ERR / ALIAS_HINT set, and changes nothing.
ALIAS_MADE=0
ALIAS_ERR=""
ALIAS_HINT=""

alias__link() {
  local name=$1 dir=$2 force=$3 target=$4 link existing
  ALIAS_MADE=0
  ALIAS_ERR=""
  ALIAS_HINT=""
  REPLY=""
  case $(type -t "${name}" 2>/dev/null || true) in
    builtin | keyword)
      ALIAS_ERR="'${name}' is a shell builtin; an alias with that name would never run"
      return "${EX_USAGE}"
      ;;
    *) ;;
  esac
  # A file at the link path wins over the PATH check: --force cannot help.
  link="${dir%/}/${name}"
  if [[ (-e ${link} || -L ${link}) && (! -L ${link} || $(readlink -- "${link}") != "${target}") ]]; then
    ALIAS_ERR="$(util_tilde "${link}") already exists; gitx never overwrites files"
    ALIAS_HINT="remove it, or pass --dir"
    return "${EX_USAGE}"
  fi
  existing=$(command -v "${name}" 2>/dev/null || true)
  if [[ -n ${existing} ]] && ! doc__is_gitx "${existing}" && ((force == 0)); then
    ALIAS_ERR="'${name}' is already a command ($(util_tilde "${existing}")); an alias would hide it or be hidden by it"
    ALIAS_HINT="pick another name, or pass --force"
    return "${EX_USAGE}"
  fi
  if [[ ! -e ${link} && ! -L ${link} ]]; then
    mkdir -p -- "${dir}"
    ln -s -- "${target}" "${link}"
    ALIAS_MADE=1
  fi
  alias__record "${name}" "${link}"
  alias__state "${name}"
  if [[ ${REPLY} == other:* && ":${PATH}:" == *":${dir%/}:"* ]]; then
    log_warn "'${name}' still runs ${REPLY#other:}, which comes before $(util_tilde "${dir}") on your PATH"
  fi
  REPLY=${link}
}

# Warn when <dir> is not on PATH, so links there are never found.
alias__warn_path() {
  case ":${PATH}:" in
    *":${1%/}:"*) ;;
    *) log_warn "$(util_tilde "$1") is not on your PATH; add it so $2 found" ;;
  esac
}

cmd_alias_add() {
  local name="" dir="" force=0 target link
  while (($# > 0)); do
    case $1 in
      --dir) cli_value "$1" $# "${2:-}" && dir=$2 && shift ;;
      --dir=*) dir=${1#*=} ;;
      --force) force=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for alias add" "run: gitx help alias" ;;
      *)
        if [[ -n ${name} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        name=$1
        ;;
    esac
    shift
  done
  if [[ -z ${name} ]]; then
    die "${EX_USAGE}" "usage: gitx alias add <name> [--dir <dir>] [--force]"
  fi
  cfg_ready
  cfg_require_mutable
  if ! util_valid_name "${name}" || [[ ${name} == gitx ]]; then
    die "${EX_USAGE}" "invalid alias '${name}' (letters, digits, . _ -; not 'gitx')"
  fi
  if util_line_in "${name}" "$(alias_names)"; then
    alias__state "${name}"
    if [[ ${REPLY} == missing ]]; then
      die "${EX_USAGE}" "alias '${name}' is already in your configuration, but not linked yet" "run: gitx alias sync"
    fi
    die "${EX_USAGE}" "alias '${name}' already exists" "see: gitx alias list"
  fi
  target=$(alias__target) || exit $?
  dir=$(util_expand_home "${dir:-${HOME}/.local/bin}")
  alias__link "${name}" "${dir}" "${force}" "${target}" || die "$?" "${ALIAS_ERR}" "${ALIAS_HINT}"
  link=${REPLY}
  cfg_ensure_file
  git config --file "${GITX_CFG_FILE}" --add gitx.alias "${name}"
  cfg_invalidate
  cfg_ready
  alias__warn_path "${dir}" "'${name}' is"
  out_done "added alias '${name}' ($(util_tilde "${link}") -> $(util_tilde "${target}")); open a new terminal for its completion" \
    "$(jq -cn --arg name "${name}" --arg link "${link}" --arg target "${target}" '{added: {alias: $name, link: $link, target: $target}}')"
}

cmd_alias_list() {
  local name rows=$'ALIAS\tSTATUS\tSOURCE\n' json="[]" n=0 status
  cli_no_args "alias list" "$@"
  cfg_ready
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    alias__source "${name}"
    local src=${REPLY}
    alias__state "${name}"
    case ${REPLY} in
      ok) status="ok ($(util_tilde "$(command -v "${name}")"))" ;;
      missing) status="not on PATH" ;;
      *) status="runs another program ($(util_tilde "${REPLY#other:}"))" ;;
    esac
    n=$((n + 1))
    rows+="${name}"$'\t'"${status}"$'\t'"${src}"$'\n'
    json=$(jq -c --arg name "${name}" --arg state "${REPLY%%:*}" --arg source "${src}" \
      '. + [{alias: $name, state: $state, source: $source}]' <<<"${json}")
  done < <(alias_names)
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "${json}" | jq .
  elif [[ ${OPT_QUIET} == 1 ]]; then
    alias_names
  elif ((n == 0)); then
    log_info "no aliases yet (add one with: gitx alias add gx)"
  else
    printf '%s' "${rows}" | out_table
    if [[ ${rows} == *$'\t'"not on PATH"$'\t'* ]]; then
      log_info "link the missing ones with: gitx alias sync"
    fi
  fi
}

cmd_alias_remove() {
  local name=${1:-} candidate removed="" shown="" rname rlink recorded=""
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx alias remove <name>"
  fi
  cfg_ready
  cfg_require_mutable
  if ! util_line_in "${name}" "$(alias_names)"; then
    die "${EX_NOTFOUND}" "alias '${name}' not found" "see: gitx alias list"
  fi
  alias__source "${name}"
  if [[ ${REPLY} == nix ]]; then
    die "${EX_CONFIG}" "alias '${name}' is defined in your Nix configuration" \
      "remove it from programs.gitx.aliases and switch"
  fi
  # remove our links only: the recorded one, and symlinks named <name> that
  # run gitx (links made before gitx recorded them)
  while IFS=$'\t' read -r rname rlink; do
    if [[ ${rname} == "${name}" ]]; then
      recorded=${rlink}
    fi
  done < <(alias__recorded)
  for candidate in "${recorded}" "${HOME}/.local/bin/${name}" "$(command -v "${name}" 2>/dev/null || true)"; do
    if [[ -n ${candidate} ]] && alias__is_own_link "${candidate}" \
      && ! util_line_in "${candidate}" "${removed}"; then
      rm -f -- "${candidate}"
      removed+="${candidate}"$'\n'
      shown+="${shown:+, }$(util_tilde "${candidate}")"
    fi
  done
  alias__record "${name}"
  git config --file "${GITX_CFG_FILE}" --fixed-value --unset-all gitx.alias "${name}" || true
  cfg_invalidate
  cfg_ready
  out_done "removed alias '${name}'${shown:+ (deleted ${shown})}" \
    "$(jq -cn --arg name "${name}" '{removed: {alias: $name}}')"
}

# gitx alias sync: make the links match the configuration, so editing
# gitx.alias in the config file and running sync is the same as add/remove.
# Links of names no longer configured are deleted when gitx made them; a name
# that cannot be linked is reported and the others are still synced.
cmd_alias_sync() {
  local dir="" force=0 name link target="" configured recorded rc=0 code
  local text="" n_changed=0 n_ok=0 n_failed=0 linked_here=0
  local j_added="[]" j_removed="[]" j_unchanged="[]" j_failed="[]"
  while (($# > 0)); do
    case $1 in
      --dir) cli_value "$1" $# "${2:-}" && dir=$2 && shift ;;
      --dir=*) dir=${1#*=} ;;
      --force) force=1 ;;
      *) die "${EX_USAGE}" "unknown argument '$1' for alias sync" "run: gitx help alias" ;;
    esac
    shift
  done
  cfg_ready
  dir=$(util_expand_home "${dir:-${HOME}/.local/bin}")
  configured=$(alias_names)
  recorded=$(alias__recorded)

  # names no longer configured: delete the links gitx made for them
  while IFS=$'\t' read -r name link; do
    if [[ -z ${name} ]] || util_line_in "${name}" "${configured}"; then
      continue
    fi
    if alias__is_own_link "${link}"; then
      rm -f -- "${link}"
      n_changed=$((n_changed + 1))
      text+="removed alias '${name}' (deleted $(util_tilde "${link}"))"$'\n'
      j_removed=$(jq -c --arg name "${name}" --arg link "${link}" '. + [{alias: $name, link: $link}]' <<<"${j_removed}")
    fi
    alias__record "${name}"
  done <<<"${recorded}"

  # configured names: link those that do not run gitx yet
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    alias__state "${name}"
    if [[ ${REPLY} == ok ]]; then
      n_ok=$((n_ok + 1))
      j_unchanged=$(jq -c --arg name "${name}" '. + [$name]' <<<"${j_unchanged}")
      continue
    fi
    alias__source "${name}"
    if [[ ${REPLY} == nix ]]; then
      ALIAS_ERR="alias '${name}' comes from programs.gitx.aliases, but is not on PATH"
      ALIAS_HINT="run: home-manager switch, and check that your profile's bin is on PATH"
      code=${EX_CONFIG}
    else
      if [[ -z ${target} ]]; then
        target=$(alias__target) || exit $?
      fi
      code=0
      alias__link "${name}" "${dir}" "${force}" "${target}" || code=$?
    fi
    if ((code != 0)); then
      n_failed=$((n_failed + 1))
      if ((rc == 0)); then
        rc=${code}
      fi
      if [[ ${OPT_JSON} != 1 ]]; then
        err_report "${code}" "${ALIAS_ERR}" "${ALIAS_HINT}"
      fi
      j_failed=$(jq -c --arg name "${name}" --arg message "${ALIAS_ERR}" --arg hint "${ALIAS_HINT}" \
        '. + [{alias: $name, message: $message, hint: $hint}]' <<<"${j_failed}")
      continue
    fi
    linked_here=1
    if ((ALIAS_MADE == 1)); then
      n_changed=$((n_changed + 1))
      text+="added alias '${name}' ($(util_tilde "${REPLY}") -> $(util_tilde "${target}"))"$'\n'
      j_added=$(jq -c --arg name "${name}" --arg link "${REPLY}" --arg target "${target}" \
        '. + [{alias: $name, link: $link, target: $target}]' <<<"${j_added}")
    else
      n_ok=$((n_ok + 1))
      j_unchanged=$(jq -c --arg name "${name}" '. + [$name]' <<<"${j_unchanged}")
    fi
  done <<<"${configured}"

  if ((linked_here == 1)); then
    alias__warn_path "${dir}" "your aliases are"
  fi
  if [[ ${OPT_JSON} == 1 ]]; then
    jq -n --argjson added "${j_added}" --argjson removed "${j_removed}" \
      --argjson unchanged "${j_unchanged}" --argjson failed "${j_failed}" \
      '{added: $added, removed: $removed, unchanged: $unchanged, failed: $failed}'
  elif [[ ${OPT_QUIET} != 1 ]]; then
    if [[ -n ${text} ]]; then
      out_prog_text "${text%$'\n'}"
      printf '%s\n' "${REPLY}"
    fi
    if ((n_changed > 0)); then
      log_info "open a new terminal for the completion of new names"
    elif ((n_failed == 0 && n_ok == 0)); then
      log_info "no aliases configured (add one with: gitx alias add gx)"
    elif ((n_failed == 0)); then
      log_info "aliases are in sync"
    fi
  fi
  return "${rc}"
}
