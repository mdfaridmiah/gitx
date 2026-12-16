# gitx auth: login, logout, status, import

# The alias given, or the account that applies in this directory.
cmd__alias_or_current() {
  if [[ -n $1 ]]; then
    if ! account_find "$1"; then
      die "${EX_NOTFOUND}" "account '$1' not found" "list accounts with: gitx account list"
    fi
    printf '%s\n' "${REPLY}"
    return 0
  fi
  resolve_gather ""
  resolve_or_die cli
  printf '%s\n' "${RES_ALIAS}"
}

# gitx help auth
help_auth() {
  cat <<'EOF'
Usage: gitx auth <command>

Commands:
  login [alias] [--with-token] [--email <email>]
                        Log in again (or the first time). GitHub uses gh; the
                        token must belong to the same user as before
  logout [alias] [--purge] [--yes]
                        Delete the token gitx stores (--purge: also the account)
  status [alias]        Check every account's token with its provider
  import glab <alias>   Copy glab's token for the account's host into gitx

Without an alias, the account that applies in this directory is used.
EOF
}

cmd_auth() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    login) cmd_auth_login "$@" ;;
    logout) cmd_auth_logout "$@" ;;
    status) cmd_auth_status "$@" ;;
    import) cmd_auth_import "$@" ;;
    "" | help) cli_help auth ;;
    *) die "${EX_USAGE}" "unknown auth command '${sub}'" "run: gitx help auth" ;;
  esac
}

cmd_auth_login() {
  local alias=""
  while (($# > 0)); do
    case $1 in
      --with-token) AUTH_WITH_TOKEN=1 ;;
      --email) cli_value "$1" $# "${2:-}" && AUTH_EMAIL=$2 && shift ;;
      --email=*) AUTH_EMAIL=${1#*=} ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for auth login" ;;
      *)
        if [[ -n ${alias} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        alias=$1
        ;;
    esac
    shift
  done
  cfg_ready
  alias=$(cmd__alias_or_current "${alias}") || exit $?
  auth_login "${alias}"
  out_done "logged in: '${alias}' is $(cfg_get "account.${alias}.login" "${PV_LOGIN}") on $(cfg_get "account.${alias}.host")" \
    "$(jq -cn --arg alias "${alias}" --arg login "${PV_LOGIN}" '{loggedIn: {alias: $alias, login: $login}}')"
}

cmd_auth_logout() {
  local alias="" purge=0 backend host login msg
  while (($# > 0)); do
    case $1 in
      --purge) purge=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for auth logout" ;;
      *)
        if [[ -n ${alias} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        alias=$1
        ;;
    esac
    shift
  done
  cfg_ready
  alias=$(cmd__alias_or_current "${alias}") || exit $?
  backend=$(account_credential "${alias}")
  host=$(cfg_get "account.${alias}.host")
  login=$(cfg_get "account.${alias}.login" "")
  case ${backend} in
    keyring | file)
      secret_delete "${alias}"
      msg="removed the stored token for '${alias}'"
      ;;
    gh)
      msg="'${alias}' uses gh's login; to sign out of gh too, run: gh auth logout --hostname $(host_authority "${host}") --user ${login:-<login>}"
      ;;
    tokenfile)
      msg="'${alias}' reads its token from $(cfg_get "account.${alias}.tokenfile"); remove it in your secret manager"
      ;;
    *) msg="nothing stored for '${alias}'" ;;
  esac
  if ((purge)); then
    OPT_QUIET=1 cmd_account_remove "${alias}"
    msg+="; removed the account"
  fi
  out_done "${msg}" "$(jq -cn --arg alias "${alias}" --arg credential "${backend}" --argjson purged "${purge}" \
    '{loggedOut: {alias: $alias, credential: $credential, purged: ($purged == 1)}}')"
}

