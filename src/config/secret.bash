# secret_ - token storage. Tokens travel via stdin or variables only.

GITX_SECURITY_BIN=${GITX_SECURITY_BIN:-/usr/bin/security}

# Which OS keyring is available: macos|secret-service|none (REPLY).
secret_keyring_kind() {
  case ${GITX_KEYRING:-auto} in
    macos | secret-service | none)
      REPLY=${GITX_KEYRING}
      return 0
      ;;
    auto) ;;
    *) die "${EX_CONFIG}" "GITX_KEYRING must be auto, macos, secret-service or none" ;;
  esac
  if [[ $(uname -s) == Darwin && -x ${GITX_SECURITY_BIN} ]]; then
    REPLY=macos
  elif util_has_cmd secret-tool && [[ -n ${DBUS_SESSION_BUS_ADDRESS:-} || -S ${XDG_RUNTIME_DIR:-/nonexistent}/bus ]]; then
    REPLY=secret-service
  else
    REPLY=none
  fi
}

secret__no_keyring() {
  die "${EX_AUTH}" "no OS keyring available to store credentials" \
    "use a tokenFile (e.g. sops-nix/agenix), or opt in to the plaintext store with: git config --file ${GITX_CFG_FILE} gitx.credentialStore file"
}

secret__hex() {
  printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'
}

secret__macos_get() {
  "${GITX_SECURITY_BIN}" find-generic-password -s "${GITX_KEYRING_SERVICE}" -a "$1" -w 2>/dev/null
}

