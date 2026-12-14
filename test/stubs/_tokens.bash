# Shared by the provider CLI stubs (sourced, not executed).
# Valid API tokens live in $STUB_STATE/tokens, one per line:
#   <token> <login> <id> <scopes-comma-separated> <expiry YYYY-MM-DD or ->
# shellcheck shell=bash

# stub_lookup <token> -> sets LOGIN ID SCOPES EXPIRES; returns 1 when unknown.
# shellcheck disable=SC2034 # the variables are the function's output
stub_lookup() {
  local tok login id scopes expires
  [[ -n $1 && -f ${STUB_STATE}/tokens ]] || return 1
  while read -r tok login id scopes expires; do
    if [[ ${tok} == "$1" ]]; then
      LOGIN=${login} ID=${id} SCOPES=${scopes} EXPIRES=${expires}
      return 0
    fi
  done <"${STUB_STATE}/tokens"
  return 1
}
