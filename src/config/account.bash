# account_ - accounts in the configuration

account_list() {
  cfg_subsections account
}

account_exists() {
  cfg_subsection_source account "$1"
}

# account_find <alias-or-id> -> REPLY=alias; returns 1 when unknown.
account_find() {
  local ref=$1 name id
  if account_exists "${ref}"; then
    REPLY=${ref}
    return 0
  fi
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    id=$(cfg_get "account.${name}.id" "${name}")
    if [[ ${id} == "${ref}" ]]; then
      REPLY=${name}
      return 0
    fi
  done < <(account_list)
  REPLY=""
  return 1
}

account_id() {
  cfg_get "account.$1.id" "$1"
}

account_provider() {
  local host
  host=$(cfg_get "account.$1.host") || return 1
  host_provider "${host}"
}

# Where the token for an account comes from: tokenfile|gh|keyring|file.
account_credential() {
  local alias=$1 cred provider
  cred=$(cfg_get "account.${alias}.credential" "")
  if [[ -n ${cred} ]]; then
    printf '%s\n' "${cred}"
    return 0
  fi
  if cfg_lookup "account.${alias}.tokenfile"; then
    printf 'tokenfile\n'
    return 0
  fi
  provider=$(account_provider "${alias}")
  if [[ ${provider} == github ]]; then
    printf 'gh\n'
    return 0
  fi
  cfg_get gitx.credentialstore keyring
}

# True if the account's host serves the given (git remote) hostname.
account_serves_host() {
  local alias=$1 hostname host
  hostname=$(util_lower "$2")
  host=$(cfg_get "account.${alias}.host" "")
  if [[ -z ${host} ]]; then
    return 1
  fi
  if [[ $(util_lower "${host}") == "${hostname}" ]]; then
    return 0
  fi
  util_line_in "${hostname}" "$(host_git_hostnames "${host}")"
}
