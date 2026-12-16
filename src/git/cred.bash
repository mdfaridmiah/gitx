# cred_ - git credential helper: `gitx credential get|store|erase`
#
# gitx's managed git config resets the helper list for every host that has a
# gitx account and lists only gitx there (`!<full path>/gitx credential`). gitx answers with the
# account that applies, and runs the user's other helpers itself ("live
# fallback", read from git config on every request). It forwards store/erase
# to them only for credentials it did not serve, so they never keep a copy of
# a gitx token. See docs/architecture.md, "Git integration".

CRED_PROTOCOL=""
CRED_HOST=""
CRED_PATH=""
CRED_USERNAME=""
CRED_PASSWORD=""
# The request as received (validated); forwarded verbatim to fallback helpers.
CRED_INPUT=""
CRED_HOST_ID=""
CRED_ALIAS=""
CRED_REASON=""
# Helpers git itself runs for the request (gitx excluded), whether gitx is
# among them, and the helpers gitx runs on git's behalf.
CRED_ACTUAL=()
CRED_GITX=0
CRED_FALLBACK=()
# Every non-gitx helper git would run if gitx's reset were not there.
CRED_OTHERS=()

# Usernames that name no particular account (token placeholders).
CRED_GENERIC_USERS=" git oauth2 x-access-token x-oauth-basic x-token-auth x-bitbucket-api-token-auth token "

# A helper value that runs gitx's own credential command.
cred_is_gitx_helper() {
  local re="^![[:space:]]*([^[:space:]']*/|~/'[^']*/|'[^']*/)?gitx'?[[:space:]]+credential([[:space:]]|\$)"
  [[ $1 =~ ${re} ]]
}

# Read one request from stdin into CRED_*. NUL and CR are refused outright
# (the CVE-2020-5260 / CVE-2024-52006 class of bugs).
cred_read_request() {
  local all="" line key value
  CRED_PROTOCOL="" CRED_HOST="" CRED_PATH="" CRED_USERNAME="" CRED_PASSWORD="" CRED_INPUT=""
  if IFS= read -r -d '' all; then
    die "${EX_USAGE}" "credential request contains a NUL byte; refusing it"
  fi
  if [[ ${all} == *$'\r'* ]]; then
    die "${EX_USAGE}" "credential request contains a carriage return; refusing it"
  fi
  while IFS= read -r line; do
    if [[ -z ${line} ]]; then
      break
    fi
    if [[ ${line} != ?*=* ]]; then
      die "${EX_USAGE}" "malformed credential request line (expected key=value)"
    fi
    key=${line%%=*}
    value=${line#*=}
    case ${key} in
      protocol) CRED_PROTOCOL=$(util_lower "${value}") ;;
      host) CRED_HOST=${value} ;;
      path) CRED_PATH=${value} ;;
      username) CRED_USERNAME=${value} ;;
      password)
        CRED_PASSWORD=${value}
        log_register_secret "${value}"
        ;;
      *) ;;
    esac
    CRED_INPUT+="${line}"$'\n'
  done <<<"${all}"
}

# scheme://authority of a URL, lowercase, without userinfo or a default port.
# Prints an empty line when the URL has no scheme.
cred_origin() {
  local scheme authority
  if [[ ! $1 =~ ^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]+) ]]; then
    printf '\n'
    return 0
  fi
  scheme=${BASH_REMATCH[1]}
  authority=${BASH_REMATCH[2]}
  scheme=$(util_lower "${scheme}")
  authority=$(util_lower "${authority##*@}")
  case ${scheme}:${authority} in
    https:*:443) authority=${authority%:443} ;;
    http:*:80) authority=${authority%:80} ;;
    *) ;;
  esac
  printf '%s://%s\n' "${scheme}" "${authority}"
}

