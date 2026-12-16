# auth_ - login, verification, status

AUTH_WITH_TOKEN=0
AUTH_EMAIL=""
AUTH_TOKEN=""

# Read a token from stdin (--with-token) or a hidden prompt.
auth__read_token() {
  AUTH_TOKEN=""
  if [[ ${AUTH_WITH_TOKEN} == 1 ]]; then
    IFS= read -r AUTH_TOKEN || true
  elif prompt_can; then
    prompt_secret "$1" AUTH_TOKEN
  else
    die "${EX_USAGE}" "no token given" "pipe it in with --with-token, or run in a terminal"
  fi
  AUTH_TOKEN=${AUTH_TOKEN%$'\r'}
  if [[ -z ${AUTH_TOKEN} || ${AUTH_TOKEN} =~ [[:space:]] ]]; then
    die "${EX_USAGE}" "the token must be a single non-empty value"
  fi
  log_register_secret "${AUTH_TOKEN}"
}

auth__token_label() {
  local alias=$1 provider host
  provider=$(account_provider "${alias}")
  host=$(cfg_get "account.${alias}.host")
  case ${provider} in
    github) printf 'GitHub token for %s (%s)\n' "${alias}" "${host}" ;;
    gitlab) printf 'GitLab personal access token for %s (%s, scopes: api)\n' "${alias}" "${host}" ;;
    bitbucket) printf 'Bitbucket API token for %s (scopes: read:user, read/write:repository)\n' "${alias}" ;;
    *) printf 'Token for %s\n' "${alias}" ;;
  esac
}

auth__is_user_account() {
  cfg_subsection_source account "$1" && [[ ${REPLY} == user ]]
}

# Verify a token with the provider and check it belongs to this account.
auth__verify() {
  local alias=$1 token=$2 provider host rc=0 known_login known_id
  provider=$(account_provider "${alias}")
  host=$(cfg_get "account.${alias}.host")
  "provider_${provider}_whoami" "${alias}" "${token}" || rc=$?
  case ${rc} in
    0) ;;
    "${EX_AUTH}") die "${EX_AUTH}" "${host} rejected the token for '${alias}' (invalid, expired or revoked)" ;;
    *) die "${rc}" "could not verify the token with ${host}: ${PV_ERROR}" ;;
  esac
  known_login=$(cfg_get "account.${alias}.login" "")
  known_id=$(cfg_get "account.${alias}.userid" "")
  if { [[ -n ${known_id} && ${known_id} != "${PV_USERID}" ]]; } \
    || { [[ -n ${known_login} && $(util_lower "${known_login}") != "$(util_lower "${PV_LOGIN}")" ]]; }; then
    die "${EX_AUTH}" "this token belongs to '${PV_LOGIN}' on ${host}, but account '${alias}' is '${known_login:-user ${known_id}}'" \
      "use the right token, or add a separate account for '${PV_LOGIN}'"
  fi
  if auth__is_user_account "${alias}"; then
    if [[ ${known_login} != "${PV_LOGIN}" ]]; then
      cfg_set "account.${alias}.login" "${PV_LOGIN}"
    fi
    if [[ -n ${PV_USERID} && ${known_id} != "${PV_USERID}" ]]; then
      cfg_set "account.${alias}.userId" "${PV_USERID}"
    fi
    cfg_load
  fi
}

# Active gh account on a host (empty when none).
auth__gh_active() {
  gh auth status --json hosts --hostname "$1" 2>/dev/null \
    | jq -r --arg h "$1" '.hosts[$h][]? | select(.active) | .login' 2>/dev/null || true
}

# GitHub login is owned by gh. gitx adopts an existing gh login, or runs
# `gh auth login`, then restores whichever account gh had active before.
auth__login_gh() {
  local alias=$1 host login prev new token
  run_require gh "GitHub accounts use the GitHub CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  login=$(cfg_get "account.${alias}.login" "")
  prev=$(auth__gh_active "${host}")
  if [[ ${AUTH_WITH_TOKEN} == 1 ]]; then
    auth__read_token "GitHub token"
    if ! printf '%s\n' "${AUTH_TOKEN}" | gh auth login --hostname "${host}" --with-token >/dev/null 2>&1; then
      die "${EX_AUTH}" "gh rejected the token for ${host}"
    fi
    new=$(auth__gh_active "${host}")
  elif [[ -n ${login} ]] && gh auth token --hostname "${host}" --user "${login}" >/dev/null 2>&1; then
    log_info "using the existing gh login '${login}' on ${host}"
    new=${login}
  else
    if ! prompt_can; then
      die "${EX_USAGE}" "GitHub login needs a terminal" \
        "run it interactively, log in with 'gh auth login' first and pass --login, or use --with-token"
    fi
    log_info "running 'gh auth login' for ${host}. gitx handles git authentication itself, so you can decline gh's offer to configure git."
    if ! gh auth login --hostname "${host}"; then
      die "${EX_AUTH}" "gh auth login failed"
    fi
    new=$(auth__gh_active "${host}")
  fi
  if [[ -z ${new} ]]; then
    die "${EX_AUTH}" "could not determine which GitHub user gh logged in on ${host}"
  fi
  if [[ -n ${prev} && ${prev} != "${new}" ]]; then
    if gh auth switch --hostname "${host}" --user "${prev}" >/dev/null 2>&1; then
      log_info "restored gh's active account on ${host} to '${prev}'"
    else
      log_warn "could not restore gh's active account on ${host} to '${prev}'"
    fi
  fi
  token=$(gh auth token --hostname "${host}" --user "${new}" 2>/dev/null || true)
  if [[ -z ${token} ]]; then
    die "${EX_AUTH}" "gh has no token for '${new}' on ${host}"
  fi
  log_register_secret "${token}"
  auth__verify "${alias}" "${token}"
}

