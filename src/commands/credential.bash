# gitx credential: the git credential helper protocol

# gitx credential <get|store|erase>: git's credential helper protocol. Never
# prompts; on any doubt gitx gives no answer of its own.
cmd_credential() {
  local op=${1:-} mode rec alias user token answer=""
  OPT_NO_INPUT=1
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx credential <get|store|erase> (git runs this; see: gitx help git)"
  fi
  if [[ -n ${GITX_CREDENTIAL_FALLBACK:-} ]]; then
    # gitx is running its own fallback helpers: never answer or recurse.
    cat >/dev/null || true
    return 0
  fi
  case ${op} in
    get | store | erase) ;;
    *)
      # git's protocol: ignore operations a helper does not know
      cat >/dev/null || true
      return 0
      ;;
  esac
  cred_read_request
  mode=$( (cfg_load && cfg_get gitx.helperfallback after) 2>/dev/null) || mode=after
  case ${mode} in
    before | off) ;;
    *) mode=after ;;
  esac
  cred_helper_chain
  if [[ ${mode} == off ]]; then
    CRED_FALLBACK=()
  fi
  if [[ ${op} != get ]]; then
    alias=$(cred__own match) || alias=""
    if [[ -n ${alias} ]]; then
      # gitx's own token: never handed to other helpers
      if [[ ${op} == erase ]]; then
        cred__record_failure "${alias}"
      else
        cfg_load
        rm -f -- "$(auth__failure_file "${alias}")"
      fi
      return 0
    fi
    cred_fallback_forward "${op}"
    return 0
  fi
  if [[ ${mode} == before ]]; then
    answer=$(cred_fallback_get)
    if cred__state_complete "${CRED_INPUT}${answer}"; then
      printf '%s' "${answer}"
      return 0
    fi
  fi
  # kept on failure: the account comes before a token that fails to load
  rec=$(cred__own get) || true
  if [[ -n ${rec} ]]; then
    {
      IFS= read -r alias || true
      IFS= read -r user || true
      IFS= read -r token || true
    } <<<"${rec}"
    if [[ -z ${token} ]]; then
      # gitx picked the account but has no token for it: only a fallback
      # answer for that same account will do
      if [[ ${mode} == after ]]; then
        cred_fallback_for "${alias}" "${user}"
      fi
      return 0
    fi
    log_register_secret "${token}"
    log_verbose "git credential for ${CRED_PROTOCOL}://${CRED_HOST}: account '${alias}'"
    printf 'username=%s\npassword=%s\n' "${user}" "${token}"
    return 0
  fi
  if [[ ${mode} == after ]]; then
    cred_fallback_get
  else
    printf '%s' "${answer}"
  fi
}
