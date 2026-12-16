# ssh_ - SSH keys per account. git uses them through core.sshCommand
#
# (`ssh -i <key> -o IdentitiesOnly=yes`), so remote URLs stay canonical.
# Passphrases stay with ssh-keygen / ssh-agent; gitx never sees them.

# SSH endpoint of an account's host (REPLY = host, SSH_PORT = port or "").
SSH_PORT=""

ssh_endpoint() {
  local host ssh
  host=$(cfg_get "account.$1.host")
  SSH_PORT=""
  ssh=$(cfg_get "host.${host}.sshhost" "")
  if [[ -z ${ssh} ]]; then
    if host_builtin_provider "${host}" >/dev/null; then
      ssh=${host}
    else
      ssh=$(host_authority "${host}")
      ssh=${ssh%%:*}
    fi
  fi
  if [[ ${ssh} == *:* ]]; then
    SSH_PORT=${ssh##*:}
    ssh=${ssh%%:*}
  fi
  REPLY=${ssh}
}

# Where to add a public key by hand for an account.
ssh_settings_url() {
  local host web
  host=$(cfg_get "account.$1.host")
  web=$(host_web_url "${host}")
  case $(host_provider "${host}") in
    github) printf '%s/settings/ssh/new\n' "${web}" ;;
    gitlab) printf '%s/-/user_settings/ssh_keys\n' "${web}" ;;
    bitbucket) printf 'https://bitbucket.org/account/settings/ssh-keys/\n' ;;
    *) printf '%s\n' "${web}" ;;
  esac
}

# Normalized "~/..." form of a key path given on the command line.
ssh__key_arg() {
  local path
  path=$(util_expand_home "$1")
  if [[ ${path} != /* ]]; then
    path="$(pwd -P)/${path}"
  fi
  util_tilde "$(util_normalize_path "${path}")"
}

# SHA256 fingerprint of a key file (public or private), or nothing.
ssh_fingerprint() {
  local out
  out=$(ssh-keygen -l -f "$1" 2>/dev/null || true)
  out=${out#* }
  printf '%s\n' "${out%% *}"
}

# ssh_shadowing_keys <alias>: keys that ssh offers before the account's own
# key on its host, one per line (~ paths). ssh tries every key ssh-agent holds
# before the files given with -i, IdentitiesOnly included, so a key that the
# user's ssh config gives that host (IdentityFile) and the agent holds wins,
# and the host may sign in another account.
ssh_shadowing_keys() {
  local alias=$1 key abs own fps opt file fp
  local -a args=(-G -i)
  key=$(cfg_get "account.${alias}.sshkey" "")
  if [[ -z ${key} || -z ${SSH_AUTH_SOCK:-} ]] || ! util_has_cmd ssh; then
    return 0
  fi
  fps=$(ssh-add -l 2>/dev/null) || return 0
  abs=$(util_expand_home "${key}")
  own=$(ssh_fingerprint "${abs}")
  ssh_endpoint "${alias}"
  args+=("${abs}" -o IdentitiesOnly=yes)
  if [[ -n ${SSH_PORT} ]]; then
    args+=(-p "${SSH_PORT}")
  fi
  # shellcheck disable=SC2029 # ssh -G only prints the configuration
  while read -r opt file; do
    if [[ ${opt} != identityfile ]]; then
      continue
    fi
    file=$(util_expand_home "${file}")
    if [[ ${file} == "${abs}" || ! -f ${file} ]]; then
      continue
    fi
    fp=$(ssh_fingerprint "${file}")
    if [[ -n ${fp} && ${fp} != "${own}" && ${fps} == *" ${fp} "* ]]; then
      util_tilde "${file}"
    fi
  done < <(ssh "${args[@]}" "git@${REPLY}" 2>/dev/null </dev/null || true)
}

# The hint for keys that shadow an account's key (ssh_shadowing_keys).
ssh_shadowing_hint() {
  local first=${1%%$'\n'*}
  printf 'remove that IdentityFile line from your ssh config (gitx picks the key per account), or the key from ssh-agent: ssh-add -d %s\n' "${first}"
}

# ssh_set_account_key <alias> <key>: record the account's key and update
# core.sshCommand in the repositories assigned to it.
ssh_set_account_key() {
  local alias=$1 key=$2 id file line common n=0
  cfg_set "account.${alias}.sshKey" "${key}"
  cfg_ready
  id=$(account_id "${alias}")
  file=$(project__index_file)
  if [[ -f ${file} ]]; then
    while IFS= read -r line; do
      [[ ${line%%$'\t'*} == "${id}" ]] || continue
      common=${line#*$'\t'}
      [[ -d ${common} ]] || continue
      if [[ $(GIT_DIR=${common} git config --local --get gitx.account 2>/dev/null || true) == "${id}" ]]; then
        (
          export GIT_DIR=${common}
          project_apply_sshkey "${key}"
        )
        n=$((n + 1))
      fi
    done <"${file}"
  fi
  if ((n > 0)); then
    log_info "updated core.sshCommand in ${n} repositories assigned to '${alias}'"
  fi
}

# ssh_upload <alias> <public-key-file>: register the key with the provider.
ssh_upload() {
  local alias=$1 pub=$2 provider token="" rc=0 title
  provider=$(account_provider "${alias}")
  if ! provider_has "${provider}" ssh_key_add; then
    die "${EX_UNSUPPORTED}" "gitx cannot upload SSH keys to $(provider_title "${provider}")" \
      "add $(util_tilde "${pub}") at $(ssh_settings_url "${alias}")"
  fi
  if ! secret_get "${alias}" token; then
    die "${EX_AUTH}" "no credential stored for '${alias}'" "log in with: gitx auth login ${alias}"
  fi
  title=$(uname -n)
  title="gitx ${alias} (${title%%.*})"
  "provider_${provider}_ssh_key_add" "${alias}" "${token}" "${pub}" "${title}" || rc=$?
  if ((rc != 0)); then
    die "${rc}" "could not add the key to ${alias}: ${PV_ERROR}" \
      "or add $(util_tilde "${pub}") at $(ssh_settings_url "${alias}")"
  fi
  log_info "added the public key to ${alias} on $(cfg_get "account.${alias}.host") as \"${title}\""
}
