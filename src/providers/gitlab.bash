# provider_gitlab_ - GitLab (and self-managed GitLab), through glab

provider_gitlab_whoami() {
  local alias=$1 token=$2 host fields
  provider__reset
  run_require glab "GitLab accounts use the GitLab CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  GITLAB_TOKEN=${token} GITLAB_HOST=${host} run_capture run_in_root glab api user
  if ((RUN_RC != 0)); then
    provider__failed
    return $?
  fi
  fields=$(jq -r '[.username // "", (.id // "" | tostring)] | @tsv' <<<"${RUN_OUT}" 2>/dev/null || true)
  PV_LOGIN=${fields%%$'\t'*}
  PV_USERID=${fields#*$'\t'}
  if [[ -z ${PV_LOGIN} ]]; then
    PV_ERROR="unexpected response from glab api user"
    return "${EX_NETWORK}"
  fi
  # Scopes and expiry exist for personal access tokens only; ignore failures.
  GITLAB_TOKEN=${token} GITLAB_HOST=${host} run_capture run_in_root glab api personal_access_tokens/self
  if ((RUN_RC == 0)); then
    PV_SCOPES=$(jq -r '.scopes // [] | join(", ")' <<<"${RUN_OUT}" 2>/dev/null || true)
    PV_EXPIRES=$(jq -r '.expires_at // empty' <<<"${RUN_OUT}" 2>/dev/null || true)
  fi
}

provider_gitlab_git_username() {
  cfg_get "account.$1.login" "oauth2"
}

provider_gitlab_exec() {
  local alias=$1 token=$2 host
  shift 2
  run_require glab "GitLab accounts use the GitLab CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  run_cleanup
  GITLAB_TOKEN=${token} GITLAB_HOST=${host} exec glab "$@"
}

provider_gitlab_ssh_key_add() {
  local alias=$1 token=$2 host
  run_require glab "GitLab accounts use the GitLab CLI"
  host=$(host_authority "$(cfg_get "account.${alias}.host")")
  GITLAB_TOKEN=${token} GITLAB_HOST=${host} run_capture run_in_root glab ssh-key add "$3" --title "$4"
  if ((RUN_RC != 0)); then
    PV_ERROR=$(log_scrub "${RUN_ERR:-glab ssh-key add failed}")
    PV_ERROR=${PV_ERROR%%$'\n'*}
    return "${EX_AUTH}"
  fi
}
