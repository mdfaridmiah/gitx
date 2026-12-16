# The git source: HTTPS credentials, SSH key and commit identity

# use__git <alias>: shell code (appended to USE_CODE) that makes git in this
# terminal use the account, or go back to normal with an empty <alias>: take
# back the GIT_CONFIG_* entries an earlier `gitx use` added, keeping the
# user's own, then add the account's identity and SSH command. Sets USE_IDENT
# and USE_SSHKEY to what git uses now.
use__git() {
  local alias=$1 base=0 count=0 i ident="" key="" v k value q shadow origin helpers
  USE_IDENT="" USE_SSHKEY=""
  if [[ ${GITX_SHELL_CONFIG:-} =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
    base=${BASH_REMATCH[1]}
    count=${BASH_REMATCH[2]}
    for ((i = base; i < base + count; i++)); do
      USE_CODE+="unset GIT_CONFIG_KEY_${i} GIT_CONFIG_VALUE_${i}"$'\n'
    done
    if ((base == 0)); then
      USE_CODE+="unset GIT_CONFIG_COUNT"$'\n'
    else
      USE_CODE+="export GIT_CONFIG_COUNT=${base}"$'\n'
    fi
  elif [[ ${GIT_CONFIG_COUNT:-0} =~ ^[0-9]+$ ]]; then
    base=${GIT_CONFIG_COUNT:-0}
  else
    base=-1
  fi
  if [[ -z ${alias} ]]; then
    USE_CODE+="unset GITX_GIT_ACCOUNT GITX_SHELL_CONFIG"$'\n'
    return 0
  fi
  shell__quote "${alias}"
  USE_CODE+="export GITX_GIT_ACCOUNT=${REPLY}"$'\n'
  origin=$(cred_origin "$(host_web_url "$(cfg_get "account.${alias}.host")")")
  if [[ -n ${origin} ]]; then
    gitcfg__chain_for "${origin}"
    if ((CRED_GITX == 0)); then
      helpers=$(util_join_lines "$(printf '%s\n' ${CRED_ACTUAL[@]+"${CRED_ACTUAL[@]}"})")
      log_warn "git asks ${helpers:-no credential helper} for ${origin}, not gitx, so git over HTTPS does not use '${alias}' yet"
      printf '  hint: %s\n' "wire git once with: gitx git setup" >&2
    fi
  fi

  ident=$(cfg_get "account.${alias}.identity" "")
  if [[ -n ${ident} ]] && ! cfg_subsection_source identity "${ident}" >/dev/null; then
    log_warn "account '${alias}' names identity '${ident}', which does not exist; commits keep your usual identity"
    ident=""
  fi
  key=$(cfg_get "account.${alias}.sshkey" "")
  if [[ -n ${ident} || -n ${key} ]]; then
    v=$(doc__version git --version)
    if ((base < 0)); then
      log_warn "GIT_CONFIG_COUNT is not a number; git keeps your usual identity and SSH key here"
      ident="" key=""
    elif [[ -n ${v} ]] && ! util_version_ge "${v}" 2.31; then
      log_warn "git keeps your usual identity and SSH key here: that needs git 2.31 or newer (you have ${v})"
      ident="" key=""
    fi
  fi
  i=${base}
  if [[ -n ${ident} ]]; then
    while IFS=$'\t' read -r k value; do
      shell__quote "${k}"
      q=${REPLY}
      shell__quote "${value}"
      USE_CODE+="export GIT_CONFIG_KEY_${i}=${q} GIT_CONFIG_VALUE_${i}=${REPLY}"$'\n'
      i=$((i + 1))
    done < <(project__identity_values "${ident}")
    USE_IDENT=${ident}
  fi
  if [[ -n ${key} ]]; then
    # Named ssh, so git passes it OpenSSH's options (port, protocol).
    # shellcheck disable=SC2016 # the launcher's own code
    shell__write_launcher git ssh "git's SSH command, with the key of this terminal's account for git" \
      'cmd=$(gitx ssh command "$@") || cmd=ssh'$'\n''exec sh -c "$cmd \"\$@\"" "$cmd" "$@"'
    shell__quote "$(util_shell_quote "${REPLY}")"
    USE_CODE+="export GIT_CONFIG_KEY_${i}=core.sshCommand GIT_CONFIG_VALUE_${i}=${REPLY}"$'\n'
    i=$((i + 1))
    USE_SSHKEY=${key}
    if [[ -n ${GIT_SSH_COMMAND:-} ]]; then
      log_warn "GIT_SSH_COMMAND is set in this terminal, so git's SSH does not use '${alias}''s key"
    fi
    shadow=$(ssh_shadowing_keys "${alias}")
    if [[ -n ${shadow} ]]; then
      log_warn "ssh offers $(util_join_lines "${shadow}") before ${key} (ssh-agent holds it and your ssh config gives it to the same host), so SSH may sign in as another account"
      printf '  hint: %s\n' "$(ssh_shadowing_hint "${shadow}")" >&2
    fi
  fi
  if ((i > base)); then
    USE_CODE+="export GIT_CONFIG_COUNT=${i} GITX_SHELL_CONFIG='${base} $((i - base))'"$'\n'
  else
    USE_CODE+="unset GITX_SHELL_CONFIG"$'\n'
  fi
}

# gitx ssh command <ssh args>: the SSH command for git to run, printed for
# the launcher that git runs as core.sshCommand in a terminal with gitx git
# use (the launcher runs it in git's own environment). For the host of the
# terminal's account for git: ssh with that account's key. For other hosts
# (and an account without a key): what git would run without gitx, the
# repository's or a directory rule's core.sshCommand, else ssh. Never fails:
# on any doubt it prints ssh.
cmd_ssh_command() {
  local arg skip=0 host="" cmd="" base=0
  for arg in "$@"; do
    if ((skip)); then
      skip=0
      continue
    fi
    case ${arg} in
      -[BbcDEeFIiJLlmOoPpQRSWw]) skip=1 ;;
      -*) ;;
      *)
        host=${arg#*@}
        break
        ;;
    esac
  done
  if [[ -n ${host} ]]; then
    cmd=$(use__ssh_key_command "${host}" 2>/dev/null || true)
  fi
  if [[ -z ${cmd} ]]; then
    if [[ ${GITX_SHELL_CONFIG:-} =~ ^([0-9]+)\ ([0-9]+)$ ]]; then
      base=${BASH_REMATCH[1]}
    fi
    cmd=$(GIT_CONFIG_COUNT=${base} git config --get core.sshCommand 2>/dev/null || true)
    if [[ ${cmd} == *"/shims/git/ssh"* ]]; then
      cmd=""
    fi
  fi
  printf '%s\n' "${cmd:-ssh}"
}

# The ssh command with the key of the terminal's account for git (or of
# GITX_ACCOUNT, set by gitx exec), when that account is for <host>.
use__ssh_key_command() {
  local name key
  for name in "${GITX_ACCOUNT:-}" "${GITX_GIT_ACCOUNT:-}"; do
    if [[ -z ${name} ]]; then
      continue
    fi
    cfg_ready
    if ! account_find "${name}"; then
      continue
    fi
    name=${REPLY}
    ssh_endpoint "${name}"
    if [[ ${REPLY} == "$1" ]]; then
      key=$(cfg_get "account.${name}.sshkey" "")
      if [[ -n ${key} ]]; then
        gitcfg__ssh_command "${key}"
      fi
      return 0
    fi
  done
}