# The gitx host whose web URL has exactly the request's scheme and authority
# (CRED_HOST_ID). Only https, and http on loopback, are ever answered.
cred__match_host() {
  local want alias host seen=$'\n'
  CRED_HOST_ID=""
  if [[ -z ${CRED_PROTOCOL} || -z ${CRED_HOST} ]]; then
    return 1
  fi
  if [[ ! ${CRED_HOST} =~ ^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9._-]+)(:[0-9]{1,5})?$ ]]; then
    log_debug "credential request for an invalid host name; not answering"
    return 1
  fi
  want=$(cred_origin "${CRED_PROTOCOL}://${CRED_HOST}")
  if ! util_url_allows_token "${want}/"; then
    log_debug "${want} is neither https nor loopback http; not answering"
    return 1
  fi
  while IFS= read -r alias; do
    [[ -n ${alias} ]] || continue
    host=$(cfg_get "account.${alias}.host" "")
    if [[ -z ${host} ]] || util_line_in "${host}" "${seen}"; then
      continue
    fi
    seen+="${host}"$'\n'
    if [[ $(cred_origin "$(host_web_url "${host}")") == "${want}" ]]; then
      CRED_HOST_ID=${host}
      return 0
    fi
  done < <(account_list)
  log_debug "no account in gitx for ${want}"
  return 1
}

# Directory of the repository git is working on. During `git clone`, git runs
# helpers from the parent directory with GIT_DIR pointing into the new clone.
cred__repo_dir() {
  local dir=${GIT_DIR:-} phys
  if [[ -n ${dir} ]]; then
    if [[ ${dir} != /* ]]; then
      dir="$(pwd -P)/${dir}"
    fi
    dir=${dir%/}
    case ${dir} in
      */.git) dir=${dir%/.git} ;;
      *) ;;
    esac
    if phys=$(util_physical_dir "${dir}"); then
      printf '%s\n' "${phys}"
      return 0
    fi
  fi
  git rev-parse --show-toplevel 2>/dev/null || pwd -P
}

