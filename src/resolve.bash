# resolve_ - which account applies here (see docs/architecture.md)

# Context (inputs). Filled by resolve_gather or directly by tests/helpers.
RES_EXPLICIT=""
# 1 when RES_EXPLICIT comes from the environment (GITX_ACCOUNT, or a
# terminal's account for one source, see gitx use): it applies where it fits
# and is skipped elsewhere, unlike --account. RES_EXPLICIT_VAR names it.
RES_EXPLICIT_ENV=0
RES_EXPLICIT_VAR=""
RES_BINDING=""
RES_CWD=""
RES_IN_REPO=0
RES_REMOTE=""
RES_REMOTE_URL=""
RES_REMOTE_CONFLICT=""
RES_HOST=""
RES_OWNER=""
RES_URL_USER=""
# Only consider accounts of this provider (passthrough commands).
RES_PROVIDER=""
# Results.
RES_ALIAS=""
RES_REASON=""
RES_CANDIDATES=""
RES_ERROR=""
RES_HINT=""

# resolve_reset [<source>]: <source> is what asks (gh, glab, bb or git, the
# default): --account, then GITX_ACCOUNT (set by gitx exec for its command, so
# it beats the terminal's choice), then the terminal's account for <source>.
resolve_reset() {
  use__var "${1:-git}"
  RES_EXPLICIT_ENV=0
  RES_EXPLICIT_VAR=""
  if [[ -n ${OPT_ACCOUNT} ]]; then
    RES_EXPLICIT=${OPT_ACCOUNT}
  elif [[ -n ${GITX_ACCOUNT:-} ]]; then
    RES_EXPLICIT=${GITX_ACCOUNT} RES_EXPLICIT_ENV=1 RES_EXPLICIT_VAR=GITX_ACCOUNT
  else
    RES_EXPLICIT=${!REPLY:-}
    if [[ -n ${RES_EXPLICIT} ]]; then
      RES_EXPLICIT_ENV=1 RES_EXPLICIT_VAR=${REPLY}
    fi
  fi
  RES_BINDING="" RES_IN_REPO=0 RES_REMOTE="" RES_REMOTE_URL="" RES_REMOTE_CONFLICT=""
  RES_HOST="" RES_OWNER="" RES_URL_USER="" RES_PROVIDER=""
  RES_CWD=$(pwd -P)
}

# Why an account from the environment applies, in REPLY.
resolve__explicit_reason() {
  case ${RES_EXPLICIT_VAR} in
    GITX_ACCOUNT) REPLY="GITX_ACCOUNT" ;;
    *)
      use__label_of_var "${RES_EXPLICIT_VAR}"
      REPLY="this terminal's account for ${REPLY} (${RES_EXPLICIT_VAR})"
      ;;
  esac
}

# Choose the remote that the current operation targets (sets RES_REMOTE*).
resolve__pick_remote() {
  local explicit=$1 branch remote remotes first r host hosts="" listing=""
  if [[ -n ${explicit} ]]; then
    if ! git remote get-url -- "${explicit}" >/dev/null 2>&1; then
      die "${EX_NOTFOUND}" "no remote named '${explicit}' in this repository"
    fi
    RES_REMOTE=${explicit}
    return 0
  fi
  branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  if [[ -n ${branch} ]]; then
    remote=$(git config --get "branch.${branch}.remote" 2>/dev/null || true)
    if [[ -n ${remote} && ${remote} != "." ]] && git remote get-url -- "${remote}" >/dev/null 2>&1; then
      RES_REMOTE=${remote}
      return 0
    fi
  fi
  remotes=$(git remote 2>/dev/null || true)
  if [[ -z ${remotes} ]]; then
    return 0
  fi
  if util_line_in origin "${remotes}"; then
    RES_REMOTE=origin
    return 0
  fi
  first=${remotes%%$'\n'*}
  if [[ ${remotes} != *$'\n'* ]]; then
    RES_REMOTE=${first}
    return 0
  fi
  # several remotes, none preferred: fine only if they all share one host
  while IFS= read -r r; do
    host="unknown host"
    if git_parse_url "$(git remote get-url -- "${r}" 2>/dev/null || true)"; then
      host=${GIT_URL_HOST}
    fi
    if ! util_line_in "${host}" "${hosts}"; then
      hosts+="${host}"$'\n'
    fi
    listing+="${r} (${host})"$'\n'
  done <<<"${remotes}"
  if [[ $(util_count_lines "${hosts}") == 1 ]]; then
    RES_REMOTE=${first}
    return 0
  fi
  RES_REMOTE_CONFLICT=$(util_join_lines "${listing}")
}

