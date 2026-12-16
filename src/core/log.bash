# log_ - all diagnostics go to stderr, scrubbed

_GITX_SECRET_VALUES=()

# Remember a secret value so that it is redacted from every log line.
log_register_secret() {
  local value=${1:-}
  if ((${#value} >= 8)); then
    _GITX_SECRET_VALUES+=("${value}")
  fi
}

# Redact known secret values and well-known token shapes from text.
log_scrub() {
  local text=$1 value
  for value in ${_GITX_SECRET_VALUES[@]+"${_GITX_SECRET_VALUES[@]}"}; do
    text=${text//"${value}"/[REDACTED]}
  done
  printf '%s\n' "${text}" | sed -E \
    -e 's/(gh[pousr]_)[A-Za-z0-9_]{16,}/\1[REDACTED]/g' \
    -e 's/(github_pat_)[A-Za-z0-9_]{16,}/\1[REDACTED]/g' \
    -e 's/(gl(pat|oas|rt|ft|cbt|dt|soat)-)[A-Za-z0-9_.-]{16,}/\1[REDACTED]/g' \
    -e 's/(AT[AC]TT)[A-Za-z0-9_=+\/-]{16,}/\1[REDACTED]/g' \
    -e 's/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/[REDACTED-JWT]/g' \
    -e 's/([Aa]uthorization:[[:space:]]*([A-Za-z]+[[:space:]]+)?)[^[:space:]]+/\1[REDACTED]/g' \
    -e 's/([Pp][Rr][Ii][Vv][Aa][Tt][Ee]-[Tt][Oo][Kk][Ee][Nn]:[[:space:]]*)[^[:space:]]+/\1[REDACTED]/g' \
    -e 's#(://[^/:@[:space:]]+:)[^@/[:space:]]+@#\1[REDACTED]@#g' \
    -e 's/([A-Za-z_]*([Tt][Oo][Kk][Ee][Nn]|[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd])=)[^[:space:]]+/\1[REDACTED]/g'
}

log__color() {
  # $1 = ANSI color code; only when stderr is a terminal and color allowed
  if [[ ${OPT_COLOR} == never || -n ${NO_COLOR:-} ]]; then
    return 1
  fi
  if [[ ${OPT_COLOR} == always || (-t 2 && ${TERM:-dumb} != dumb) ]]; then
    printf '\033[%sm' "$1"
    return 0
  fi
  return 1
}

log__emit() {
  # $1 = label ("" for none), $2 = color code, $3 = message
  local label=$1 color=$2 msg on="" off=""
  msg=$(log_scrub "$3")
  out_prog_text "${msg}"
  msg=${REPLY}
  if [[ -n ${label} ]] && on=$(log__color "${color}"); then
    off=$'\033[0m'
  fi
  if [[ -n ${label} ]]; then
    printf '%s: %s%s:%s %s\n' "${GITX_PROG}" "${on}" "${label}" "${off}" "${msg}" >&2
  else
    printf '%s: %s\n' "${GITX_PROG}" "${msg}" >&2
  fi
}

log_debug() {
  if [[ ${OPT_DEBUG} == 1 ]]; then
    log__emit "debug" "2" "$*"
  fi
}

log_verbose() {
  if [[ ${OPT_VERBOSE} == 1 || ${OPT_DEBUG} == 1 ]]; then
    log__emit "" "" "$*"
  fi
}

log_info() {
  if [[ ${OPT_QUIET} != 1 ]]; then
    log__emit "" "" "$*"
  fi
}

log_warn() {
  log__emit "warning" "33" "$*"
}
