# prompt_ - interactive input, always via /dev/tty and never with --no-input

prompt_can() {
  if [[ ${OPT_NO_INPUT} == 1 ]]; then
    return 1
  fi
  { : </dev/tty; } 2>/dev/null
}

# prompt_secret <label> <var>: hidden input.
prompt_secret() {
  local _ps_value=""
  printf '%s: ' "$1" >/dev/tty
  IFS= read -rs _ps_value </dev/tty || true
  printf '\n' >/dev/tty
  printf -v "$2" '%s' "${_ps_value}"
}

# prompt_text <label> <var> [default]
prompt_text() {
  local _pt_value="" _pt_def=${3:-}
  if [[ -n ${_pt_def} ]]; then
    printf '%s [%s]: ' "$1" "${_pt_def}" >/dev/tty
  else
    printf '%s: ' "$1" >/dev/tty
  fi
  IFS= read -r _pt_value </dev/tty || true
  printf -v "$2" '%s' "${_pt_value:-${_pt_def}}"
}

prompt_confirm() {
  local answer=""
  printf '%s [y/N]: ' "$1" >/dev/tty
  IFS= read -r answer </dev/tty || true
  case ${answer} in
    [Yy] | [Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

# Ask before a destructive change; --yes answers for the user.
confirm_or_die() {
  if [[ ${OPT_YES} == 1 ]]; then
    return 0
  fi
  if ! prompt_can; then
    die "${EX_USAGE}" "$1" "pass --yes to confirm without a prompt"
  fi
  if ! prompt_confirm "$1"; then
    die "${EX_ERROR}" "cancelled"
  fi
}