# Fill the resolution context from the current directory.
resolve_gather() {
  local explicit_remote=${1:-}
  resolve_reset "${2:-git}"
  if ! git_in_worktree; then
    return 0
  fi
  RES_IN_REPO=1
  RES_BINDING=$(git config --local --get gitx.account 2>/dev/null || true)
  resolve__pick_remote "${explicit_remote}"
  if [[ -n ${RES_REMOTE} ]]; then
    RES_REMOTE_URL=$(git remote get-url -- "${RES_REMOTE}" 2>/dev/null || true)
    if git_parse_url "${RES_REMOTE_URL}"; then
      RES_HOST=${GIT_URL_HOST}
      RES_OWNER=${GIT_URL_OWNER%%/*}
      RES_URL_USER=${GIT_URL_USER}
    fi
  fi
}

# Longest matching directory rule for a path -> REPLY=rule name.
resolve__match_rule() {
  local cwd=$1 name path phys best="" best_len=-1
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    path=$(util_expand_home "$(cfg_get "rule.${name}.path" "")")
    path=${path%/}
    if phys=$(util_physical_dir "${path}"); then
      path=${phys}
    fi
    if util_path_within "${cwd}" "${path}" && ((${#path} > best_len)); then
      best=${name}
      best_len=${#path}
    fi
  done < <(cfg_subsections rule)
  REPLY=${best}
  [[ -n ${best} ]]
}

resolve__fail() {
  RES_ERROR=$1
  RES_HINT=${2:-}
}

# Passes the provider filter (RES_PROVIDER), if any.
resolve__provider_ok() {
  if [[ -z ${RES_PROVIDER} ]]; then
    return 0
  fi
  [[ $(account_provider "$1") == "${RES_PROVIDER}" ]]
}

# Accounts that pass the provider filter and serve a hostname (one per line).
resolve__candidates_for() {
  local name
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    if resolve__provider_ok "${name}" && account_serves_host "${name}" "$1"; then
      printf '%s\n' "${name}"
    fi
  done < <(account_list)
}

# resolve_account [cli|helper]
# On success sets RES_ALIAS/RES_REASON and returns 0. Otherwise returns an
# exit code and sets RES_ERROR/RES_HINT (and RES_CANDIDATES when ambiguous).
# Helper mode (git credential requests) is stricter: anything that does not
# fit the requested host is skipped rather than reported, and the global
# default is never used.
resolve_account() {
  local mode=${1:-cli} target alias host rule acct candidates="" name count
  RES_ALIAS="" RES_REASON="" RES_CANDIDATES="" RES_ERROR="" RES_HINT=""
  target=${RES_HOST}

  # With a provider filter (e.g. `gitx gh` inside a GitLab repository) a
  # remote that no account of that provider serves is irrelevant.
  if [[ -n ${target} && -n ${RES_PROVIDER} && -z $(resolve__candidates_for "${target}") ]]; then
    log_verbose "no $(provider_title "${RES_PROVIDER}") account serves ${target}; ignoring the repository"
    target=""
    RES_BINDING=""
    RES_REMOTE_CONFLICT=""
  fi

  # 1. explicit override
  if [[ -n ${RES_EXPLICIT} ]]; then
    if ! account_find "${RES_EXPLICIT}"; then
      resolve__fail "account '${RES_EXPLICIT}' not found" "list accounts with: gitx account list"
      return "${EX_NOTFOUND}"
    fi
    alias=${REPLY}
    host=$(cfg_get "account.${alias}.host")
    if ! resolve__provider_ok "${alias}"; then
      if ((RES_EXPLICIT_ENV == 0)); then
        resolve__fail "account '${alias}' is a $(provider_title "$(account_provider "${alias}")") account; this command needs $(provider_title "${RES_PROVIDER}")"
        return "${EX_USAGE}"
      fi
      log_verbose "${RES_EXPLICIT_VAR}=${alias} is not a $(provider_title "${RES_PROVIDER}") account; ignored"
    elif [[ -n ${target} ]] && ! account_serves_host "${alias}" "${target}"; then
      if [[ ${mode} == helper ]] || ((RES_EXPLICIT_ENV)); then
        log_verbose "${RES_EXPLICIT_VAR:-account}=${alias} does not serve ${target}; ignored"
      else
        resolve__fail "account '${alias}' is for ${host}, but this repository's remote is on ${target}"
        return "${EX_USAGE}"
      fi
    else
      RES_ALIAS=${alias}
      if ((RES_EXPLICIT_ENV)); then
        resolve__explicit_reason
        RES_REASON=${REPLY}
      else
        RES_REASON="explicit --account"
      fi
      return 0
    fi
  fi

  # 2. project assignment (.git/config)
  if [[ -n ${RES_BINDING} ]]; then
    if ! account_find "${RES_BINDING}"; then
      if [[ ${mode} != helper ]]; then
        resolve__fail "this repository is assigned to unknown account '${RES_BINDING}'" \
          "fix it with: gitx project unassign"
        return "${EX_CONFIG}"
      fi
    else
      alias=${REPLY}
      host=$(cfg_get "account.${alias}.host")
      if ! resolve__provider_ok "${alias}"; then
        log_verbose "project assignment '${alias}' skipped: not a ${RES_PROVIDER} account"
      elif [[ -n ${target} ]] && ! account_serves_host "${alias}" "${target}"; then
        if [[ ${mode} != helper ]]; then
          resolve__fail "this repository is assigned to '${alias}' (${host}), but its remote is on ${target}"
          return "${EX_CONFIG}"
        fi
      else
        RES_ALIAS=${alias}
        RES_REASON="project assignment in .git/config"
        return 0
      fi
    fi
  fi

  # 3. directory rule (skipped when its account cannot serve the remote host)
  if resolve__match_rule "${RES_CWD}"; then
    rule=${REPLY}
    acct=$(cfg_get "rule.${rule}.account" "")
    if [[ -n ${acct} ]] && resolve__provider_ok "${acct}"; then
      if [[ -z ${target} ]] || account_serves_host "${acct}" "${target}"; then
        RES_ALIAS=${acct}
        RES_REASON="directory rule '${rule}' ($(cfg_get "rule.${rule}.path"))"
        return 0
      fi
      log_verbose "directory rule '${rule}' skipped: account '${acct}' does not serve ${target}"
    fi
  fi

  # 4. remote host detection
  if [[ -n ${target} ]]; then
    candidates=$(resolve__candidates_for "${target}")
    count=$(util_count_lines "${candidates}")
    if ((count == 0)); then
      resolve__fail "no account configured for ${target}" "add one with: gitx account add <provider> <alias>"
      return "${EX_NOTFOUND}"
    fi
    if ((count == 1)); then
      RES_ALIAS=${candidates}
      RES_REASON="only account for ${target}"
      return 0
    fi
    # narrow by username embedded in the remote URL (https://user@host/...)
    if [[ -n ${RES_URL_USER} && ${RES_URL_USER} != git ]] \
      && resolve__narrow "${candidates}" "$(util_lower "${RES_URL_USER}")"; then
      RES_ALIAS=${REPLY}
      RES_REASON="username '${RES_URL_USER}' in remote URL"
      return 0
    fi
    # narrow by repository owner == account login
    if [[ -n ${RES_OWNER} ]] && resolve__narrow "${candidates}" "$(util_lower "${RES_OWNER}")"; then
      RES_ALIAS=${REPLY}
      RES_REASON="repository owner '${RES_OWNER}' matches login"
      return 0
    fi
    # per-host default, then (cli mode only) the global default
    while IFS= read -r name; do
      [[ -n ${name} ]] || continue
      host=$(cfg_get "account.${name}.host")
      acct=$(cfg_get "host.${host}.defaultaccount" "")
      if [[ ${acct} == "${name}" ]]; then
        RES_ALIAS=${name}
        RES_REASON="default account for ${host}"
        return 0
      fi
    done <<<"${candidates}"
    if [[ ${mode} == cli ]]; then
      acct=$(cfg_get gitx.defaultaccount "")
      if [[ -n ${acct} ]] && util_line_in "${acct}" "${candidates}"; then
        RES_ALIAS=${acct}
        RES_REASON="global default account"
        return 0
      fi
    fi
    RES_CANDIDATES=${candidates}
    resolve__fail "several accounts match ${target}: $(util_join_lines "${RES_CANDIDATES}")" \
      "pick one for this repository with: gitx project assign <alias> (or pass --account)"
    return "${EX_AMBIGUOUS}"
  fi

  if [[ -n ${RES_REMOTE_CONFLICT} ]]; then
    resolve__fail "this repository has remotes on different hosts: ${RES_REMOTE_CONFLICT}" \
      "pass --remote <name> or --account <alias>"
    return "${EX_AMBIGUOUS}"
  fi

  # 5. no host context: global default, or the only (matching) account
  if [[ ${mode} == helper ]]; then
    resolve__fail "no host to match"
    return "${EX_NOTFOUND}"
  fi
  acct=$(cfg_get gitx.defaultaccount "")
  if [[ -n ${acct} ]] && resolve__provider_ok "${acct}"; then
    RES_ALIAS=${acct}
    RES_REASON="global default account"
    return 0
  fi
  candidates=""
  while IFS= read -r name; do
    if [[ -n ${name} ]] && resolve__provider_ok "${name}"; then
      candidates+="${name}"$'\n'
    fi
  done < <(account_list)
  candidates=${candidates%$'\n'}
  count=$(util_count_lines "${candidates}")
  if ((count == 0)); then
    if [[ -n ${RES_PROVIDER} ]]; then
      resolve__fail "no $(provider_title "${RES_PROVIDER}") account configured" \
        "add one with: gitx account add ${RES_PROVIDER} <alias>"
    else
      resolve__fail "no accounts configured" "add one with: gitx account add <provider> <alias>"
    fi
    return "${EX_NOTFOUND}"
  fi
  if ((count == 1)); then
    RES_ALIAS=${candidates}
    if [[ -n ${RES_PROVIDER} ]]; then
      RES_REASON="only $(provider_title "${RES_PROVIDER}") account configured"
    else
      RES_REASON="only configured account"
    fi
    return 0
  fi
  RES_CANDIDATES=${candidates}
  resolve__fail "no account selected here; candidates: $(util_join_lines "${candidates}")" \
    "set a default with: gitx account use <alias> --global (or pass --account)"
  return "${EX_AMBIGUOUS}"
}

# resolve__narrow <candidates> <lowercase-login> -> REPLY when exactly one matches.
resolve__narrow() {
  local name login match="" count=0
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    login=$(util_lower "$(cfg_get "account.${name}.login" "")")
    if [[ -n ${login} && ${login} == "$2" ]]; then
      match=${name}
      count=$((count + 1))
    fi
  done <<<"$1"
  REPLY=${match}
  ((count == 1))
}

# Resolve or exit with a typed error.
resolve_or_die() {
  local mode=${1:-cli} rc=0 extra="{}"
  resolve_account "${mode}" || rc=$?
  if ((rc == 0)); then
    log_verbose "using account '${RES_ALIAS}' (${RES_REASON})"
    return 0
  fi
  if [[ -n ${RES_CANDIDATES} ]] && util_has_cmd jq; then
    extra=$(printf '%s\n' "${RES_CANDIDATES}" | jq -cRn '{candidates: [inputs]}')
  fi
  die "${rc}" "${RES_ERROR}" "${RES_HINT}" "${extra}"
}
