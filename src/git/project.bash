# project_ - per-repository binding and its best-effort index
#
# The binding is `gitx.account = <account id>` in the repository's common git
# config (shared by all worktrees). `project assign` may also write the
# account's identity (user.*) and SSH key (core.sshCommand); it records that
# in gitx.identity / gitx.sshKey so `unassign` removes only what gitx wrote.
# ~/.local/state/gitx/projects ("<id>\t<common git dir>" lines) remembers
# assigned repositories for `project list`.

PROJ_TOP=""
PROJ_COMMON=""

# Inside a working tree: set PROJ_TOP (top level) and PROJ_COMMON (the
# physical common git dir, which identifies the repository).
project_require_repo() {
  local common
  if ! git_in_worktree; then
    die "${EX_USAGE}" "not inside a git working tree" "cd into a repository first"
  fi
  PROJ_TOP=$(git rev-parse --show-toplevel)
  common=$(git rev-parse --git-common-dir)
  if [[ ${common} != /* ]]; then
    common="$(pwd -P)/${common}"
  fi
  PROJ_COMMON=$(util_physical_dir "${common}") || die "${EX_ERROR}" "cannot locate the git directory"
}

project__index_file() {
  printf '%s/projects\n' "${GITX_STATE_DIR}"
}

# project_index_set <common-dir> [id]: forget the repository, then record it
# with <id> when given. Paths with tabs or newlines are never indexed.
project_index_set() {
  local common=$1 id=${2:-} file tmp line
  file=$(project__index_file)
  if [[ ${common} == *[$'\t\n']* ]]; then
    return 0
  fi
  mkdir -p -- "$(dirname -- "${file}")"
  tmp="${file}.tmp.$$"
  : >"${tmp}"
  if [[ -f ${file} ]]; then
    while IFS= read -r line; do
      if [[ -n ${line} && ${line#*$'\t'} != "${common}" ]]; then
        printf '%s\n' "${line}" >>"${tmp}"
      fi
    done <"${file}"
  fi
  if [[ -n ${id} ]]; then
    printf '%s\t%s\n' "${id}" "${common}" >>"${tmp}"
  fi
  mv -f -- "${tmp}" "${file}"
}

# Values gitx writes for an identity, as "key<TAB>value" lines.
project__identity_values() {
  local ident=$1
  printf 'user.name\t%s\n' "$(cfg_get "identity.${ident}.name" "")"
  printf 'user.email\t%s\n' "$(cfg_get "identity.${ident}.email" "")"
  if cfg_lookup "identity.${ident}.signingkey" && [[ -n ${REPLY} ]]; then
    printf 'user.signingKey\t%s\n' "${REPLY}"
  fi
  if cfg_lookup "identity.${ident}.signingformat" && [[ -n ${REPLY} ]]; then
    printf 'gpg.format\t%s\n' "${REPLY}"
  fi
}

# Every value gitx writes to .git/config is recorded as
# `gitx.written = <key>=<value>`, so gitx can undo exactly its own writes even
# after the identity changed or was removed, and can tell when they are stale.
project__written() {
  git config --local --get-all gitx.written 2>/dev/null || true
}

# project__set_local <key> <value>: write to .git/config, saying so when it
# replaces a value that gitx did not write (gitx's own were cleared first).
project__set_local() {
  local current
  current=$(git config --local --get "$1" 2>/dev/null || true)
  if [[ -n ${current} && ${current} != "$2" ]]; then
    log_warn "replaced $1 in .git/config (was: ${current})"
  fi
  git config --local "$1" "$2"
  git config --local --add gitx.written "$1=$2"
}

# project__clear_keys <key-regex>: undo gitx's writes of matching keys. A
# value the user changed since is kept, with a warning.
project__clear_keys() {
  local re=$1 entry key value current keep=""
  while IFS= read -r entry; do
    [[ -n ${entry} ]] || continue
    key=${entry%%=*}
    value=${entry#*=}
    if [[ ! ${key} =~ ${re} ]]; then
      keep+="${entry}"$'\n'
      continue
    fi
    current=$(git config --local --get "${key}" 2>/dev/null || true)
    if [[ ${current} == "${value}" ]]; then
      git config --local --unset-all "${key}" || true
    elif [[ -n ${current} ]]; then
      log_warn "kept ${key} = ${current} (changed since gitx set it)"
    fi
  done < <(project__written)
  git config --local --unset-all gitx.written 2>/dev/null || true
  while IFS= read -r entry; do
    if [[ -n ${entry} ]]; then
      git config --local --add gitx.written "${entry}"
    fi
  done <<<"${keep}"
}

project_apply_identity() {
  local ident=$1 key value
  project_clear_identity
  while IFS=$'\t' read -r key value; do
    [[ -n ${key} ]] || continue
    project__set_local "${key}" "${value}"
  done < <(project__identity_values "${ident}")
  git config --local gitx.identity "${ident}"
}

project_apply_sshkey() {
  project_clear_sshkey
  project__set_local core.sshCommand "$(gitcfg__ssh_command "$1")"
  git config --local gitx.sshKey "$1"
}

project_clear_identity() {
  project__clear_keys '^(user|gpg)\.'
  git config --local --unset-all gitx.identity 2>/dev/null || true
}

project_clear_sshkey() {
  project__clear_keys '^core\.sshCommand$'
  git config --local --unset-all gitx.sshKey 2>/dev/null || true
}

project_clear_written() {
  project_clear_identity
  project_clear_sshkey
}

# True when the identity gitx copied into .git/config no longer matches the
# identity's current definition (or the identity is gone).
project_identity_stale() {
  local ident want="" have="" key value entry
  ident=$(git config --local --get gitx.identity 2>/dev/null || true)
  if [[ -z ${ident} ]]; then
    return 1
  fi
  if ! cfg_subsection_source identity "${ident}"; then
    return 0
  fi
  while IFS=$'\t' read -r key value; do
    [[ -n ${key} ]] || continue
    want+="$(util_lower "${key}")=${value}"$'\n'
  done < <(project__identity_values "${ident}")
  while IFS= read -r entry; do
    case $(util_lower "${entry%%=*}") in
      user.* | gpg.*) have+="$(util_lower "${entry%%=*}")=${entry#*=}"$'\n' ;;
      *) ;;
    esac
  done < <(project__written)
  [[ $(printf '%s' "${want}" | sort) != "$(printf '%s' "${have}" | sort)" ]]
}

# project_assign <alias>: bind the current repository (PROJ_* set) to an
# account, with its identity and SSH key. Prints what was written (REPLY).
project_assign() {
  local alias=$1 id ident sshkey written=""
  id=$(account_id "${alias}")
  project_clear_written
  git config --local gitx.account "${id}"
  ident=$(cfg_get "account.${alias}.identity" "")
  if [[ -n ${ident} ]]; then
    project_apply_identity "${ident}"
    written+=", identity '${ident}'"
  fi
  sshkey=$(cfg_get "account.${alias}.sshkey" "")
  if [[ -n ${sshkey} ]]; then
    project_apply_sshkey "${sshkey}"
    written+=", SSH key ${sshkey}"
  fi
  project_index_set "${PROJ_COMMON}" "${id}"
  REPLY=${written}
}

# Where a git config value comes from, for display ("~/.gitconfig", ...).
project__origin() {
  local out origin
  out=$(git config --show-origin --get "$1" 2>/dev/null || true)
  if [[ -z ${out} ]]; then
    return 1
  fi
  origin=${out%%$'\t'*}
  origin=${origin#file:}
  if [[ ${origin} != /* && ${origin} == *config ]]; then
    origin=$(util_physical_dir "$(dirname -- "${origin}")" || true)/config
  fi
  case ${origin} in
    "${PROJ_COMMON}/config") origin=".git/config" ;;
    "$(gitcfg_dir)"/rules/*) origin="directory rule '$(basename -- "${origin}" .gitconfig)'" ;;
    command\ line:) origin="command line" ;;
    *) origin=$(util_tilde "${origin}") ;;
  esac
  printf '%s\n' "${origin}"
}
