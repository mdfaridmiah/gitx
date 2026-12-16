# gitx ssh: keygen, key, list, test

# gitx help ssh
help_ssh() {
  cat <<'EOF'
Usage: gitx ssh <command>

Commands:
  keygen <alias> [--path <file>] [--comment <text>] [--no-passphrase] [--upload]
                     Create an ed25519 key (default ~/.ssh/gitx_<alias>) and make
                     it the account's key. Never overwrites a file. ssh-keygen asks
                     for the passphrase; --upload adds the public key to GitHub or
                     GitLab as the account (gh / glab)
  key <alias> <key> [--upload]
                     Make an existing private key the account's key
  list               Keys of accounts and directory rules: present, permissions,
                     fingerprint, loaded in ssh-agent
  test [alias]       Sign in with the account's key (ssh -T) and check that the
                     host greets the account's login. Without an alias, the
                     account that applies here

git uses an account's key through core.sshCommand (ssh -i <key> -o
IdentitiesOnly=yes) in repositories assigned with 'gitx project assign', a
rule's key (--ssh-key) under its directory, and in a terminal with 'gitx git
use <alias>' for the account's host, so remote URLs stay unchanged. Changing
an account's key updates its assigned repositories.
EOF
}

cmd_ssh() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    keygen) cmd_ssh_keygen "$@" ;;
    key) cmd_ssh_key "$@" ;;
    command) cmd_ssh_command "$@" ;;
    list | ls) cmd_ssh_list "$@" ;;
    test) cmd_ssh_test "$@" ;;
    "" | help) cli_help ssh ;;
    *) die "${EX_USAGE}" "unknown ssh command '${sub}'" "run: gitx help ssh" ;;
  esac
}

# An account given on the command line (alias or id) -> REPLY.
cmd__account_arg() {
  if ! account_find "$1"; then
    die "${EX_NOTFOUND}" "account '$1' not found" "list accounts with: gitx account list"
  fi
}

# How to set an account's key when the account comes from Nix.
cmd__nix_sshkey_hint() {
  log_warn "account '$1' is defined in your Nix configuration; set its key there:"
  printf '    programs.gitx.accounts.%s.sshKey = "%s";\n' "$1" "$2"
}

