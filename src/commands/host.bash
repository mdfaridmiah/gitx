# gitx host: self-hosted instances

# gitx help host
help_host() {
  cat <<'EOF'
Usage: gitx host <command>

Commands:
  add <provider> <url> [--id <id>] [--ssh-host host[:port]] [--api-url <url>]
                        Add a self-hosted instance (GitHub Enterprise, GitLab)
  list                  List built-in and configured hosts
  show <host>           Show one host
  remove <host> [--yes] Remove a configured host
EOF
}

cmd_host() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    add) cmd_host_add "$@" ;;
    list | ls) cmd_host_list "$@" ;;
    show) cmd_host_show "$@" ;;
    remove | rm) cmd_host_remove "$@" ;;
    "" | help) cli_help host ;;
    *) die "${EX_USAGE}" "unknown host command '${sub}'" "run: gitx help host" ;;
  esac
}

cmd_host_add() {
  local provider="" url="" id="" sshhost="" apiurl="" authority
  while (($# > 0)); do
    case $1 in
      --id) cli_value "$1" $# "${2:-}" && id=$2 && shift ;;
      --id=*) id=${1#*=} ;;
      --ssh-host) cli_value "$1" $# "${2:-}" && sshhost=$2 && shift ;;
      --ssh-host=*) sshhost=${1#*=} ;;
      --api-url) cli_value "$1" $# "${2:-}" && apiurl=$2 && shift ;;
      --api-url=*) apiurl=${1#*=} ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for host add" ;;
      *)
        if [[ -z ${provider} ]]; then
          provider=$1
        elif [[ -z ${url} ]]; then
          url=$1
        else
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        ;;
    esac
    shift
  done
  if [[ -z ${provider} || -z ${url} ]]; then
    die "${EX_USAGE}" "usage: gitx host add <provider> <url> [--id <id>] [--ssh-host host[:port]] [--api-url <url>]"
  fi
  if [[ ${GITX_PROVIDERS} != *" ${provider} "* ]]; then
    die "${EX_UNSUPPORTED}" "unsupported provider '${provider}' (supported:${GITX_PROVIDERS% })"
  fi
  url=${url%/}
  if [[ ! ${url} =~ ^https?://[^/[:space:]]+(/[^[:space:]]*)?$ ]] || ! util_url_allows_token "${url}"; then
    die "${EX_USAGE}" "the URL must be https:// (plain http only for localhost): ${url}"
  fi
  authority=${url#*://}
  authority=${authority%%/*}
  if [[ -z ${id} ]]; then
    id=${authority//:/-}
  fi
  cfg_ready
  cfg_require_mutable
  if ! util_valid_name "${id}"; then
    die "${EX_USAGE}" "invalid host id '${id}' (use letters, digits, . _ -)"
  fi
  if host_builtin_provider "${id}" >/dev/null || host_exists "${id}"; then
    die "${EX_USAGE}" "host '${id}' already exists"
  fi
  cfg_set "host.${id}.provider" "${provider}"
  cfg_set "host.${id}.webUrl" "${url}"
  if [[ -n ${sshhost} ]]; then
    cfg_set "host.${id}.sshHost" "${sshhost}"
  fi
  if [[ -n ${apiurl} ]]; then
    cfg_set "host.${id}.apiUrl" "${apiurl}"
  fi
  cfg_load
  if ! cfg_validate; then
    git config --file "${GITX_CFG_FILE}" --remove-section "host.${id}" >/dev/null 2>&1 || true
    die "${EX_USAGE}" "invalid host: $(util_join_lines "$(printf '%s\n' "${CFG_ERRORS[@]}")")"
  fi
  out_done "added host '${id}' ($(provider_title "${provider}"), ${url}); add an account with: gitx account add ${id} <alias>" \
    "$(jq -cn --arg id "${id}" --arg provider "${provider}" --arg url "${url}" '{added: {host: $id, provider: $provider, webUrl: $url}}')"
}

# Builtin hosts first, then configured ones (unique).
cmd__all_hosts() {
  local h seen=""
  for h in github.com gitlab.com bitbucket.org; do
    printf '%s\n' "${h}"
    seen+="${h}"$'\n'
  done
  while IFS= read -r h; do
    if [[ -n ${h} ]] && ! util_line_in "${h}" "${seen}"; then
      printf '%s\n' "${h}"
    fi
  done < <(cfg_subsections host)
}

cmd__host_accounts() {
  local name
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "account.${name}.host" "") == "$1" ]]; then
      printf '%s\n' "${name}"
    fi
  done < <(account_list)
}

cmd_host_list() {
  local h rows json="[]" src accounts
  cli_no_args "host list" "$@"
  cfg_ready
  rows=$'HOST\tPROVIDER\tURL\tACCOUNTS\tSOURCE\n'
  while IFS= read -r h; do
    [[ -n ${h} ]] || continue
    src=builtin
    if ! host_builtin_provider "${h}" >/dev/null; then
      cfg_subsection_source host "${h}" || true
      src=${REPLY}
    fi
    accounts=$(util_join_lines "$(cmd__host_accounts "${h}")")
    rows+="${h}"$'\t'"$(host_provider "${h}")"$'\t'"$(host_web_url "${h}")"$'\t'"${accounts:--}"$'\t'"${src}"$'\n'
    json=$(jq -c --arg id "${h}" --arg provider "$(host_provider "${h}")" --arg url "$(host_web_url "${h}")" \
      --arg api "$(host_api_url "${h}")" --arg accounts "${accounts}" --arg source "${src}" \
      '. + [{host: $id, provider: $provider, webUrl: $url, apiUrl: $api,
             accounts: ($accounts | split(", ") | map(select(. != ""))), source: $source}]' <<<"${json}")
  done < <(cmd__all_hosts)
  if [[ ${OPT_JSON} == 1 ]]; then
    jq . <<<"${json}"
  else
    printf '%s' "${rows}" | out_table
  fi
}

cmd_host_show() {
  local h=${1:-}
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx host show <host>"
  fi
  cfg_ready
  if ! host_exists "${h}"; then
    die "${EX_NOTFOUND}" "host '${h}' not found" "list hosts with: gitx host list"
  fi
  if [[ ${OPT_JSON} == 1 ]]; then
    jq -n --arg id "${h}" --arg provider "$(host_provider "${h}")" --arg url "$(host_web_url "${h}")" \
      --arg api "$(host_api_url "${h}")" --arg authority "$(host_authority "${h}")" \
      --arg ssh "$(cfg_get "host.${h}.sshhost" "")" --arg default "$(cfg_get "host.${h}.defaultaccount" "")" \
      --arg accounts "$(util_join_lines "$(cmd__host_accounts "${h}")")" \
      '{host: $id, provider: $provider, webUrl: $url, apiUrl: $api, authority: $authority,
        sshHost: $ssh, defaultAccount: $default, accounts: ($accounts | split(", ") | map(select(. != "")))}'
    return 0
  fi
  {
    printf 'host\t%s\n' "${h}"
    printf 'provider\t%s\n' "$(host_provider "${h}")"
    printf 'web URL\t%s\n' "$(host_web_url "${h}")"
    printf 'API URL\t%s\n' "$(host_api_url "${h}")"
    printf 'ssh host\t%s\n' "$(cfg_get "host.${h}.sshhost" "-")"
    printf 'default account\t%s\n' "$(cfg_get "host.${h}.defaultaccount" "-")"
    printf 'accounts\t%s\n' "$(util_join_lines "$(cmd__host_accounts "${h}")")"
  } | out_table
}

cmd_host_remove() {
  local h=${1:-} accounts
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx host remove <host> [--yes]"
  fi
  cfg_ready
  cfg_require_mutable
  if ! cfg_subsection_source host "${h}"; then
    die "${EX_NOTFOUND}" "host '${h}' has no configuration to remove"
  fi
  if [[ ${REPLY} != user ]]; then
    die "${EX_CONFIG}" "host '${h}' is defined in your Nix configuration"
  fi
  accounts=$(cmd__host_accounts "${h}")
  if [[ -n ${accounts} ]] && ! host_builtin_provider "${h}" >/dev/null; then
    die "${EX_USAGE}" "host '${h}' still has accounts: $(util_join_lines "${accounts}")" \
      "remove them first with: gitx account remove <alias>"
  fi
  confirm_or_die "remove host '${h}' from the gitx configuration?"
  git config --file "${GITX_CFG_FILE}" --remove-section "host.${h}"
  cfg_invalidate
  cfg_ready
  out_done "removed host '${h}'" "$(jq -cn --arg id "${h}" '{removed: {host: $id}}')"
}
