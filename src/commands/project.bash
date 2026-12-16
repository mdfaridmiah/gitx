# gitx project: assignments and directory rules

# gitx help project
help_project() {
  cat <<'EOF'
Usage: gitx project <command>

Commands (inside a repository):
  show [--remote <name>]     The account used here and why, the commit identity
                             and SSH command, and where each comes from
  detect [--assign] [--remote <name>]
                             Candidate accounts for the remote, and the one gitx
                             picks without an assignment (--assign: bind it)
  assign <alias> [--remote <name>]
                             Use this account here. Also sets the account's
                             identity (user.name/email) and SSH key
                             (core.sshCommand) in .git/config
  unassign                   Remove the assignment and every value gitx wrote to
                             .git/config (also an identity set with identity use)

Commands (anywhere):
  list [--prune]             Assigned repositories (--prune forgets missing ones)
  rule add <dir> [--account <alias>] [--identity <name>] [--ssh-key <path>] [--name <name>]
                             Apply an account, identity and/or SSH key to every
                             repository under <dir>
  rule list                  Directory rules
  rule remove <name>         Remove a directory rule

An assignment is stored in the repository's .git/config (gitx.account), so it
survives moves and is never committed. Rules apply to future clones too; their
identity and SSH key take effect once 'gitx git setup' has run.
EOF
}

cmd_project() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    show) cmd_project_show "$@" ;;
    detect) cmd_project_detect "$@" ;;
    assign) cmd_project_assign "$@" ;;
    unassign) cmd_project_unassign "$@" ;;
    list | ls) cmd_project_list "$@" ;;
    rule) cmd_project_rule "$@" ;;
    "" | help) cli_help project ;;
    *) die "${EX_USAGE}" "unknown project command '${sub}'" "run: gitx help project" ;;
  esac
}

# Refuse an account whose host does not serve this repository's remote.
cmd__check_account_fits() {
  local alias=$1 host
  host=$(cfg_get "account.${alias}.host")
  if [[ -n ${RES_HOST} ]] && ! account_serves_host "${alias}" "${RES_HOST}"; then
    die "${EX_USAGE}" "account '${alias}' is for ${host}, but this repository's remote (${RES_REMOTE}) is on ${RES_HOST}" \
      "pick an account for ${RES_HOST}, or pass --remote <name>"
  fi
}

cmd_project_assign() {
  local alias="" remote=""
  while (($# > 0)); do
    case $1 in
      --remote) cli_value "$1" $# "${2:-}" && remote=$2 && shift ;;
      --remote=*) remote=${1#*=} ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for project assign" ;;
      *)
        if [[ -n ${alias} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        alias=$1
        ;;
    esac
    shift
  done
  if [[ -z ${alias} ]]; then
    die "${EX_USAGE}" "usage: gitx project assign <alias> [--remote <name>]" \
      "see the candidates with: gitx project detect"
  fi
  cfg_ready
  project_require_repo
  if ! account_find "${alias}"; then
    die "${EX_NOTFOUND}" "account '${alias}' not found" "list accounts with: gitx account list"
  fi
  alias=${REPLY}
  resolve_gather "${remote}"
  cmd__check_account_fits "${alias}"
  project_assign "${alias}"
  out_done "assigned $(util_tilde "${PROJ_TOP}") to '${alias}'${REPLY}" \
    "$(jq -cn --arg alias "${alias}" --arg id "$(account_id "${alias}")" --arg path "${PROJ_TOP}" \
      --arg identity "$(git config --local --get gitx.identity 2>/dev/null || true)" \
      --arg sshKey "$(git config --local --get gitx.sshKey 2>/dev/null || true)" \
      '{assigned: {alias: $alias, id: $id, path: $path,
        identity: (if $identity == "" then null else $identity end),
        sshKey: (if $sshKey == "" then null else $sshKey end)}}')"
}