cmd_auth_status() {
  local only="" name line rc status login detail rows="" json="[]" worst=0 errfile
  if (($# > 1)); then
    die "${EX_USAGE}" "usage: gitx auth status [alias]"
  fi
  cfg_ready
  if (($# == 1)); then
    if ! account_find "$1"; then
      die "${EX_NOTFOUND}" "account '$1' not found"
    fi
    only=${REPLY}
  fi
  errfile="${GITX_TMPDIR}/status-err"
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    if [[ -n ${only} && ${name} != "${only}" ]]; then
      continue
    fi
    rc=0
    # plain-text errors from the check, captured as its detail
    line=$(OPT_JSON=0 auth__status_one "${name}" 2>"${errfile}") || rc=$?
    if [[ -z ${line} ]]; then
      detail=$(sed -n '1s/^gitx: error: //p' "${errfile}")
      line=$'error\t-\t'"${detail:-check failed}"
    fi
    IFS=$'\t' read -r status login detail <<<"${line}"
    if ((rc == EX_AUTH)); then
      worst=${EX_AUTH}
    elif ((rc != 0 && worst == 0)); then
      worst=${rc}
    fi
    rows+="${name}"$'\t'"$(cfg_get "account.${name}.host")"$'\t'"${login}"$'\t'"${status}"$'\t'"${detail}"$'\n'
    json=$(jq -c --arg alias "${name}" --arg host "$(cfg_get "account.${name}.host")" --arg login "${login}" \
      --arg status "${status}" --arg detail "${detail}" \
      '. + [{alias: $alias, host: $host, login: (if $login == "-" then null else $login end),
             status: $status, detail: (if $detail == "-" then null else $detail end)}]' <<<"${json}")
  done < <(account_list)
  if [[ ${OPT_JSON} == 1 ]]; then
    jq . <<<"${json}"
  elif [[ -z ${rows} ]]; then
    log_info "no accounts configured yet"
  elif [[ ${OPT_QUIET} != 1 ]]; then
    printf 'ALIAS\tHOST\tLOGIN\tSTATUS\tDETAIL\n%s' "${rows}" | out_table
  fi
  return "${worst}"
}

cmd_auth_import() {
  local source=${1:-} alias=${2:-} host token="" out
  if (($# != 2)) || [[ ${source} != glab ]]; then
    die "${EX_USAGE}" "usage: gitx auth import glab <alias>"
  fi
  cfg_ready
  if ! account_find "${alias}"; then
    die "${EX_NOTFOUND}" "account '${alias}' not found" "add it first with: gitx account add gitlab ${alias} --no-login"
  fi
  alias=${REPLY}
  if [[ $(account_provider "${alias}") != gitlab ]]; then
    die "${EX_USAGE}" "account '${alias}' is not a GitLab account"
  fi
  case $(account_credential "${alias}") in
    keyring | file) ;;
    *) die "${EX_USAGE}" "account '${alias}' does not store its token in gitx" ;;
  esac
  run_require glab "importing from the GitLab CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  token=$(run_in_root glab config get token --host "${host}" 2>/dev/null || true)
  if [[ -z ${token} ]]; then
    out=$(run_in_root glab auth status --hostname "${host}" --show-token 2>&1 || true)
    if [[ ${out} =~ Token[^:$'\n']*:[[:space:]]*([^[:space:]]+) ]]; then
      token=${BASH_REMATCH[1]}
    fi
  fi
  if [[ -z ${token} ]]; then
    die "${EX_NOTFOUND}" "glab has no token for ${host}" "log in with: glab auth login --hostname ${host}"
  fi
  log_register_secret "${token}"
  auth__verify "${alias}" "${token}"
  secret_set "${alias}" "${token}"
  rm -f -- "$(auth__failure_file "${alias}")"
  out_done "imported glab's token for ${host} into '${alias}' ($(cfg_get "account.${alias}.login" "${PV_LOGIN}"))" \
    "$(jq -cn --arg alias "${alias}" --arg login "${PV_LOGIN}" '{imported: {alias: $alias, login: $login, from: "glab"}}')"
}
