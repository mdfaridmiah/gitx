# gitx account: add, list, show, current, use, rename, remove

# gitx help account
help_account() {
  cat <<'EOF'
Usage: gitx account <command>
       gitx acc <command>       (short form)

Commands:
  add <provider|host> <alias>   Add an account and log in to it
      --login <user>            Expected login (GitHub: adopt an existing gh login)
      --email <email>           Atlassian account email (Bitbucket)
      --token-file <path>       Read the token from a file (sops-nix, agenix)
      --with-token              Read the token from stdin
      --no-login                Only record the account
      --default                 Make it the default for its host
  list                          List accounts (* = the account used here)
  show <alias>                  Show one account
  current [--remote <name>]     Which account applies in this directory, and why
  use <alias> [--global]        Make it the default for its host (and globally)
  rename <old> <new>            Rename (the stable id, tokens and assignments are kept)
  remove <alias> [--yes]        Remove the account and the token gitx stores for it

<provider> is github, gitlab or bitbucket; <host> is a self-hosted instance
added with 'gitx host add'. Accounts from your Nix configuration
(programs.gitx) are read-only here.
EOF
}

cmd_account() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    list | ls) cmd_account_list "$@" ;;
    show) cmd_account_show "$@" ;;
    current) cmd_account_current "$@" ;;
    add) cmd_account_add "$@" ;;
    use) cmd_account_use "$@" ;;
    remove | rm) cmd_account_remove "$@" ;;
    rename) cmd_account_rename "$@" ;;
    "" | help) cli_help account ;;
    *) die "${EX_USAGE}" "unknown account command '${sub}'" "run: gitx help account" ;;
  esac
}

# Resolve quietly for marking the current account in listings.
cmd__current_alias() {
  resolve_gather ""
  if resolve_account cli >/dev/null 2>&1; then
    printf '%s\n' "${RES_ALIAS}"
  fi
}

cmd_account_list() {
  cli_no_args "account list" "$@"
  cfg_ready
  local name current provider host login cred src rows=""
  if [[ ${OPT_QUIET} == 1 && ${OPT_JSON} != 1 ]]; then
    account_list
    return 0
  fi
  current=$(cmd__current_alias)
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    while IFS= read -r name; do
      [[ -n ${name} ]] || continue
      cfg_subsection_source account "${name}"
      src=${REPLY}
      jq -cn --arg alias "${name}" --arg id "$(account_id "${name}")" \
        --arg provider "$(account_provider "${name}")" \
        --arg host "$(cfg_get "account.${name}.host")" \
        --arg login "$(cfg_get "account.${name}.login" "")" \
        --arg credential "$(account_credential "${name}")" \
        --arg source "${src}" --argjson current "$([[ ${name} == "${current}" ]] && echo true || echo false)" \
        '{alias: $alias, id: $id, provider: $provider, host: $host, login: $login,
          credential: $credential, source: $source, current: $current}'
    done < <(account_list) | jq -s '.'
    return 0
  fi
  rows=$'  ALIAS\tPROVIDER\tHOST\tLOGIN\tCREDENTIAL\tSOURCE\n'
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    provider=$(account_provider "${name}")
    host=$(cfg_get "account.${name}.host")
    login=$(cfg_get "account.${name}.login" "-")
    cred=$(account_credential "${name}")
    cfg_subsection_source account "${name}"
    src=${REPLY}
    if [[ ${name} == "${current}" ]]; then
      rows+="* "
    else
      rows+="  "
    fi
    rows+="${name}"$'\t'"${provider}"$'\t'"${host}"$'\t'"${login}"$'\t'"${cred}"$'\t'"${src}"$'\n'
  done < <(account_list)
  if [[ ${rows} == *$'\n'*$'\n'* ]]; then
    printf '%s' "${rows}" | out_table
  else
    log_info "no accounts configured yet"
  fi
}