cmd_ssh_keygen() {
  local alias="" path="" comment="" no_pass=0 upload=0 key abs login host
  local -a args
  while (($# > 0)); do
    case $1 in
      --path) cli_value "$1" $# "${2:-}" && path=$2 && shift ;;
      --path=*) path=${1#*=} ;;
      --comment) cli_value "$1" $# "${2:-}" && comment=$2 && shift ;;
      --comment=*) comment=${1#*=} ;;
      --no-passphrase) no_pass=1 ;;
      --upload) upload=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for ssh keygen" "run: gitx help ssh" ;;
      *)
        if [[ -n ${alias} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        alias=$1
        ;;
    esac
    shift
  done
  if [[ -z ${alias} ]]; then
    die "${EX_USAGE}" "usage: gitx ssh keygen <alias> [--path <file>] [--comment <text>] [--no-passphrase] [--upload]"
  fi
  cfg_ready
  cmd__account_arg "${alias}"
  alias=${REPLY}
  run_require ssh-keygen "to create SSH keys"
  key=$(ssh__key_arg "${path:-~/.ssh/gitx_${alias}}")
  abs=$(util_expand_home "${key}")
  if [[ -e ${abs} || -e ${abs}.pub ]]; then
    die "${EX_USAGE}" "${key} already exists; gitx never overwrites keys" \
      "use it with: gitx ssh key ${alias} ${key} (or pick another --path)"
  fi
  if util_in_nix_store "${abs}"; then
    die "${EX_USAGE}" "an SSH key must not live in the Nix store (it is world-readable)"
  fi
  login=$(cfg_get "account.${alias}.login" "${alias}")
  host=$(cfg_get "account.${alias}.host")
  args=(-q -t ed25519 -f "${abs}" -C "${comment:-${login}@${host} (gitx ${alias})}")
  if ((no_pass)); then
    args+=(-N "")
  elif ! prompt_can; then
    die "${EX_USAGE}" "ssh-keygen asks for a passphrase, which needs a terminal" \
      "run it in a terminal, or pass --no-passphrase"
  fi
  if [[ ! -d $(dirname -- "${abs}") ]]; then
    mkdir -p -- "$(dirname -- "${abs}")"
    chmod 700 "$(dirname -- "${abs}")"
  fi
  if ! ssh-keygen "${args[@]}"; then
    die "${EX_ERROR}" "ssh-keygen failed"
  fi
  log_info "created ${key} ($(ssh_fingerprint "${abs}.pub"))"
  if auth__is_user_account "${alias}"; then
    ssh_set_account_key "${alias}" "${key}"
  else
    cmd__nix_sshkey_hint "${alias}" "${key}"
  fi
  if ((upload)); then
    ssh_upload "${alias}" "${abs}.pub"
  elif [[ ${OPT_QUIET} != 1 && ${OPT_JSON} != 1 ]]; then
    printf 'Add this public key to %s (or rerun with --upload next time):\n  %s\n\n' \
      "$(ssh_settings_url "${alias}")" "$(cat -- "${abs}.pub")"
  fi
  if ((no_pass == 0)) && [[ ${OPT_QUIET} != 1 && ${OPT_JSON} != 1 ]]; then
    printf 'Load it into your agent: ssh-add%s %s\n' \
      "$([[ $(uname -s) == Darwin ]] && printf ' --apple-use-keychain')" "${key}"
  fi
  out_done "account '${alias}' uses ${key}; check it with: gitx ssh test ${alias}" \
    "$(jq -cn --arg alias "${alias}" --arg key "${key}" --arg fp "$(ssh_fingerprint "${abs}.pub")" \
      --argjson uploaded "${upload}" '{sshKey: {account: $alias, path: $key, fingerprint: $fp, uploaded: ($uploaded == 1)}}')"
}

cmd_ssh_key() {
  local alias="" path="" key abs mode upload=0
  while (($# > 0)); do
    case $1 in
      --upload) upload=1 ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for ssh key" ;;
      *)
        if [[ -z ${alias} ]]; then
          alias=$1
        elif [[ -z ${path} ]]; then
          path=$1
        else
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        ;;
    esac
    shift
  done
  if [[ -z ${alias} || -z ${path} ]]; then
    die "${EX_USAGE}" "usage: gitx ssh key <alias> <private-key-file> [--upload]"
  fi
  cfg_ready
  cmd__account_arg "${alias}"
  alias=${REPLY}
  key=$(ssh__key_arg "${path%.pub}")
  abs=$(util_expand_home "${key}")
  if [[ ! -f ${abs} ]]; then
    die "${EX_NOTFOUND}" "no private key at ${key}"
  fi
  if util_in_nix_store "${abs}"; then
    die "${EX_USAGE}" "an SSH key must not live in the Nix store (it is world-readable)"
  fi
  if [[ -z $(ssh_fingerprint "${abs}") ]]; then
    die "${EX_USAGE}" "${key} is not an SSH private key (ssh-keygen cannot read it)"
  fi
  mode=$(util_file_mode "${abs}" || printf '600')
  if ((8#${mode} & 8#077)); then
    log_warn "${key} is accessible by other users (mode ${mode}); ssh refuses such keys: chmod 600 ${key}"
  fi
  if auth__is_user_account "${alias}"; then
    ssh_set_account_key "${alias}" "${key}"
  else
    cmd__nix_sshkey_hint "${alias}" "${key}"
  fi
  if ((upload)); then
    if [[ ! -f ${abs}.pub ]]; then
      die "${EX_NOTFOUND}" "no public key at ${key}.pub to upload"
    fi
    ssh_upload "${alias}" "${abs}.pub"
  fi
  out_done "account '${alias}' uses ${key}; check it with: gitx ssh test ${alias}" \
    "$(jq -cn --arg alias "${alias}" --arg key "${key}" '{sshKey: {account: $alias, path: $key}}')"
}

cmd_ssh_list() {
  local name key abs status fp agent_fps="" agent=0 loaded rows=$'OWNER\tKEY\tSTATUS\tFINGERPRINT\tIN AGENT\n' json="[]" n=0 mode
  cli_no_args "ssh list" "$@"
  cfg_ready
  if [[ -n ${SSH_AUTH_SOCK:-} ]] && agent_fps=$(ssh-add -l 2>/dev/null); then
    agent=1
  fi
  while IFS=$'\t' read -r name key; do
    [[ -n ${name} ]] || continue
    abs=$(util_expand_home "${key}")
    fp="" loaded="-"
    if [[ ! -f ${abs} ]]; then
      status="missing"
    else
      fp=$(ssh_fingerprint "${abs}")
      mode=$(util_file_mode "${abs}" || printf '600')
      if [[ -z ${fp} ]]; then
        status="not a key"
      elif ((8#${mode} & 8#077)); then
        status="mode ${mode} (chmod 600)"
      else
        status="ok"
      fi
      if ((agent)) && [[ -n ${fp} ]]; then
        loaded="no"
        if [[ ${agent_fps} == *" ${fp} "* ]]; then
          loaded="yes"
        fi
      fi
    fi
    n=$((n + 1))
    rows+="${name}"$'\t'"${key}"$'\t'"${status}"$'\t'"${fp:--}"$'\t'"${loaded}"$'\n'
    json=$(jq -c --arg owner "${name}" --arg key "${key}" --arg status "${status}" --arg fp "${fp}" \
      --arg loaded "${loaded}" \
      '. + [{owner: $owner, path: $key, status: $status, fingerprint: (if $fp == "" then null else $fp end),
             inAgent: (if $loaded == "-" then null else ($loaded == "yes") end)}]' <<<"${json}")
  done < <(
    while IFS= read -r name; do
      if [[ -n ${name} ]] && cfg_lookup "account.${name}.sshkey" && [[ -n ${REPLY} ]]; then
        printf 'account %s\t%s\n' "${name}" "${REPLY}"
      fi
    done < <(account_list)
    while IFS= read -r name; do
      if [[ -n ${name} ]] && cfg_lookup "rule.${name}.sshkey" && [[ -n ${REPLY} ]]; then
        printf 'rule %s\t%s\n' "${name}" "${REPLY}"
      fi
    done < <(cfg_subsections rule)
  )
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "${json}" | jq .
  elif ((n == 0)); then
    log_info "no SSH keys configured (create one with: gitx ssh keygen <alias>)"
  else
    printf '%s' "${rows}" | out_table
    if ((agent == 0)); then
      log_info "no ssh-agent reachable (SSH_AUTH_SOCK); IN AGENT is unknown"
    fi
  fi
}

# gitx ssh test [alias]: authenticate with the account's key and check that
# the provider greets the expected user.
cmd_ssh_test() {
  local alias=${1:-} host key abs out rc=0 who="" login expected shown shadow
  local -a sshcmd
  if (($# > 1)); then
    die "${EX_USAGE}" "usage: gitx ssh test [alias]"
  fi
  cfg_ready
  if [[ -n ${alias} ]]; then
    cmd__account_arg "${alias}"
    alias=${REPLY}
  else
    resolve_gather ""
    resolve_or_die cli
    alias=${RES_ALIAS}
  fi
  run_require ssh "to test SSH access"
  ssh_endpoint "${alias}"
  host=${REPLY}
  sshcmd=(ssh -T -o ConnectTimeout=15)
  if ! prompt_can; then
    sshcmd+=(-o BatchMode=yes)
  fi
  key=$(cfg_get "account.${alias}.sshkey" "")
  if [[ -n ${key} ]]; then
    abs=$(util_expand_home "${key}")
    if [[ ! -f ${abs} ]]; then
      die "${EX_NOTFOUND}" "account '${alias}' uses ${key}, which does not exist" \
        "create it with: gitx ssh keygen ${alias}, or pick another with: gitx ssh key ${alias} <key>"
    fi
    sshcmd+=(-i "${abs}" -o IdentitiesOnly=yes)
  fi
  if [[ -n ${SSH_PORT} ]]; then
    sshcmd+=(-p "${SSH_PORT}")
  fi
  sshcmd+=("git@${host}")
  log_verbose "running: ${sshcmd[*]}"
  out=$("${sshcmd[@]}" 2>&1 </dev/null) || rc=$?
  out=$(log_scrub "${out}")
  if [[ ${out} =~ Hi\ ([^![:space:]]+)!\ You.ve\ successfully\ authenticated ]]; then
    who=${BASH_REMATCH[1]}
  elif [[ ${out} =~ Welcome\ to\ GitLab,\ @([^![:space:]]+)! ]]; then
    who=${BASH_REMATCH[1]}
  elif [[ ${out} =~ logged\ in\ as\ ([^.[:space:]]+) ]]; then
    who=${BASH_REMATCH[1]}
  elif [[ ${out} == *"authenticated via"* ]]; then
    who="?"
  fi
  login=$(cfg_get "account.${alias}.login" "")
  expected="${key:-your default SSH keys}"
  if [[ -z ${who} ]]; then
    case ${out} in
      *"Permission denied"*)
        die "${EX_AUTH}" "${host} rejected ${expected} for '${alias}'" \
          "add the public key at $(ssh_settings_url "${alias}")$([[ -n ${key} ]] && printf ' (or: gitx ssh key %s %s --upload)' "${alias}" "${key}")"
        ;;
      *"Host key verification failed"* | *"REMOTE HOST IDENTIFICATION HAS CHANGED"*)
        die "${EX_AUTH}" "ssh does not trust ${host}'s host key" \
          "check it, then connect once by hand: ssh -T git@${host}"
        ;;
      *) die "${EX_NETWORK}" "ssh to ${host} failed (exit ${rc}): ${out%%$'\n'*}" ;;
    esac
  fi
  if [[ ${who} != "?" && -n ${login} && $(util_lower "${who}") != "$(util_lower "${login}")" ]]; then
    shadow=$(ssh_shadowing_keys "${alias}")
    if [[ -n ${shadow} ]]; then
      die "${EX_AUTH}" "${host} signs in as '${who}', not '${login}': ssh offered $(util_join_lines "${shadow}") (held by ssh-agent and given to ${host} by your ssh config) before ${key}" \
        "$(ssh_shadowing_hint "${shadow}")"
    fi
    die "${EX_AUTH}" "${expected} signs in to ${host} as '${who}', but account '${alias}' is '${login}'" \
      "use the key that belongs to ${login}: gitx ssh key ${alias} <key>"
  fi
  shown=${who}
  if [[ ${shown} == "?" ]]; then
    shown=${login:-an unnamed user}
  fi
  out_done "ok: ${expected} signs in to ${host} as '${shown}' (account '${alias}')" \
    "$(jq -cn --arg alias "${alias}" --arg host "${host}" --arg user "${who}" --arg key "${key}" \
      '{ssh: {account: $alias, host: $host, user: (if $user == "?" then null else $user end),
              key: (if $key == "" then null else $key end), ok: true}}')"
}
