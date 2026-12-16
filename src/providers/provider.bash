# provider_ - what every provider adapter shares. Each provider has its own
# file (github.bash, ...). A capability is a function that exists:
#   provider_<kind>_whoami <alias> <token>     sets PV_LOGIN PV_USERID PV_SCOPES PV_EXPIRES
#   provider_<kind>_git_username <alias>       username for HTTPS git auth
#   provider_<kind>_exec <alias> <token> ...   run the provider CLI as the account
# Discover with provider_has <kind> <capability>. Tokens reach the provider
# CLIs only through their environment, and curl only through a config pipe.

PV_LOGIN=""
PV_USERID=""
PV_SCOPES=""
PV_EXPIRES=""
PV_ERROR=""

provider_has() {
  declare -F "provider_$1_$2" >/dev/null
}

provider_title() {
  case $1 in
    github) printf 'GitHub\n' ;;
    gitlab) printf 'GitLab\n' ;;
    bitbucket) printf 'Bitbucket Cloud\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

provider_cli() {
  case $1 in
    github) printf 'gh\n' ;;
    gitlab) printf 'glab\n' ;;
    bitbucket) printf 'twg\n' ;;
    *) return 1 ;;
  esac
}

provider_default_host() {
  case $1 in
    github) printf 'github.com\n' ;;
    gitlab) printf 'gitlab.com\n' ;;
    bitbucket) printf 'bitbucket.org\n' ;;
    *) return 1 ;;
  esac
}

provider__reset() {
  PV_LOGIN="" PV_USERID="" PV_SCOPES="" PV_EXPIRES="" PV_ERROR=""
}

# Exit code for a failed API call, from its error text.
provider__classify() {
  case $1 in
    *"HTTP 401"* | *"HTTP 403"* | *"401 Unauthorized"* | *"403 Forbidden"* | *"Bad credentials"*)
      return "${EX_AUTH}"
      ;;
    *) return "${EX_NETWORK}" ;;
  esac
}

provider__failed() {
  local rc=0
  PV_ERROR=$(log_scrub "${RUN_ERR:-command failed}")
  PV_ERROR=${PV_ERROR%%$'\n'*}
  provider__classify "${RUN_ERR}" || rc=$?
  return "${rc}"
}

# GET a JSON API URL with a bearer token. The Authorization header travels
# through a curl config on a pipe, never through argv. Sets RUN_OUT (body).
provider__http_get() {
  local url=$1 token=$2 proto="=https" esc code
  if ! util_url_allows_token "${url}"; then
    die "${EX_CONFIG}" "refusing to send a token to ${url}" "use https (plain http is only allowed for localhost)"
  fi
  run_require curl
  if [[ ${url} == http://* ]]; then
    proto="=http"
  fi
  esc=${token//\\/\\\\}
  esc=${esc//\"/\\\"}
  run_capture curl --silent --show-error --proto "${proto}" --max-time 30 \
    -K <(printf 'header = "Authorization: Bearer %s"\n' "${esc}") \
    -w '\n%{http_code}' -- "${url}"
  if ((RUN_RC != 0)); then
    PV_ERROR=$(log_scrub "${RUN_ERR}")
    return "${EX_NETWORK}"
  fi
  code=${RUN_OUT##*$'\n'}
  RUN_OUT=${RUN_OUT%$'\n'*}
  case ${code} in
    2??) return 0 ;;
    401 | 403)
      PV_ERROR="HTTP ${code}"
      return "${EX_AUTH}"
      ;;
    *)
      PV_ERROR="HTTP ${code} from ${url}"
      return "${EX_NETWORK}"
      ;;
  esac
}

provider__auth_methods() {
  case $1 in
    github) printf 'gh login (browser or token), tokenFile\n' ;;
    gitlab) printf 'personal access token, import from glab, tokenFile\n' ;;
    bitbucket) printf 'API token + Atlassian email, tokenFile\n' ;;
    *) printf -- '-\n' ;;
  esac
}

provider__capabilities() {
  local cap out=""
  for cap in whoami git_username exec; do
    if provider_has "$1" "${cap}"; then
      out+="${out:+, }${cap}"
    fi
  done
  printf '%s\n' "${out}"
}