cmd_account_show() {
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx account show <alias>"
  fi
  cfg_ready
  if ! account_find "$1"; then
    die "${EX_NOTFOUND}" "account '$1' not found" "list accounts with: gitx account list"
  fi
  local alias=${REPLY} src
  cfg_subsection_source account "${alias}"
  src=${REPLY}
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg alias "${alias}" --arg id "$(account_id "${alias}")" \
      --arg provider "$(account_provider "${alias}")" \
      --arg host "$(cfg_get "account.${alias}.host")" \
      --arg login "$(cfg_get "account.${alias}.login" "")" \
      --arg identity "$(cfg_get "account.${alias}.identity" "")" \
      --arg credential "$(account_credential "${alias}")" \
      --arg tokenFile "$(cfg_get "account.${alias}.tokenfile" "")" \
      --arg sshKey "$(cfg_get "account.${alias}.sshkey" "")" \
      --arg source "${src}" \
      '{alias: $alias, id: $id, provider: $provider, host: $host, login: $login,
        identity: $identity, credential: $credential, tokenFile: $tokenFile,
        sshKey: $sshKey, source: $source}'
    return 0
  fi
  {
    printf 'alias\t%s\n' "${alias}"
    printf 'id\t%s\n' "$(account_id "${alias}")"
    printf 'provider\t%s\n' "$(account_provider "${alias}")"
    printf 'host\t%s\n' "$(cfg_get "account.${alias}.host")"
    printf 'login\t%s\n' "$(cfg_get "account.${alias}.login" "-")"
    printf 'identity\t%s\n' "$(cfg_get "account.${alias}.identity" "-")"
    printf 'credential\t%s\n' "$(account_credential "${alias}")"
    if cfg_lookup "account.${alias}.tokenfile"; then
      printf 'tokenFile\t%s\n' "${REPLY}"
    fi
    if cfg_lookup "account.${alias}.sshkey"; then
      printf 'sshKey\t%s\n' "${REPLY}"
    fi
    printf 'source\t%s\n' "${src}"
  } | out_table
}