# Choose the account for the request (CRED_ALIAS, CRED_REASON). A username in
# the remote URL names the account; otherwise the resolver decides in its
# strict helper mode. Returns 1 when gitx should not answer.
cred__pick_account() {
  local user name login match="" count=0
  CRED_ALIAS="" CRED_REASON=""
  user=$(util_lower "${CRED_USERNAME}")
  if [[ -n ${user} && ${CRED_GENERIC_USERS} != *" ${user} "* ]]; then
    while IFS= read -r name; do
      [[ -n ${name} ]] || continue
      if [[ $(cfg_get "account.${name}.host" "") != "${CRED_HOST_ID}" ]]; then
        continue
      fi
      login=$(util_lower "$(cfg_get "account.${name}.login" "")")
      if [[ ${login} == "${user}" ]]; then
        match=${name}
        count=$((count + 1))
      fi
    done < <(account_list)
    if ((count != 1)); then
      log_debug "no single account in gitx with login '${CRED_USERNAME}' on ${CRED_HOST_ID}; not answering"
      return 1
    fi
    CRED_ALIAS=${match}
    CRED_REASON="username '${CRED_USERNAME}' in the remote URL"
    return 0
  fi
  resolve_reset
  RES_CWD=$(cred__repo_dir)
  if git rev-parse --git-dir >/dev/null 2>&1; then
    RES_IN_REPO=1
    RES_BINDING=$(git config --local --get gitx.account 2>/dev/null || true)
  fi
  # The request's host is the target, not the repository's remote (pushes to
  # another URL, submodules and clones all ask for their own host).
  RES_HOST=$(util_lower "${CRED_HOST_ID}")
  if [[ ${CRED_PATH} == */* ]]; then
    RES_OWNER=${CRED_PATH%%/*}
  fi
  if ! resolve_account helper; then
    log_debug "no account for ${CRED_HOST_ID} here: ${RES_ERROR}"
    return 1
  fi
  if [[ $(cfg_get "account.${RES_ALIAS}.host" "") != "${CRED_HOST_ID}" ]]; then
    return 1
  fi
  CRED_ALIAS=${RES_ALIAS}
  CRED_REASON=${RES_REASON}
}

# HTTPS username sent with the token.
cred__username() {
  if [[ -n ${CRED_USERNAME} ]]; then
    printf '%s\n' "${CRED_USERNAME}"
    return 0
  fi
  "provider_$(account_provider "${CRED_ALIAS}")_git_username" "${CRED_ALIAS}"
}

# cred__own <get|match>: gitx's own answer; meant to run in a subshell, so a
# config or secret error only drops gitx's answer, never the fallback.
#   get    prints "alias\nusername\ntoken"; the alias and username come
#          first, so the caller knows the account even when its token cannot
#          be loaded (then the token line is missing)
#   match  prints the alias when the request's password is that account's token
cred__own() {
  local token=""
  cfg_ready
  cred__match_host || return 0
  cred__pick_account || return 0
  log_debug "credential request for ${CRED_HOST_ID}: account '${CRED_ALIAS}' (${CRED_REASON})"
  if [[ $1 == get ]]; then
    printf '%s\n%s\n' "${CRED_ALIAS}" "$(cred__username)"
  fi
  if ! secret_get "${CRED_ALIAS}" token; then
    if [[ $1 == get ]]; then
      log_warn "no credential stored for account '${CRED_ALIAS}' (log in with: gitx auth login ${CRED_ALIAS})"
    fi
    return 0
  fi
  case $1 in
    get) printf '%s\n' "${token}" ;;
    match)
      if [[ -n ${CRED_PASSWORD} && ${CRED_PASSWORD} == "${token}" ]]; then
        printf '%s\n' "${CRED_ALIAS}"
      fi
      ;;
    *) ;;
  esac
}

# Percent-encode the characters that would change a URL's structure.
cred__pct() {
  local s=$1
  s=${s//"%"/%25}
  s=${s//"@"/%40}
  s=${s//":"/%3A}
  s=${s//"/"/%2F}
  s=${s//"?"/%3F}
  s=${s//"#"/%23}
  s=${s//" "/%20}
  printf '%s\n' "${s}"
}

# The request as a URL, for git's own URL matching.
cred__request_url() {
  local user=""
  if [[ -z ${CRED_PROTOCOL} || -z ${CRED_HOST} ]]; then
    printf '\n'
    return 0
  fi
  if [[ -n ${CRED_USERNAME} ]]; then
    user="$(cred__pct "${CRED_USERNAME}")@"
  fi
  printf '%s://%s%s/%s\n' "${CRED_PROTOCOL}" "${user}" "${CRED_HOST}" "${CRED_PATH}"
}

# credential.<host[/path]>.* without a scheme (git's partial-URL fallback):
# exact host, and the path as a prefix.
cred__partial_match() {
  local sub=$1 host path=""
  host=${sub%%/*}
  if [[ ${sub} == */* ]]; then
    path=${sub#*/}
    path=${path%/}
  fi
  if [[ $(util_lower "${host}") != "$(util_lower "${CRED_HOST}")" ]]; then
    return 1
  fi
  [[ -z ${path} || ${CRED_PATH} == "${path}" || ${CRED_PATH} == "${path}"/* ]]
}

# Work out the helper chain for the request from git's config, in config
# order (CRED_ACTUAL, CRED_GITX, CRED_FALLBACK). URL matching is git's own
# (`git config --get-urlmatch`). gitx's injection is an empty `helper =`
# directly followed by the gitx helper under the same key; without it, git
# would run CRED_FALLBACK's helpers too, so gitx runs those (and only those)
# itself.
cred_helper_chain() {
  local raw rec i n key sub v url probe esc line matched=$'\n' j found
  local -a keys=() vals=() actual=() without=() rest=()
  CRED_ACTUAL=() CRED_FALLBACK=() CRED_OTHERS=() CRED_GITX=0
  raw=$(git config --null --get-regexp '^credential\.(.*\.)?helper$' 2>/dev/null | tr '\0' '\036') || true
  while IFS= read -r -d $'\036' rec; do
    if [[ ${rec} == *$'\n'* ]]; then
      keys+=("${rec%%$'\n'*}")
      vals+=("${rec#*$'\n'}")
    fi
  done <<<"${raw}"
  n=${#keys[@]}
  if ((n == 0)); then
    return 0
  fi
  run_tmpdir
  url=$(cred__request_url)
  probe="${GITX_TMPDIR}/credential-urls"
  : >"${probe}"
  for ((i = 0; i < n; i++)); do
    key=${keys[i]}
    if [[ ${key} == credential.helper ]]; then
      matched+="${i}"$'\n'
      continue
    fi
    sub=${key#credential.}
    sub=${sub%.helper}
    if [[ ${sub} == *://* ]]; then
      esc=${sub//\\/\\\\}
      esc=${esc//\"/\\\"}
      printf '[credential "%s"]\n\tp%s = 1\n' "${esc}" "${i}" >>"${probe}"
    elif [[ -n ${CRED_HOST} ]] && cred__partial_match "${sub}"; then
      matched+="${i}"$'\n'
    fi
  done
  if [[ -n ${url} && -s ${probe} ]]; then
    while IFS= read -r line; do
      line=${line%% *}
      matched+="${line#credential.p}"$'\n'
    done < <(git config --file "${probe}" --get-urlmatch credential "${url}" 2>/dev/null || true)
  fi
  for ((i = 0; i < n; i++)); do
    if ! util_line_in "${i}" "${matched}"; then
      continue
    fi
    v=${vals[i]}
    if [[ -z ${v} ]] && ((i + 1 < n)) && [[ ${keys[i + 1]} == "${keys[i]}" ]] \
      && cred_is_gitx_helper "${vals[i + 1]}"; then
      actual=()
      CRED_GITX=0
      continue
    fi
    if [[ -z ${v} ]]; then
      actual=()
      without=()
      CRED_GITX=0
      continue
    fi
    if cred_is_gitx_helper "${v}"; then
      CRED_GITX=1
      continue
    fi
    actual+=("${v}")
    without+=("${v}")
  done
  # fallback = without - actual (as multisets, keeping the order of without)
  rest=(${actual[@]+"${actual[@]}"})
  for v in ${without[@]+"${without[@]}"}; do
    found=0
    for ((j = 0; j < ${#rest[@]}; j++)); do
      if [[ ${rest[j]} == "${v}" ]]; then
        rest[j]=$'\n'
        found=1
        break
      fi
    done
    if ((found == 0)); then
      CRED_FALLBACK+=("${v}")
    fi
  done
  CRED_ACTUAL=(${actual[@]+"${actual[@]}"})
  CRED_OTHERS=(${without[@]+"${without[@]}"})
}

# cred__run_helper <helper> <operation> <input>: run one helper the way git
# does (`!cmd`, an absolute path, or `git credential-<name>`, through sh).
# The helper value comes from the user's git config, which git would run the
# same way. GITX_CREDENTIAL_FALLBACK stops gitx from ever calling itself.
cred__run_helper() {
  local helper=$1 op=$2 cmd
  case ${helper} in
    '!'*) cmd=${helper#!} ;;
    /*) cmd=${helper} ;;
    *) cmd="git credential-${helper}" ;;
  esac
  log_debug "running credential helper: ${cmd} ${op}"
  printf '%s' "$3" | GITX_CREDENTIAL_FALLBACK=1 sh -c "${cmd} ${op}"
}

# cred__state_set <state> <key=value>: merge one answer line into the request
# state, as git does (a later value replaces an earlier one; arrays append).
cred__state_set() {
  local state=$1 line=$2 key out="" l
  key=${line%%=*}
  if [[ ${key} == *'[]' ]]; then
    out=${state}
  else
    while IFS= read -r l; do
      if [[ -n ${l} && ${l%%=*} != "${key}" ]]; then
        out+="${l}"$'\n'
      fi
    done <<<"${state}"
  fi
  printf '%s%s\n' "${out}" "${line}"
}

# True once a state holds what git needs to stop asking helpers.
cred__state_complete() {
  local l user=0 pass=0 cred=0
  while IFS= read -r l; do
    case ${l} in
      username=?*) user=1 ;;
      password=?*) pass=1 ;;
      credential=?*) cred=1 ;;
      *) ;;
    esac
  done <<<"$1"
  ((cred == 1 || (user == 1 && pass == 1)))
}

# Ask the fallback helpers in order, as git would; prints their answer lines.
cred_fallback_get() {
  local helper out line state=${CRED_INPUT} answer=""
  for helper in ${CRED_FALLBACK[@]+"${CRED_FALLBACK[@]}"}; do
    out=$(cred__run_helper "${helper}" get "${state}") || true
    if [[ ${out} == *$'\r'* ]]; then
      log_warn "credential helper '${helper}' answered with a carriage return; ignoring its answer"
      continue
    fi
    while IFS= read -r line; do
      if [[ -z ${line} ]]; then
        break
      fi
      if [[ ${line} != ?*=* ]]; then
        continue
      fi
      if [[ ${line%%=*} == password ]]; then
        log_register_secret "${line#*=}"
      fi
      answer+="${line}"$'\n'
      state=$(cred__state_set "${state}" "${line}")
      if [[ ${line%%=*} == quit ]] && util_bool "${line#*=}"; then
        printf '%s' "${answer}"
        return 0
      fi
    done <<<"${out}"
    if cred__state_complete "${state}"; then
      break
    fi
  done
  printf '%s' "${answer}"
}

# cred_fallback_for <alias> <username>: gitx picked <alias> but has no token
# for it (not logged in, or its CLI cannot run). A fallback helper may still
# hold that account's credential, but only an answer for its username will
# do: any other would be another account, silently. A generic username
# (oauth2, x-access-token, ...) names no account, so then nothing will do.
cred_fallback_for() {
  local alias=$1 user=$2 answer line
  if [[ -z ${user} || ${CRED_GENERIC_USERS} == *" ${user} "* ]]; then
    log_debug "no fallback for '${alias}': its git username names no account"
    return 0
  fi
  if [[ -z ${CRED_USERNAME} ]]; then
    CRED_INPUT=$(cred__state_set "${CRED_INPUT}" "username=${user}")
  elif [[ ${CRED_USERNAME} != "${user}" ]]; then
    return 0
  fi
  answer=$(cred_fallback_get)
  while IFS= read -r line; do
    if [[ ${line} == username=* && ${line#username=} != "${user}" ]]; then
      log_warn "a credential helper answered for '${line#username=}', not '${alias}''s login '${user}'; ignoring it"
      return 0
    fi
  done <<<"${answer}"
  printf '%s' "${answer}"
}

# Forward store/erase to every fallback helper (outputs ignored, as in git).
cred_fallback_forward() {
  local helper
  for helper in ${CRED_FALLBACK[@]+"${CRED_FALLBACK[@]}"}; do
    cred__run_helper "${helper}" "$1" "${CRED_INPUT}" >/dev/null || true
  done
}

# git rejected a token gitx served: remember it for `gitx auth status`.
cred__record_failure() {
  local alias=$1 file
  cfg_load
  file=$(auth__failure_file "${alias}")
  mkdir -p -- "$(dirname -- "${file}")"
  date -u +%Y-%m-%dT%H:%M:%SZ >"${file}"
  log_warn "${CRED_HOST} rejected the token of account '${alias}'; log in again with: gitx auth login ${alias}"
}
