# gitx gh | glab | bb | exec: run tools as the right account

# True for gh commands that manage gh's own logins (gh refuses them while a
# token is in its environment).
passthrough__gh_own_logins() {
  [[ ${1:-} == auth ]] || return 1
  case ${2:-} in
    login | logout | switch | refresh | setup-git) return 0 ;;
    *) return 1 ;;
  esac
}

# gitx help gh (glab, bb, exec)
help_passthrough() {
  cat <<'EOF'
Usage: gitx [-a <alias>] gh <gh args...>
       gitx [-a <alias>] glab <glab args...>
       gitx [-a <alias>] bb <twg bitbucket args...>
       gitx [-a <alias>] exec -- <command> [args...]

Run the provider's own CLI (or any command) as the account that applies in
this directory. The token is passed only to that process, through its
environment (gh: GH_TOKEN/GH_ENTERPRISE_TOKEN + GH_HOST, glab: GITLAB_TOKEN +
GITLAB_HOST, twg: TWG_BBC_TOKEN + TWG_USER; exec: those plus GITX_TOKEN,
GITX_ACCOUNT, GITX_PROVIDER, GITX_HOST, GITX_LOGIN). gitx flags must come
before the command.

'gitx gh use <alias>' (glab, bb) makes plain gh in this terminal run as the
account (see 'gitx help use'); 'gitx gh -- use' passes 'use' on to gh.
EOF
}

# gitx gh|glab|bb ...: run the provider CLI as the account that applies here.
cmd_passthrough() {
  local kind=$1 token="" source
  shift
  if [[ ${kind} == github ]] && passthrough__gh_own_logins "$@"; then
    # gh manages its own logins; a token in its environment would block that.
    run_require gh "GitHub accounts use the GitHub CLI"
    run_cleanup
    exec gh "$@"
  fi
  cfg_ready
  use__source_of "${kind}"
  source=${REPLY}
  resolve_reset "${source}"
  RES_PROVIDER=${kind}
  if [[ -n ${RES_EXPLICIT} ]] && account_find "${RES_EXPLICIT}" && resolve__provider_ok "${REPLY}"; then
    # An explicit account is about the command, not this repository's remote,
    # so the repository is not even looked at (this runs for every gh call in
    # a terminal that uses an account).
    RES_ALIAS=${REPLY}
    if ((RES_EXPLICIT_ENV)); then
      resolve__explicit_reason
    else
      REPLY="explicit --account"
    fi
    log_verbose "using account '${RES_ALIAS}' (${REPLY})"
  else
    resolve_gather "" "${source}"
    RES_PROVIDER=${kind}
    resolve_or_die cli
  fi
  if ! secret_get "${RES_ALIAS}" token; then
    die "${EX_AUTH}" "no credential stored for '${RES_ALIAS}'" "log in with: gitx auth login ${RES_ALIAS}"
  fi
  "provider_${kind}_exec" "${RES_ALIAS}" "${token}" "$@"
}

# gitx exec -- <cmd>: run any command with the account's credentials in its env.
cmd_exec() {
  local alias provider host token="" email
  if [[ ${1:-} == -- ]]; then
    shift
  fi
  if (($# == 0)); then
    die "${EX_USAGE}" "usage: gitx exec -- <command> [args...]"
  fi
  cfg_ready
  resolve_gather ""
  resolve_or_die cli
  alias=${RES_ALIAS}
  if ! secret_get "${alias}" token; then
    die "${EX_AUTH}" "no credential stored for '${alias}'" "log in with: gitx auth login ${alias}"
  fi
  provider=$(account_provider "${alias}")
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  export GITX_ACCOUNT=${alias} GITX_PROVIDER=${provider} GITX_HOST=${host}
  export GITX_LOGIN
  GITX_LOGIN=$(cfg_get "account.${alias}.login" "")
  export GITX_TOKEN=${token}
  case ${provider} in
    github)
      export GH_HOST=${host}
      if provider__gh_is_dotcom "${host}"; then
        export GH_TOKEN=${token}
      else
        export GH_ENTERPRISE_TOKEN=${token}
      fi
      ;;
    gitlab) export GITLAB_TOKEN=${token} GITLAB_HOST=${host} ;;
    bitbucket)
      export TWG_BBC_TOKEN=${token}
      email=$(cfg_get "account.${alias}.email" "")
      if [[ -n ${email} ]]; then
        export TWG_USER=${email}
      fi
      ;;
    *) ;;
  esac
  run_cleanup
  exec "$@"
}
