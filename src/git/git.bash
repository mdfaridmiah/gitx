# git_ - repository inspection and remote URL parsing

GIT_URL_SCHEME=""
GIT_URL_USER=""
GIT_URL_HOST=""
GIT_URL_PORT=""
GIT_URL_PATH=""
GIT_URL_OWNER=""
GIT_URL_REPO=""

# Parse a Git remote URL into GIT_URL_* (password in userinfo is discarded).
# Returns 1 for local paths and unparseable input. All GIT_URL_* fields are
# part of the function's interface even where a caller uses only some.
# shellcheck disable=SC2034
git_parse_url() {
  local url=$1 userinfo="" path
  GIT_URL_SCHEME="" GIT_URL_USER="" GIT_URL_HOST="" GIT_URL_PORT=""
  GIT_URL_PATH="" GIT_URL_OWNER="" GIT_URL_REPO=""
  local re_url='^([A-Za-z][A-Za-z0-9+.-]*)://(([^@/]*)@)?(\[[^]/]+\]|[^/:@]+)(:([0-9]*))?(/.*)?$'
  local re_scp='^(([^@/:]+)@)?([^/:@]+):(.*)$'
  if [[ ${url} =~ ${re_url} ]]; then
    GIT_URL_SCHEME=$(util_lower "${BASH_REMATCH[1]}")
    userinfo=${BASH_REMATCH[3]}
    GIT_URL_HOST=${BASH_REMATCH[4]}
    GIT_URL_PORT=${BASH_REMATCH[6]}
    path=${BASH_REMATCH[7]}
    case ${GIT_URL_SCHEME} in
      https | http | ssh | git | git+ssh | ssh+git) ;;
      *) return 1 ;;
    esac
    GIT_URL_USER=${userinfo%%:*}
  elif [[ ${url} == *://* ]]; then
    return 1
  elif [[ ${url} =~ ${re_scp} ]]; then
    GIT_URL_SCHEME="ssh"
    GIT_URL_USER=${BASH_REMATCH[2]}
    GIT_URL_HOST=${BASH_REMATCH[3]}
    path=${BASH_REMATCH[4]}
  else
    return 1
  fi
  if [[ -z ${GIT_URL_HOST} ]]; then
    return 1
  fi
  GIT_URL_HOST=$(util_lower "${GIT_URL_HOST}")
  path=${path#/}
  path=${path#\~/}
  path=${path%/}
  path=${path%.git}
  GIT_URL_PATH=${path}
  GIT_URL_REPO=${path##*/}
  if [[ ${path} == */* ]]; then
    GIT_URL_OWNER=${path%/*}
  fi
  return 0
}

git_in_worktree() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1
}
