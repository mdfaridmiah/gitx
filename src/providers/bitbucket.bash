# provider_bitbucket_ - Bitbucket Cloud, through twg and the REST API

provider_bitbucket_whoami() {
  local alias=$1 token=$2 api fields rc=0
  provider__reset
  api=$(host_api_url "$(cfg_get "account.${alias}.host")")
  provider__http_get "${api}/user" "${token}" || rc=$?
  if ((rc != 0)); then
    return "${rc}"
  fi
  fields=$(jq -r '[.username // "", .uuid // .account_id // ""] | @tsv' <<<"${RUN_OUT}" 2>/dev/null || true)
  PV_LOGIN=${fields%%$'\t'*}
  PV_USERID=${fields#*$'\t'}
  if [[ -z ${PV_LOGIN} ]]; then
    PV_ERROR="unexpected response from ${api}/user"
    return "${EX_NETWORK}"
  fi
}

provider_bitbucket_git_username() {
  printf 'x-bitbucket-api-token-auth\n'
}

provider_bitbucket_exec() {
  local alias=$1 token=$2 email
  shift 2
  run_require twg "Bitbucket commands use Atlassian's twg CLI"
  email=$(cfg_get "account.${alias}.email" "")
  if [[ -z ${email} ]]; then
    die "${EX_CONFIG}" "account '${alias}' has no email; twg needs the Atlassian account email" \
      "set it with: gitx auth login ${alias} --email you@example.com"
  fi
  run_cleanup
  if [[ ${GITX_LAUNCHED_AS:-} == twg ]]; then
    # the twg launcher of gitx use: twg's own command line
    TWG_BBC_TOKEN=${token} TWG_USER=${email} exec twg "$@"
  fi
  TWG_BBC_TOKEN=${token} TWG_USER=${email} exec twg bitbucket "$@"
}
