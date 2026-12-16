# provider_github_ - GitHub (and GitHub Enterprise Server), through gh

# GitHub tokens for github.com (and *.ghe.com) vs GitHub Enterprise Server.
provider__gh_is_dotcom() {
  [[ $1 == github.com || $1 == *.ghe.com ]]
}

provider_github_whoami() {
  local alias=$1 token=$2 host headers="" body="" line in_body=0 fields
  provider__reset
  run_require gh "GitHub accounts use the GitHub CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  if provider__gh_is_dotcom "${host}"; then
    GH_TOKEN=${token} GH_HOST=${host} run_capture run_in_root gh api --hostname "${host}" -i user
  else
    GH_ENTERPRISE_TOKEN=${token} GH_HOST=${host} run_capture run_in_root gh api --hostname "${host}" -i user
  fi
  if ((RUN_RC != 0)); then
    provider__failed
    return $?
  fi
  while IFS= read -r line; do
    line=${line%$'\r'}
    if ((in_body)); then
      body+="${line}"$'\n'
    elif [[ -z ${line} ]]; then
      in_body=1
    else
      headers+="${line}"$'\n'
    fi
  done <<<"${RUN_OUT}"
  headers=$(printf '%s' "${headers}" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r line; do
    case ${line} in
      x-oauth-scopes:*) PV_SCOPES=${line#*:} && PV_SCOPES=${PV_SCOPES# } ;;
      github-authentication-token-expiration:*) PV_EXPIRES=${line#*: } && PV_EXPIRES=${PV_EXPIRES%% *} ;;
      *) ;;
    esac
  done <<<"${headers}"
  fields=$(jq -r '[.login // "", (.id // "" | tostring)] | @tsv' <<<"${body}" 2>/dev/null || true)
  PV_LOGIN=${fields%%$'\t'*}
  PV_USERID=${fields#*$'\t'}
  if [[ -z ${PV_LOGIN} ]]; then
    PV_ERROR="unexpected response from gh api user"
    return "${EX_NETWORK}"
  fi
}

provider_github_git_username() {
  cfg_get "account.$1.login" "x-access-token"
}

provider_github_exec() {
  local alias=$1 token=$2 host
  shift 2
  run_require gh "GitHub accounts use the GitHub CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  run_cleanup
  if provider__gh_is_dotcom "${host}"; then
    GH_TOKEN=${token} GH_HOST=${host} exec gh "$@"
  fi
  GH_ENTERPRISE_TOKEN=${token} GH_HOST=${host} exec gh "$@"
}

# provider_<kind>_ssh_key_add <alias> <token> <public-key-file> <title>:
# register an SSH public key with the account (token only in the CLI's env).
provider_github_ssh_key_add() {
  local alias=$1 token=$2 host
  run_require gh "GitHub accounts use the GitHub CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  if provider__gh_is_dotcom "${host}"; then
    GH_TOKEN=${token} GH_HOST=${host} run_capture run_in_root gh ssh-key add "$3" --title "$4"
  else
    GH_ENTERPRISE_TOKEN=${token} GH_HOST=${host} run_capture run_in_root gh ssh-key add "$3" --title "$4"
  fi
  if ((RUN_RC != 0)); then
    PV_ERROR=$(log_scrub "${RUN_ERR:-gh ssh-key add failed}")
    PV_ERROR=${PV_ERROR%%$'\n'*}
    if [[ ${RUN_ERR} == *admin:public_key* || ${RUN_ERR} == *"HTTP 404"* || ${RUN_ERR} == *"HTTP 403"* ]]; then
      PV_ERROR+=" (the token needs the admin:public_key scope: gh auth refresh --hostname ${host} --scopes admin:public_key)"
    fi
    return "${EX_AUTH}"
  fi
}