cmd_project_unassign() {
  local binding
  cli_no_args "project unassign" "$@"
  cfg_load
  project_require_repo
  binding=$(git config --local --get gitx.account 2>/dev/null || true)
  if [[ -z ${binding} && -z $(project__written) ]]; then
    out_done "$(util_tilde "${PROJ_TOP}") is not assigned to an account" '{"unassigned": null}'
    return 0
  fi
  # also undoes an identity or SSH key set without an account (identity use)
  project_clear_written
  if [[ -z ${binding} ]]; then
    out_done "removed gitx's identity settings from $(util_tilde "${PROJ_TOP}")" \
      "$(jq -cn --arg path "${PROJ_TOP}" '{unassigned: {id: null, path: $path}}')"
    return 0
  fi
  git config --local --unset-all gitx.account || true
  project_index_set "${PROJ_COMMON}"
  out_done "$(util_tilde "${PROJ_TOP}") is no longer assigned to '${binding}'" \
    "$(jq -cn --arg id "${binding}" --arg path "${PROJ_TOP}" '{unassigned: {id: $id, path: $path}}')"
}

cmd_project_show() {
  local remote="" rc=0 binding binding_alias="" email name ssh stale
  while (($# > 0)); do
    case $1 in
      --remote) cli_value "$1" $# "${2:-}" && remote=$2 && shift ;;
      --remote=*) remote=${1#*=} ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx project show [--remote <name>]" ;;
    esac
    shift
  done
  cfg_ready
  project_require_repo
  resolve_gather "${remote}"
  resolve_account cli || rc=$?
  binding=${RES_BINDING}
  if [[ -n ${binding} ]] && account_find "${binding}"; then
    binding_alias=${REPLY}
  fi
  name=$(git config --get user.name 2>/dev/null || true)
  email=$(git config --get user.email 2>/dev/null || true)
  ssh=$(git config --get core.sshCommand 2>/dev/null || true)
  stale=""
  if project_identity_stale; then
    stale=$(git config --local --get gitx.identity)
  fi
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg path "${PROJ_TOP}" --arg remote "${RES_REMOTE}" --arg url "${RES_REMOTE_URL}" \
      --arg host "${RES_HOST}" --arg binding "${binding}" --arg bindingAlias "${binding_alias}" \
      --arg alias "${RES_ALIAS}" --arg reason "${RES_REASON}" --arg error "${RES_ERROR}" \
      --arg name "${name}" --arg email "${email}" --arg nameFrom "$(project__origin user.name || true)" \
      --arg emailFrom "$(project__origin user.email || true)" --arg ssh "${ssh}" \
      --arg sshFrom "$(project__origin core.sshCommand || true)" --arg stale "${stale}" \
      --argjson candidates "$(printf '%s\n' "${RES_CANDIDATES}" | jq -cRn '[inputs | select(. != "")]')" \
      'def n: if . == "" then null else . end;
       {path: $path, remote: ($remote | n), url: ($url | n), host: ($host | n),
        assigned: (if $binding == "" then null else {id: $binding, alias: ($bindingAlias | n)} end),
        account: ($alias | n), reason: ($reason | n), error: ($error | n), candidates: $candidates,
        identity: {name: ($name | n), nameFrom: ($nameFrom | n), email: ($email | n), emailFrom: ($emailFrom | n),
                  staleCopyOf: ($stale | n)},
        sshCommand: (if $ssh == "" then null else {value: $ssh, from: $sshFrom} end)}'
    return 0
  fi
  {
    printf 'repository\t%s\n' "$(util_tilde "${PROJ_TOP}")"
    if [[ -n ${RES_REMOTE} ]]; then
      printf 'remote\t%s  %s\n' "${RES_REMOTE}" "${RES_REMOTE_URL}"
    elif [[ -n ${RES_REMOTE_CONFLICT} ]]; then
      printf 'remote\t- (%s)\n' "${RES_REMOTE_CONFLICT}"
    else
      printf 'remote\t-\n'
    fi
    if [[ -n ${binding} ]]; then
      printf 'assigned\t%s\n' "${binding_alias:-${binding} (unknown account)}"
    else
      printf 'assigned\t-\n'
    fi
    if ((rc == 0)); then
      printf 'account\t%s (%s, %s) - %s\n' "${RES_ALIAS}" "$(cfg_get "account.${RES_ALIAS}.host")" \
        "$(cfg_get "account.${RES_ALIAS}.login" "no login")" "${RES_REASON}"
    else
      printf 'account\t- %s\n' "${RES_ERROR}"
    fi
    if [[ -n ${name}${email} ]]; then
      printf 'identity\t%s <%s> (from %s)\n' "${name:--}" "${email:--}" "$(project__origin user.email || project__origin user.name)"
      if [[ -n ${stale} ]]; then
        printf '\tstale: identity %s changed since; refresh with: gitx identity use %s\n' "${stale}" "${stale}"
      fi
    else
      printf 'identity\t- (git has no user.name / user.email here)\n'
    fi
    if [[ -n ${ssh} ]]; then
      printf 'ssh command\t%s (from %s)\n' "${ssh}" "$(project__origin core.sshCommand)"
    fi
  } | out_table
  if ((rc != 0)) && [[ -n ${RES_HINT} ]]; then
    printf '\n%s\n' "${RES_HINT}"
  fi
}

# What gitx would pick here without a project assignment, and the candidates.
cmd_project_detect() {
  local remote="" assign=0 rc=0 name login why candidates rows=""
  while (($# > 0)); do
    case $1 in
      --remote) cli_value "$1" $# "${2:-}" && remote=$2 && shift ;;
      --remote=*) remote=${1#*=} ;;
      --assign) assign=1 ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx project detect [--assign] [--remote <name>]" ;;
    esac
    shift
  done
  cfg_ready
  project_require_repo
  resolve_gather "${remote}"
  RES_BINDING=""
  resolve_account cli || rc=$?
  candidates=""
  if [[ -n ${RES_HOST} ]]; then
    candidates=$(resolve__candidates_for "${RES_HOST}")
  fi
  if ((assign)); then
    if ((rc != 0)); then
      die "${rc}" "cannot detect an account: ${RES_ERROR}" "${RES_HINT}"
    fi
    project_assign "${RES_ALIAS}"
    out_done "assigned $(util_tilde "${PROJ_TOP}") to '${RES_ALIAS}' (${RES_REASON})${REPLY}" \
      "$(jq -cn --arg alias "${RES_ALIAS}" --arg reason "${RES_REASON}" --arg path "${PROJ_TOP}" \
        '{assigned: {alias: $alias, reason: $reason, path: $path}}')"
    return 0
  fi
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg remote "${RES_REMOTE}" --arg host "${RES_HOST}" --arg owner "${RES_OWNER}" \
      --arg alias "${RES_ALIAS}" --arg reason "${RES_REASON}" --arg error "${RES_ERROR}" \
      --argjson candidates "$(printf '%s\n' "${candidates}" | jq -cRn '[inputs | select(. != "")]')" \
      'def n: if . == "" then null else . end;
       {remote: ($remote | n), host: ($host | n), owner: ($owner | n), candidates: $candidates,
        detected: ($alias | n), reason: ($reason | n), error: ($error | n)}'
    return 0
  fi
  {
    printf 'remote\t%s\n' "${RES_REMOTE:--}${RES_REMOTE_URL:+  ${RES_REMOTE_URL}}"
    printf 'host\t%s\n' "${RES_HOST:--}${RES_OWNER:+ (owner ${RES_OWNER})}"
  } | out_table
  if [[ -n ${candidates} ]]; then
    rows=$'\n  CANDIDATE\tLOGIN\tMATCH\n'
    while IFS= read -r name; do
      [[ -n ${name} ]] || continue
      login=$(cfg_get "account.${name}.login" "-")
      why=""
      if [[ -n ${RES_OWNER} && $(util_lower "${login}") == "$(util_lower "${RES_OWNER}")" ]]; then
        why="login is the repository owner"
      fi
      if [[ $(cfg_get "host.$(cfg_get "account.${name}.host").defaultaccount" "") == "${name}" ]]; then
        why+="${why:+; }default for its host"
      fi
      if [[ ${name} == "${RES_ALIAS}" ]]; then
        rows+="* "
      else
        rows+="  "
      fi
      rows+="${name}"$'\t'"${login}"$'\t'"${why:--}"$'\n'
    done <<<"${candidates}"
    printf '%s' "${rows#$'\n'}" | {
      printf '\n'
      out_table
    }
  fi
  printf '\n'
  if ((rc == 0)); then
    printf 'detected: %s - %s\n' "${RES_ALIAS}" "${RES_REASON}"
    if [[ -z $(git config --local --get gitx.account 2>/dev/null || true) ]]; then
      printf 'assign it with: gitx project detect --assign\n'
    fi
  else
    printf 'no single account: %s\n' "${RES_ERROR}"
    if [[ -n ${RES_HINT} ]]; then
      printf '%s\n' "${RES_HINT}"
    fi
  fi
}

cmd_project_list() {
  local prune=0 file line id common top bound status alias rows=$'ACCOUNT\tREPOSITORY\tSTATUS\n' json="[]" n=0
  while (($# > 0)); do
    case $1 in
      --prune) prune=1 ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx project list [--prune]" ;;
    esac
    shift
  done
  cfg_ready
  file=$(project__index_file)
  if [[ -f ${file} ]]; then
    while IFS= read -r line; do
      [[ ${line} == *$'\t'* ]] || continue
      id=${line%%$'\t'*}
      common=${line#*$'\t'}
      top=${common}
      if [[ ${top} == */.git ]]; then
        top=${top%/.git}
      fi
      status="ok"
      if [[ ! -d ${common} ]]; then
        status="missing"
      else
        bound=$(git --git-dir="${common}" config --local --get gitx.account 2>/dev/null || true)
        if [[ -z ${bound} ]]; then
          status="unassigned"
        elif [[ ${bound} != "${id}" ]]; then
          id=${bound}
          project_index_set "${common}" "${id}"
        fi
      fi
      if [[ ${status} != ok ]] && ((prune)); then
        project_index_set "${common}"
        log_info "forgot $(util_tilde "${top}") (${status})"
        continue
      fi
      alias=${id}
      if account_find "${id}"; then
        alias=${REPLY}
      elif [[ ${status} == ok ]]; then
        status="unknown account"
      fi
      n=$((n + 1))
      rows+="${alias}"$'\t'"$(util_tilde "${top}")"$'\t'"${status}"$'\n'
      json=$(jq -c --arg alias "${alias}" --arg id "${id}" --arg path "${top}" --arg status "${status}" \
        '. + [{alias: $alias, id: $id, path: $path, status: $status}]' <<<"${json}")
    done < <(cat "${file}")
  fi
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "${json}" | jq .
    return 0
  fi
  if ((n == 0)); then
    log_info "no assigned repositories yet (assign one with: gitx project assign <alias>)"
    return 0
  fi
  printf '%s' "${rows}" | out_table
}

cmd_project_rule() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    add) cmd_project_rule_add "$@" ;;
    list | ls) cmd_project_rule_list "$@" ;;
    remove | rm) cmd_project_rule_remove "$@" ;;
    "" | help) cli_help project ;;
    *) die "${EX_USAGE}" "unknown project rule command '${sub}'" "run: gitx help project" ;;
  esac
}