cmd_account_current() {
  local remote=""
  while (($# > 0)); do
    case $1 in
      --remote)
        if (($# < 2)); then
          die "${EX_USAGE}" "--remote needs a value"
        fi
        remote=$2
        shift 2
        ;;
      --remote=*)
        remote=${1#--remote=}
        shift
        ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx account current [--remote <name>]" ;;
    esac
  done
  cfg_ready
  resolve_gather "${remote}"
  resolve_or_die cli
  local alias=${RES_ALIAS}
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg alias "${alias}" --arg provider "$(account_provider "${alias}")" \
      --arg host "$(cfg_get "account.${alias}.host")" \
      --arg login "$(cfg_get "account.${alias}.login" "")" \
      --arg reason "${RES_REASON}" --arg remote "${RES_REMOTE}" \
      --argjson inRepository "$([[ ${RES_IN_REPO} == 1 ]] && echo true || echo false)" \
      '{alias: $alias, provider: $provider, host: $host, login: $login, reason: $reason,
        inRepository: $inRepository}
        + (if $remote == "" then {} else {remote: $remote} end)'
    return 0
  fi
  if [[ ${OPT_QUIET} == 1 ]]; then
    printf '%s\n' "${alias}"
    return 0
  fi
  printf '%s (%s, %s) - %s\n' "${alias}" "$(cfg_get "account.${alias}.host")" \
    "$(cfg_get "account.${alias}.login" "no login")" "${RES_REASON}"
}

# shellcheck disable=SC2088 # literal "~/" prefixes are allowed in paths
cmd_account_add() {
  local target="" alias="" login="" tokenfile="" no_login=0 make_default=0 host provider
  while (($# > 0)); do
    case $1 in
      --login) cli_value "$1" $# "${2:-}" && login=$2 && shift ;;
      --login=*) login=${1#*=} ;;
      --email) cli_value "$1" $# "${2:-}" && AUTH_EMAIL=$2 && shift ;;
      --email=*) AUTH_EMAIL=${1#*=} ;;
      --token-file) cli_value "$1" $# "${2:-}" && tokenfile=$2 && shift ;;
      --token-file=*) tokenfile=${1#*=} ;;
      --with-token) AUTH_WITH_TOKEN=1 ;;
      --no-login) no_login=1 ;;
      --default) make_default=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for account add" "run: gitx help account" ;;
      *)
        if [[ -z ${target} ]]; then
          target=$1
        elif [[ -z ${alias} ]]; then
          alias=$1
        else
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        ;;
    esac
    shift
  done
  if [[ -z ${target} || -z ${alias} ]]; then
    die "${EX_USAGE}" "usage: gitx account add <provider|host> <alias> [flags]" "run: gitx help account"
  fi
  cfg_ready
  cfg_require_mutable
  if ! util_valid_name "${alias}"; then
    die "${EX_USAGE}" "invalid alias '${alias}' (use letters, digits, . _ -)"
  fi
  if account_find "${alias}"; then
    die "${EX_USAGE}" "account '${alias}' already exists"
  fi
  if host=$(provider_default_host "${target}"); then
    :
  elif host_exists "${target}"; then
    host=${target}
  else
    die "${EX_NOTFOUND}" "unknown provider or host '${target}'" \
      "providers: github, gitlab, bitbucket; add a self-hosted instance with: gitx host add <provider> <url>"
  fi
  provider=$(host_provider "${host}")
  if [[ -n ${tokenfile} ]]; then
    case ${tokenfile} in
      /* | "~/"*) ;;
      *) die "${EX_USAGE}" "--token-file must be an absolute path" ;;
    esac
    if [[ ${AUTH_WITH_TOKEN} == 1 ]]; then
      die "${EX_USAGE}" "use either --with-token or --token-file, not both"
    fi
  fi

  # From here on, a failure removes the half-added account (run_cleanup).
  GITX_ROLLBACK_ACCOUNT=${alias}
  cfg_set "account.${alias}.host" "${host}"
  if [[ -n ${login} ]]; then
    cfg_set "account.${alias}.login" "${login}"
  fi
  if [[ -n ${tokenfile} ]]; then
    cfg_set "account.${alias}.tokenFile" "${tokenfile}"
  fi
  if [[ -n ${AUTH_EMAIL} ]]; then
    cfg_set "account.${alias}.email" "${AUTH_EMAIL}"
  fi
  cfg_load
  if ((no_login == 0)); then
    auth_login "${alias}"
  fi
  if ((make_default)); then
    cfg_set "host.${host}.defaultAccount" "${alias}"
  fi
  cfg_ready
  GITX_ROLLBACK_ACCOUNT=""
  login=$(cfg_get "account.${alias}.login" "")
  gitcfg_refresh
  out_done "added account '${alias}' ($(provider_title "${provider}"), ${host}${login:+, ${login}})" \
    "$(jq -cn --arg alias "${alias}" --arg provider "${provider}" --arg host "${host}" --arg login "${login}" \
      '{added: {alias: $alias, provider: $provider, host: $host, login: $login}}')"
}

cmd_account_use() {
  local alias="" global=0 host
  while (($# > 0)); do
    case $1 in
      --global) global=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for account use" ;;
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
    die "${EX_USAGE}" "usage: gitx account use <alias> [--global]"
  fi
  cfg_ready
  cfg_require_mutable
  if ! account_find "${alias}"; then
    die "${EX_NOTFOUND}" "account '${alias}' not found" "list accounts with: gitx account list"
  fi
  alias=${REPLY}
  host=$(cfg_get "account.${alias}.host")
  cfg_set "host.${host}.defaultAccount" "${alias}"
  if ((global)); then
    cfg_set gitx.defaultAccount "${alias}"
  fi
  cfg_ready
  out_done "'${alias}' is now the default account for ${host}$( ((global)) && printf ' and the global default')" \
    "$(jq -cn --arg alias "${alias}" --arg host "${host}" --argjson global "${global}" \
      '{default: {alias: $alias, host: $host, global: ($global == 1)}}')"
}

# Rules (any layer) that refer to an account, one per line.
cmd__rules_using() {
  local name
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "rule.${name}.account" "") == "$1" ]]; then
      printf '%s\n' "${name}"
    fi
  done < <(cfg_subsections rule)
}

cmd_account_remove() {
  local alias="" rules host key
  while (($# > 0)); do
    case $1 in
      -*) die "${EX_USAGE}" "unknown flag '$1' for account remove" ;;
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
    die "${EX_USAGE}" "usage: gitx account remove <alias> [--yes]"
  fi
  cfg_ready
  cfg_require_mutable
  if ! account_find "${alias}"; then
    die "${EX_NOTFOUND}" "account '${alias}' not found"
  fi
  alias=${REPLY}
  cmd__require_user_account "${alias}"
  rules=$(cmd__rules_using "${alias}")
  if [[ -n ${rules} ]]; then
    die "${EX_USAGE}" "account '${alias}' is used by directory rule(s): $(util_join_lines "${rules}")" \
      "remove them first with: gitx project rule remove <name>"
  fi
  host=$(cfg_get "account.${alias}.host")
  cmd__warn_bound_repos "${alias}"
  confirm_or_die "remove account '${alias}' (${host}) and any token gitx stores for it?"
  secret_delete "${alias}"
  if [[ $(cfg_get gitx.defaultaccount "") == "${alias}" ]]; then
    cfg_unset gitx.defaultAccount
  fi
  for key in $(cfg_subsections host); do
    if [[ $(cfg_get "host.${key}.defaultaccount" "") == "${alias}" ]]; then
      cfg_unset "host.${key}.defaultAccount"
    fi
  done
  git config --file "${GITX_CFG_FILE}" --remove-section "account.${alias}"
  cfg_invalidate
  cfg_ready
  gitcfg_refresh
  out_done "removed account '${alias}'" "$(jq -cn --arg alias "${alias}" '{removed: {alias: $alias}}')"
}

# Warn about indexed repositories still assigned to an account being removed.
cmd__warn_bound_repos() {
  local id file line n=0
  id=$(account_id "$1")
  file=$(project__index_file)
  if [[ ! -f ${file} ]]; then
    return 0
  fi
  while IFS= read -r line; do
    if [[ ${line%%$'\t'*} == "${id}" ]]; then
      n=$((n + 1))
    fi
  done <"${file}"
  if ((n > 0)); then
    log_warn "${n} repositories are assigned to '$1' (see: gitx project list); reassign them with: gitx project assign <alias>"
  fi
}

cmd_account_rename() {
  local old=${1:-} new=${2:-} key name
  if (($# != 2)); then
    die "${EX_USAGE}" "usage: gitx account rename <old> <new>"
  fi
  cfg_ready
  cfg_require_mutable
  if ! account_exists "${old}"; then
    die "${EX_NOTFOUND}" "account '${old}' not found"
  fi
  cmd__require_user_account "${old}"
  if ! util_valid_name "${new}"; then
    die "${EX_USAGE}" "invalid alias '${new}' (use letters, digits, . _ -)"
  fi
  if account_find "${new}"; then
    die "${EX_USAGE}" "an account named or identified as '${new}' already exists"
  fi
  for ((key = 0; key < ${#CFG_KEYS[@]}; key++)); do
    if [[ ${CFG_SRCS[key]} != nix || ${CFG_VALS[key]} != "${old}" ]]; then
      continue
    fi
    case ${CFG_KEYS[key]} in
      *.defaultaccount | rule.*.account)
        die "${EX_CONFIG}" "'${old}' is referenced by ${CFG_KEYS[key]} in your Nix configuration" \
          "rename it there instead"
        ;;
      *) ;;
    esac
  done
  # Keep the stable id, so stored tokens and repository assignments survive.
  if ! cfg_lookup "account.${old}.id"; then
    cfg_set "account.${old}.id" "${old}"
  fi
  git config --file "${GITX_CFG_FILE}" --rename-section "account.${old}" "account.${new}"
  cfg_invalidate
  cfg_load
  if [[ $(cfg_get gitx.defaultaccount "") == "${old}" ]]; then
    cfg_set gitx.defaultAccount "${new}"
  fi
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "host.${name}.defaultaccount" "") == "${old}" ]]; then
      cfg_set "host.${name}.defaultAccount" "${new}"
    fi
  done < <(cfg_subsections host)
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "rule.${name}.account" "") == "${old}" ]]; then
      cfg_set "rule.${name}.account" "${new}"
    fi
  done < <(cfg_subsections rule)
  cfg_ready
  out_done "renamed account '${old}' to '${new}' (id stays '$(account_id "${new}")')" \
    "$(jq -cn --arg old "${old}" --arg new "${new}" '{renamed: {from: $old, to: $new}}')"
}