auth__ensure_email() {
  local alias=$1 email
  email=$(cfg_get "account.${alias}.email" "")
  if [[ -n ${AUTH_EMAIL} ]]; then
    email=${AUTH_EMAIL}
  elif [[ -z ${email} ]]; then
    if ! prompt_can; then
      die "${EX_USAGE}" "Bitbucket accounts need the Atlassian account email" "pass --email you@example.com"
    fi
    prompt_text "Atlassian account email for ${alias}" email
  fi
  if [[ ${email} != ?*@?* ]]; then
    die "${EX_USAGE}" "'${email}' is not an email address"
  fi
  if [[ ${email} != "$(cfg_get "account.${alias}.email" "")" ]]; then
    if ! auth__is_user_account "${alias}"; then
      die "${EX_CONFIG}" "account '${alias}' is defined in your Nix configuration; set its email there"
    fi
    cfg_set "account.${alias}.email" "${email}"
  fi
}

auth__failure_file() {
  printf '%s/auth-failures/%s\n' "${GITX_STATE_DIR}" "$(account_id "$1")"
}

auth_login() {
  local alias=$1 backend provider token
  backend=$(account_credential "${alias}")
  provider=$(account_provider "${alias}")
  if [[ ${provider} == bitbucket ]]; then
    auth__ensure_email "${alias}"
  fi
  case ${backend} in
    gh) auth__login_gh "${alias}" ;;
    tokenfile)
      if ! secret_get "${alias}" token; then
        die "${EX_AUTH}" "the tokenFile for '${alias}' is empty"
      fi
      auth__verify "${alias}" "${token}"
      ;;
    keyring | file)
      auth__read_token "$(auth__token_label "${alias}")"
      auth__verify "${alias}" "${AUTH_TOKEN}"
      secret_set "${alias}" "${AUTH_TOKEN}"
      ;;
    *) die "${EX_CONFIG}" "unknown credential '${backend}' for '${alias}'" ;;
  esac
  rm -f -- "$(auth__failure_file "${alias}")"
}

# One account's health: prints "<status>\t<login>\t<detail>".
auth__status_one() {
  local alias=$1 provider token="" rc=0 days detail="" status="ok" failed
  provider=$(account_provider "${alias}")
  secret_get "${alias}" token || rc=$?
  if ((rc != 0)); then
    if [[ $(account_credential "${alias}") == tokenfile ]]; then
      # the reason (missing file, loose permissions...) is on stderr
      return "${rc}"
    fi
    printf 'missing\t-\tno credential stored (run: gitx auth login %s)\n' "${alias}"
    return "${EX_AUTH}"
  fi
  "provider_${provider}_whoami" "${alias}" "${token}" || rc=$?
  if ((rc == EX_AUTH)); then
    printf 'invalid\t-\ttoken rejected: invalid, expired or revoked (run: gitx auth login %s)\n' "${alias}"
    return "${EX_AUTH}"
  elif ((rc != 0)); then
    printf 'error\t-\t%s\n' "${PV_ERROR:-provider unreachable}"
    return "${rc}"
  fi
  local known
  known=$(cfg_get "account.${alias}.login" "")
  if [[ -n ${known} && $(util_lower "${known}") != "$(util_lower "${PV_LOGIN}")" ]]; then
    printf 'mismatch\t%s\ttoken belongs to %s, expected %s\n' "${PV_LOGIN}" "${PV_LOGIN}" "${known}"
    return "${EX_AUTH}"
  fi
  if [[ -n ${PV_EXPIRES} ]] && days=$(util_days_until "${PV_EXPIRES}"); then
    if ((days <= 7)); then
      status="expiring"
    fi
    detail="expires in ${days} days (${PV_EXPIRES%% *})"
  fi
  if [[ -n ${PV_SCOPES} ]]; then
    detail+="${detail:+; }scopes: ${PV_SCOPES}"
  fi
  failed=$(auth__failure_file "${alias}")
  if [[ -f ${failed} ]]; then
    detail+="${detail:+; }git rejected it at $(<"${failed}")"
    status="rejected"
  fi
  printf '%s\t%s\t%s\n' "${status}" "${PV_LOGIN}" "${detail:--}"
  if [[ ${status} == rejected ]]; then
    return "${EX_AUTH}"
  fi
}