# shellcheck disable=SC2088 # literal "~/" prefixes are allowed in paths
cmd_project_rule_add() {
  # --account / -a is a global flag, parsed before this command sees it
  local path="" name="" acct=${OPT_ACCOUNT} ident="" sshkey="" abs
  while (($# > 0)); do
    case $1 in
      --name) cli_value "$1" $# "${2:-}" && name=$2 && shift ;;
      --name=*) name=${1#*=} ;;
      --identity) cli_value "$1" $# "${2:-}" && ident=$2 && shift ;;
      --identity=*) ident=${1#*=} ;;
      --ssh-key) cli_value "$1" $# "${2:-}" && sshkey=$2 && shift ;;
      --ssh-key=*) sshkey=${1#*=} ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for project rule add" ;;
      *)
        if [[ -n ${path} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        path=$1
        ;;
    esac
    shift
  done
  if [[ -z ${path} || -z ${acct}${ident}${sshkey} ]]; then
    die "${EX_USAGE}" "usage: gitx project rule add <dir> [--account <alias>] [--identity <name>] [--ssh-key <path>] [--name <name>]" \
      "a rule needs at least one of --account, --identity, --ssh-key"
  fi
  cfg_ready
  cfg_require_mutable
  abs=$(util_expand_home "${path}")
  if [[ ${abs} != /* ]]; then
    abs="$(pwd -P)/${abs}"
  fi
  abs=$(util_normalize_path "${abs}")
  if [[ ${sshkey} == /* ]]; then
    sshkey=$(util_tilde "$(util_normalize_path "${sshkey}")")
  fi
  if [[ ! -d ${abs} ]]; then
    log_warn "$(util_tilde "${abs}") does not exist yet; the rule applies once it does"
  fi
  if [[ -z ${name} ]]; then
    name=$(basename -- "${abs}" | tr -c 'A-Za-z0-9._\n-' '-')
    name=${name#[._-]}
  fi
  if ! util_valid_name "${name}"; then
    die "${EX_USAGE}" "invalid rule name '${name}' (use letters, digits, . _ -)" "choose one with --name"
  fi
  if cfg_subsection_source rule "${name}"; then
    die "${EX_USAGE}" "rule '${name}' already exists" "remove it first, or choose another name with --name"
  fi
  if [[ -n ${acct} ]]; then
    if ! account_find "${acct}"; then
      die "${EX_NOTFOUND}" "account '${acct}' not found" "list accounts with: gitx account list"
    fi
    acct=${REPLY}
  fi
  cfg_set "rule.${name}.path" "$(util_tilde "${abs}")"
  if [[ -n ${acct} ]]; then
    cfg_set "rule.${name}.account" "${acct}"
  fi
  if [[ -n ${ident} ]]; then
    cfg_set "rule.${name}.identity" "${ident}"
  fi
  if [[ -n ${sshkey} ]]; then
    cfg_set "rule.${name}.sshKey" "${sshkey}"
  fi
  cfg_load
  if ! cfg_validate; then
    git config --file "${GITX_CFG_FILE}" --remove-section "rule.${name}" >/dev/null 2>&1 || true
    die "${EX_USAGE}" "invalid rule: $(util_join_lines "$(printf '%s\n' "${CFG_ERRORS[@]}")")"
  fi
  gitcfg_refresh
  out_done "added rule '${name}' for $(util_tilde "${abs}")" \
    "$(jq -cn --arg name "${name}" --arg path "$(util_tilde "${abs}")" --arg account "${acct}" \
      --arg identity "${ident}" --arg sshKey "${sshkey}" \
      'def n: if . == "" then null else . end;
       {added: {rule: $name, path: $path, account: ($account | n), identity: ($identity | n), sshKey: ($sshKey | n)}}')"
}

cmd_project_rule_list() {
  local name src rows=$'RULE\tPATH\tACCOUNT\tIDENTITY\tSSH KEY\tSOURCE\n' json="[]" n=0
  cli_no_args "project rule list" "$@"
  cfg_ready
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    cfg_subsection_source rule "${name}"
    src=${REPLY}
    n=$((n + 1))
    rows+="${name}"$'\t'"$(cfg_get "rule.${name}.path")"$'\t'"$(cfg_get "rule.${name}.account" "-")"$'\t'
    rows+="$(cfg_get "rule.${name}.identity" "-")"$'\t'"$(cfg_get "rule.${name}.sshkey" "-")"$'\t'"${src}"$'\n'
    json=$(jq -c --arg name "${name}" --arg path "$(cfg_get "rule.${name}.path")" \
      --arg account "$(cfg_get "rule.${name}.account" "")" --arg identity "$(cfg_get "rule.${name}.identity" "")" \
      --arg sshKey "$(cfg_get "rule.${name}.sshkey" "")" --arg source "${src}" \
      'def n: if . == "" then null else . end;
       . + [{name: $name, path: $path, account: ($account | n), identity: ($identity | n),
             sshKey: ($sshKey | n), source: $source}]' <<<"${json}")
  done < <(cfg_subsections rule)
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "${json}" | jq .
  elif ((n == 0)); then
    log_info "no directory rules yet (add one with: gitx project rule add <dir> --account <alias>)"
  else
    printf '%s' "${rows}" | out_table
  fi
}

cmd_project_rule_remove() {
  local name=${1:-}
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx project rule remove <name>"
  fi
  cfg_ready
  cfg_require_mutable
  if ! cfg_subsection_source rule "${name}"; then
    die "${EX_NOTFOUND}" "rule '${name}' not found" "list rules with: gitx project rule list"
  fi
  if [[ ${REPLY} != user ]]; then
    die "${EX_CONFIG}" "rule '${name}' is defined in your Nix configuration" \
      "change it in programs.gitx and switch your Home Manager configuration"
  fi
  git config --file "${GITX_CFG_FILE}" --remove-section "rule.${name}"
  cfg_invalidate
  cfg_ready
  gitcfg_refresh
  out_done "removed rule '${name}'" "$(jq -cn --arg name "${name}" '{removed: {rule: $name}}')"
}
