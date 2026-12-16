# host_ - provider hosts (built-in and configured)

host_builtin_provider() {
  case $1 in
    github.com) printf 'github\n' ;;
    gitlab.com) printf 'gitlab\n' ;;
    bitbucket.org) printf 'bitbucket\n' ;;
    *) return 1 ;;
  esac
}

host_exists() {
  if host_builtin_provider "$1" >/dev/null; then
    return 0
  fi
  cfg_subsection_source host "$1"
}

host_provider() {
  if host_builtin_provider "$1"; then
    return 0
  fi
  cfg_get "host.$1.provider"
}

# Hostnames (lowercase) that Git remotes for this host may use.
host_git_hostnames() {
  local id=$1 weburl sshhost h
  case ${id} in
    github.com) printf 'github.com\nssh.github.com\n' ;;
    gitlab.com) printf 'gitlab.com\naltssh.gitlab.com\n' ;;
    bitbucket.org) printf 'bitbucket.org\naltssh.bitbucket.org\n' ;;
    *)
      weburl=$(cfg_get "host.${id}.weburl" "")
      if [[ ${weburl} =~ ^https://([^/:]+) ]]; then
        util_lower "${BASH_REMATCH[1]}"
      fi
      sshhost=$(cfg_get "host.${id}.sshhost" "")
      if [[ -n ${sshhost} ]]; then
        h=${sshhost%%:*}
        util_lower "${h}"
      fi
      ;;
  esac
}

# host[:port] that Git and the provider CLIs use for this host.
host_authority() {
  local weburl rest
  if host_builtin_provider "$1" >/dev/null; then
    printf '%s\n' "$1"
    return 0
  fi
  weburl=$(cfg_get "host.$1.weburl" "")
  rest=${weburl#*://}
  printf '%s\n' "${rest%%/*}"
}

# Base web URL without a trailing slash (scheme://authority[/prefix]).
host_web_url() {
  local weburl
  if host_builtin_provider "$1" >/dev/null; then
    printf 'https://%s\n' "$1"
    return 0
  fi
  weburl=$(cfg_get "host.$1.weburl" "")
  printf '%s\n' "${weburl%/}"
}

# REST API base URL (overridable with apiUrl).
host_api_url() {
  local id=$1 provider web
  if cfg_lookup "host.${id}.apiurl" && [[ -n ${REPLY} ]]; then
    printf '%s\n' "${REPLY%/}"
    return 0
  fi
  provider=$(host_provider "${id}") || return 1
  web=$(host_web_url "${id}")
  case ${provider}:${id} in
    github:github.com) printf 'https://api.github.com\n' ;;
    github:*) printf '%s/api/v3\n' "${web}" ;;
    gitlab:*) printf '%s/api/v4\n' "${web}" ;;
    bitbucket:bitbucket.org) printf 'https://api.bitbucket.org/2.0\n' ;;
    *) printf '%s\n' "${web}" ;;
  esac
}
