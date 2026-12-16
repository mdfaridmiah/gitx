# err_ - typed errors and exit codes

err_code_name() {
  case $1 in
    "${EX_USAGE}") printf 'usage\n' ;;
    "${EX_AUTH}") printf 'auth\n' ;;
    "${EX_AMBIGUOUS}") printf 'ambiguous_account\n' ;;
    "${EX_NOTFOUND}") printf 'not_found\n' ;;
    "${EX_NETWORK}") printf 'network\n' ;;
    "${EX_UNSUPPORTED}") printf 'unsupported\n' ;;
    "${EX_CONFIG}") printf 'config\n' ;;
    "${EX_INTERRUPTED}") printf 'interrupted\n' ;;
    *) printf 'error\n' ;;
  esac
}

# err_report <code> <message> [hint] [extra-json-object]
err_report() {
  local code=$1 msg hint extra=${4:-}
  if [[ -z ${extra} ]]; then
    extra='{}'
  fi
  msg=$(log_scrub "$2")
  out_prog_text "${msg}"
  msg=${REPLY}
  hint=""
  if [[ -n ${3:-} ]]; then
    hint=$(log_scrub "$3")
    out_prog_text "${hint}"
    hint=${REPLY}
  fi
  if [[ ${OPT_JSON} == 1 ]] && util_has_cmd jq; then
    jq -cn \
      --arg code "$(err_code_name "${code}")" \
      --arg message "${msg}" \
      --arg hint "${hint}" \
      --argjson exit "${code}" \
      --argjson extra "${extra}" \
      '{error: ({code: $code, message: $message, exit: $exit}
        + (if $hint == "" then {} else {hint: $hint} end) + $extra)}' >&2
    return 0
  fi
  local on="" off=""
  if on=$(log__color 31); then
    off=$'\033[0m'
  fi
  printf '%s: %serror:%s %s\n' "${GITX_PROG}" "${on}" "${off}" "${msg}" >&2
  if [[ -n ${hint} ]]; then
    printf '  hint: %s\n' "${hint}" >&2
  fi
}

# die <code> <message> [hint] [extra-json-object]
die() {
  err_report "$@"
  exit "$1"
}