secret__macos_set() {
  local id=$1 token=$2 hex got
  hex=$(secret__hex "${token}")
  if ((${#hex} > 3800)); then
    die "${EX_ERROR}" "credential is too large for the macOS Keychain command interface"
  fi
  # `security -i` reads the command from stdin, so the token never appears
  # in any process argument list. Hex encoding avoids all quoting issues.
  printf 'add-generic-password -U -s %s -a %s -l %s -X %s\n' \
    "${GITX_KEYRING_SERVICE}" "${id}" "gitx:${id}" "${hex}" \
    | "${GITX_SECURITY_BIN}" -i >/dev/null 2>&1 || true
  got=$(secret__macos_get "${id}" || true)
  if [[ ${got} != "${token}" ]]; then
    die "${EX_ERROR}" "failed to store credential in the macOS Keychain"
  fi
}

secret__macos_delete() {
  "${GITX_SECURITY_BIN}" delete-generic-password -s "${GITX_KEYRING_SERVICE}" -a "$1" >/dev/null 2>&1 || true
}

secret__ss_get() {
  secret-tool lookup service "${GITX_KEYRING_SERVICE}" account "$1" 2>/dev/null
}

secret__ss_set() {
  local id=$1 token=$2
  if ! printf '%s' "${token}" | secret-tool store --label="gitx: ${id}" \
    service "${GITX_KEYRING_SERVICE}" account "${id}" 2>/dev/null; then
    die "${EX_ERROR}" "failed to store credential with secret-tool"
  fi
}

secret__ss_delete() {
  secret-tool clear service "${GITX_KEYRING_SERVICE}" account "$1" >/dev/null 2>&1 || true
}

secret__file_path() {
  printf '%s/credentials/%s\n' "${GITX_DATA_DIR}" "$1"
}

secret__file_get() {
  local path
  path=$(secret__file_path "$1")
  if [[ ! -f ${path} ]]; then
    return 1
  fi
  printf '%s' "$(<"${path}")"
}

secret__file_set() {
  local path tmp
  path=$(secret__file_path "$1")
  mkdir -p -- "$(dirname -- "${path}")"
  chmod 700 "$(dirname -- "${path}")"
  tmp="${path}.tmp.$$"
  printf '%s' "$2" >"${tmp}"
  chmod 600 "${tmp}"
  mv -f -- "${tmp}" "${path}"
}

secret__file_delete() {
  local path
  path=$(secret__file_path "$1")
  rm -f -- "${path}"
}

# Check a tokenFile path; prints the resolved path, or dies with a reason.
secret_tokenfile_check() {
  local raw=$1 path real mode
  path=$(util_expand_home "${raw}")
  case ${path} in
    /*) ;;
    *) die "${EX_CONFIG}" "tokenFile must be an absolute path: ${raw}" ;;
  esac
  if [[ ! -e ${path} ]]; then
    die "${EX_AUTH}" "tokenFile does not exist: ${path}" \
      "check that your secret manager (sops-nix, agenix) has decrypted it"
  fi
  real=$(util_resolve_file "${path}") || die "${EX_AUTH}" "cannot resolve tokenFile: ${path}"
  if util_in_nix_store "${real}"; then
    die "${EX_CONFIG}" "tokenFile resolves into the Nix store (${NIX_STORE:-/nix/store}), which is world-readable: ${path}" \
      "use a sops-nix or agenix secret path instead of a store path"
  fi
  if [[ ! -f ${real} || ! -r ${real} ]]; then
    die "${EX_AUTH}" "tokenFile is not a readable file: ${path}"
  fi
  mode=$(util_file_mode "${real}") || die "${EX_AUTH}" "cannot read permissions of tokenFile: ${path}"
  # reject any group/other permission bits (e.g. 0640, 0604)
  if ((8#${mode} & 8#077)); then
    die "${EX_AUTH}" "tokenFile is accessible by other users (mode ${mode}): ${path}" \
      "restrict it with: chmod 600 ${path}"
  fi
  printf '%s\n' "${real}"
}

secret__tokenfile_get() {
  local real token
  real=$(secret_tokenfile_check "$1") || return $?
  token=$(<"${real}")
  # tolerate a trailing CR from files edited on Windows
  token=${token%$'\r'}
  if [[ -z ${token} || ${token} =~ [[:space:]] ]]; then
    die "${EX_AUTH}" "tokenFile must contain exactly one token: $1"
  fi
  printf '%s' "${token}"
}

# Prints the token, or nothing when gh has no login for that user.
secret__gh_get() {
  local alias=$1 host login
  host=$(cfg_get "account.${alias}.host") || return 1
  host=$(host_authority "${host}")
  login=$(cfg_get "account.${alias}.login" "")
  gh auth token --hostname "${host}" --user "${login}" 2>/dev/null || true
}

# secret__account <alias>: validate the account and set SECRET_BACKEND/SECRET_ID.
SECRET_BACKEND=""
SECRET_ID=""

secret__account() {
  if ! account_exists "$1"; then
    die "${EX_NOTFOUND}" "account '$1' not found"
  fi
  SECRET_BACKEND=$(account_credential "$1") || die "${EX_CONFIG}" "account '$1' has no host"
  SECRET_ID=$(account_id "$1")
}

# secret_get <alias> <varname>: load the account's token into <varname>.
# Returns EX_AUTH (without exiting) when no credential is stored.
# Locals are prefixed so they can never shadow the caller's <varname>.
secret_get() {
  local _sg_alias=$1 _sg_var=$2 _sg_backend _sg_id _sg_token=""
  secret__account "${_sg_alias}"
  _sg_backend=${SECRET_BACKEND}
  _sg_id=${SECRET_ID}
  log_debug "loading credential for account '${_sg_alias}' from ${_sg_backend}"
  case ${_sg_backend} in
    tokenfile)
      _sg_token=$(secret__tokenfile_get "$(cfg_get "account.${_sg_alias}.tokenfile")") || return $?
      ;;
    gh)
      run_require gh "GitHub accounts use the GitHub CLI"
      if ! cfg_lookup "account.${_sg_alias}.login" || [[ -z ${REPLY} ]]; then
        die "${EX_CONFIG}" "account '${_sg_alias}' has no login; gh needs it to pick the right GitHub account"
      fi
      _sg_token=$(secret__gh_get "${_sg_alias}") || return $?
      ;;
    file) _sg_token=$(secret__file_get "${_sg_id}" || true) ;;
    keyring)
      secret_keyring_kind
      case ${REPLY} in
        macos) _sg_token=$(secret__macos_get "${_sg_id}" || true) ;;
        secret-service) _sg_token=$(secret__ss_get "${_sg_id}" || true) ;;
        *) secret__no_keyring ;;
      esac
      ;;
    *) die "${EX_CONFIG}" "unknown credential backend '${_sg_backend}'" ;;
  esac
  if [[ -z ${_sg_token} ]]; then
    printf -v "${_sg_var}" '%s' ""
    return "${EX_AUTH}"
  fi
  log_register_secret "${_sg_token}"
  printf -v "${_sg_var}" '%s' "${_sg_token}"
}

# secret_set <alias> <token>: store a token in the account's writable backend.
secret_set() {
  local alias=$1 token=$2 backend id
  secret__account "${alias}"
  backend=${SECRET_BACKEND}
  id=${SECRET_ID}
  log_register_secret "${token}"
  case ${backend} in
    file)
      secret__file_set "${id}" "${token}"
      log_warn "stored the token of '${alias}' in plaintext at $(util_tilde "$(secret__file_path "${id}")") (gitx.credentialStore = file); prefer the OS keyring or a tokenFile"
      ;;
    keyring)
      secret_keyring_kind
      case ${REPLY} in
        macos) secret__macos_set "${id}" "${token}" ;;
        secret-service) secret__ss_set "${id}" "${token}" ;;
        *) secret__no_keyring ;;
      esac
      ;;
    tokenfile | gh)
      die "${EX_USAGE}" "account '${alias}' reads its token from ${backend}; gitx does not store it"
      ;;
    *) die "${EX_CONFIG}" "unknown credential backend '${backend}'" ;;
  esac
}

secret_delete() {
  local alias=$1 backend id
  secret__account "${alias}"
  backend=${SECRET_BACKEND}
  id=${SECRET_ID}
  case ${backend} in
    file) secret__file_delete "${id}" ;;
    keyring)
      secret_keyring_kind
      case ${REPLY} in
        macos) secret__macos_delete "${id}" ;;
        secret-service) secret__ss_delete "${id}" ;;
        *) ;;
      esac
      ;;
    *) ;;
  esac
}
