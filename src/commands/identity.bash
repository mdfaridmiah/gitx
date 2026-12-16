# gitx identity: commit identities

# gitx help identity
help_identity() {
  cat <<'EOF'
Usage: gitx identity <command>

Commands:
  add <name> --name <full name> --email <email> [--signing-key <key>]
      [--signing-format openpgp|ssh|x509]
                        Add a commit identity (asks for name and email in a terminal)
  list                  Identities and the accounts and rules that use them
  show <name>           Show one identity
  use <name>            Commit as this identity in the current repository
                        (writes user.* to .git/config; --project says so explicitly)
  use <name> --dir <dir>
                        ... in every repository under <dir> (sets or adds a
                        directory rule; takes effect through 'gitx git setup')
  use <name> -a <alias> Make it the account's identity; 'gitx project assign'
                        then applies it to repositories of that account
  remove <name>         Remove an identity no account or rule uses

gitx records what it writes to .git/config, so 'gitx project unassign' and a
later 'identity use' undo exactly that. If an identity changes, 'gitx project
show' points out repositories that still hold the old copy.
EOF
}

cmd_identity() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    add) cmd_identity_add "$@" ;;
    list | ls) cmd_identity_list "$@" ;;
    show) cmd_identity_show "$@" ;;
    use) cmd_identity_use "$@" ;;
    remove | rm) cmd_identity_remove "$@" ;;
    "" | help) cli_help identity ;;
    *) die "${EX_USAGE}" "unknown identity command '${sub}'" "run: gitx help identity" ;;
  esac
}

# Accounts and rules that use an identity, as "account X" / "rule Y" lines.
identity_users() {
  local name
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "account.${name}.identity" "") == "$1" ]]; then
      printf 'account %s\n' "${name}"
    fi
  done < <(account_list)
  while IFS= read -r name; do
    if [[ -n ${name} && $(cfg_get "rule.${name}.identity" "") == "$1" ]]; then
      printf 'rule %s\n' "${name}"
    fi
  done < <(cfg_subsections rule)
}

identity__require() {
  if ! cfg_subsection_source identity "$1"; then
    die "${EX_NOTFOUND}" "identity '$1' not found" "list identities with: gitx identity list"
  fi
}

cmd_identity_add() {
  local ident="" uname="" email="" skey="" sformat="" f
  while (($# > 0)); do
    case $1 in
      --name) cli_value "$1" $# "${2:-}" && uname=$2 && shift ;;
      --name=*) uname=${1#*=} ;;
      --email) cli_value "$1" $# "${2:-}" && email=$2 && shift ;;
      --email=*) email=${1#*=} ;;
      --signing-key) cli_value "$1" $# "${2:-}" && skey=$2 && shift ;;
      --signing-key=*) skey=${1#*=} ;;
      --signing-format) cli_value "$1" $# "${2:-}" && sformat=$2 && shift ;;
      --signing-format=*) sformat=${1#*=} ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for identity add" "run: gitx help identity" ;;
      *)
        if [[ -n ${ident} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        ident=$1
        ;;
    esac
    shift
  done
  if [[ -z ${ident} ]]; then
    die "${EX_USAGE}" "usage: gitx identity add <name> --name <full name> --email <email> [--signing-key <key>] [--signing-format openpgp|ssh|x509]"
  fi
  cfg_ready
  cfg_require_mutable
  if ! util_valid_name "${ident}"; then
    die "${EX_USAGE}" "invalid identity name '${ident}' (use letters, digits, . _ -)"
  fi
  if cfg_subsection_source identity "${ident}"; then
    die "${EX_USAGE}" "identity '${ident}' already exists" "change it with: gitx config edit"
  fi
  if [[ -z ${uname} || -z ${email} ]]; then
    if ! prompt_can; then
      die "${EX_USAGE}" "identity add needs --name and --email"
    fi
    if [[ -z ${uname} ]]; then
      prompt_text "Name for commits" uname "$(run_in_root git config --get user.name 2>/dev/null || true)"
    fi
    if [[ -z ${email} ]]; then
      prompt_text "Email for commits" email "$(run_in_root git config --get user.email 2>/dev/null || true)"
    fi
  fi
  for f in "${uname}" "${email}" "${skey}"; do
    if [[ ${f} == *$'\n'* ]]; then
      die "${EX_USAGE}" "identity values must be single lines"
    fi
  done
  cfg_set "identity.${ident}.name" "${uname}"
  cfg_set "identity.${ident}.email" "${email}"
  if [[ -n ${skey} ]]; then
    cfg_set "identity.${ident}.signingKey" "${skey}"
  fi
  if [[ -n ${sformat} ]]; then
    cfg_set "identity.${ident}.signingFormat" "${sformat}"
  fi
  cfg_load
  if ! cfg_validate; then
    git config --file "${GITX_CFG_FILE}" --remove-section "identity.${ident}" >/dev/null 2>&1 || true
    die "${EX_USAGE}" "invalid identity: $(util_join_lines "$(printf '%s\n' "${CFG_ERRORS[@]}")")"
  fi
  out_done "added identity '${ident}' (${uname} <${email}>); use it with: gitx identity use ${ident}" \
    "$(jq -cn --arg ident "${ident}" --arg name "${uname}" --arg email "${email}" \
      '{added: {identity: $ident, name: $name, email: $email}}')"
}

cmd_identity_list() {
  local ident src users used rows=$'IDENTITY\tNAME\tEMAIL\tSIGNING\tUSED BY\tSOURCE\n' json="[]" n=0 signing
  cli_no_args "identity list" "$@"
  cfg_ready
  if [[ ${OPT_QUIET} == 1 && ${OPT_JSON} != 1 ]]; then
    cfg_subsections identity
    return 0
  fi
  while IFS= read -r ident; do
    [[ -n ${ident} ]] || continue
    cfg_subsection_source identity "${ident}"
    src=${REPLY}
    users=$(identity_users "${ident}")
    signing=$(cfg_get "identity.${ident}.signingformat" "")
    if cfg_lookup "identity.${ident}.signingkey" && [[ -n ${REPLY} ]]; then
      signing=${signing:-openpgp}
    fi
    n=$((n + 1))
    rows+="${ident}"$'\t'"$(cfg_get "identity.${ident}.name" "")"$'\t'"$(cfg_get "identity.${ident}.email" "")"$'\t'
    used=$(util_join_lines "${users}")
    rows+="${signing:--}"$'\t'"${used:--}"$'\t'"${src}"$'\n'
    json=$(jq -c --arg ident "${ident}" --arg name "$(cfg_get "identity.${ident}.name" "")" \
      --arg email "$(cfg_get "identity.${ident}.email" "")" --arg signingKey "$(cfg_get "identity.${ident}.signingkey" "")" \
      --arg signingFormat "$(cfg_get "identity.${ident}.signingformat" "")" --arg source "${src}" \
      --argjson usedBy "$(printf '%s\n' "${users}" | jq -cRn '[inputs | select(. != "")]')" \
      'def n: if . == "" then null else . end;
       . + [{identity: $ident, name: $name, email: $email, signingKey: ($signingKey | n),
             signingFormat: ($signingFormat | n), usedBy: $usedBy, source: $source}]' <<<"${json}")
  done < <(cfg_subsections identity)
  if [[ ${OPT_JSON} == 1 ]]; then
    printf '%s\n' "${json}" | jq .
  elif ((n == 0)); then
    log_info "no identities yet (add one with: gitx identity add <name> --name <full name> --email <email>)"
  else
    printf '%s' "${rows}" | out_table
  fi
}

cmd_identity_show() {
  local ident=${1:-} src users
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx identity show <name>"
  fi
  cfg_ready
  identity__require "${ident}"
  src=${REPLY}
  users=$(identity_users "${ident}")
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg ident "${ident}" --arg name "$(cfg_get "identity.${ident}.name" "")" \
      --arg email "$(cfg_get "identity.${ident}.email" "")" --arg signingKey "$(cfg_get "identity.${ident}.signingkey" "")" \
      --arg signingFormat "$(cfg_get "identity.${ident}.signingformat" "")" --arg source "${src}" \
      --argjson usedBy "$(printf '%s\n' "${users}" | jq -cRn '[inputs | select(. != "")]')" \
      'def n: if . == "" then null else . end;
       {identity: $ident, name: $name, email: $email, signingKey: ($signingKey | n),
        signingFormat: ($signingFormat | n), usedBy: $usedBy, source: $source}'
    return 0
  fi
  {
    printf 'identity\t%s\n' "${ident}"
    printf 'name\t%s\n' "$(cfg_get "identity.${ident}.name" "")"
    printf 'email\t%s\n' "$(cfg_get "identity.${ident}.email" "")"
    if cfg_lookup "identity.${ident}.signingkey"; then
      printf 'signing key\t%s\n' "${REPLY}"
    fi
    if cfg_lookup "identity.${ident}.signingformat"; then
      printf 'signing format\t%s\n' "${REPLY}"
    fi
    users=$(util_join_lines "${users}")
    printf 'used by\t%s\n' "${users:--}"
    printf 'source\t%s\n' "${src}"
  } | out_table
}

# The rule whose path is exactly <dir> (any layer) -> REPLY; 1 if none.
identity__rule_for_dir() {
  local want=$1 name
  REPLY=""
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    if [[ $(util_normalize_path "$(util_expand_home "$(cfg_get "rule.${name}.path" "")")") == "${want}" ]]; then
      REPLY=${name}
      return 0
    fi
  done < <(cfg_subsections rule)
  return 1
}

cmd_identity_use() {
  local ident="" mode="" dir="" abs rule written alias
  while (($# > 0)); do
    case $1 in
      --project) mode=${mode:+conflict}project ;;
      --dir) cli_value "$1" $# "${2:-}" && dir=$2 && mode=${mode:+conflict}dir && shift ;;
      --dir=*) dir=${1#*=} && mode=${mode:+conflict}dir ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for identity use" "run: gitx help identity" ;;
      *)
        if [[ -n ${ident} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        ident=$1
        ;;
    esac
    shift
  done
  if [[ -n ${OPT_ACCOUNT} ]]; then
    mode=${mode:+conflict}account
  fi
  if [[ -z ${ident} ]]; then
    die "${EX_USAGE}" "usage: gitx identity use <name> [--project | --dir <dir> | -a <alias>]"
  fi
  if [[ ${mode} == conflict* ]]; then
    die "${EX_USAGE}" "choose one of --project, --dir and --account"
  fi
  cfg_ready
  identity__require "${ident}"
  if [[ -z ${mode} ]]; then
    if ! git_in_worktree; then
      die "${EX_USAGE}" "not inside a git working tree" \
        "use it for a directory (--dir <dir>) or an account (-a <alias>), or cd into a repository"
    fi
    mode=project
  fi
  case ${mode} in
    project)
      project_require_repo
      project_apply_identity "${ident}"
      out_done "$(util_tilde "${PROJ_TOP}") now commits as $(cfg_get "identity.${ident}.name") <$(cfg_get "identity.${ident}.email")> (identity '${ident}')" \
        "$(jq -cn --arg ident "${ident}" --arg path "${PROJ_TOP}" '{identity: $ident, project: $path}')"
      ;;
    account)
      cfg_require_mutable
      if ! account_find "${OPT_ACCOUNT}"; then
        die "${EX_NOTFOUND}" "account '${OPT_ACCOUNT}' not found" "list accounts with: gitx account list"
      fi
      alias=${REPLY}
      cmd__require_user_account "${alias}"
      cfg_set "account.${alias}.identity" "${ident}"
      gitcfg_refresh
      out_done "account '${alias}' now uses identity '${ident}'; repositories pick it up with: gitx project assign ${alias}" \
        "$(jq -cn --arg ident "${ident}" --arg account "${alias}" '{identity: $ident, account: $account}')"
      ;;
    dir)
      cfg_require_mutable
      abs=$(util_expand_home "${dir}")
      if [[ ${abs} != /* ]]; then
        abs="$(pwd -P)/${abs}"
      fi
      abs=$(util_normalize_path "${abs}")
      if identity__rule_for_dir "${abs}"; then
        rule=${REPLY}
        cfg_subsection_source rule "${rule}"
        if [[ ${REPLY} != user ]]; then
          die "${EX_CONFIG}" "the rule for $(util_tilde "${abs}") ('${rule}') is defined in your Nix configuration" \
            "set its identity in programs.gitx instead"
        fi
        cfg_set "rule.${rule}.identity" "${ident}"
        cfg_ready
        gitcfg_refresh
        written="rule '${rule}'"
      else
        cmd_project_rule_add "${abs}" --identity "${ident}" >/dev/null
        cfg_load
        identity__rule_for_dir "${abs}"
        written="new rule '${REPLY}'"
      fi
      if [[ ! -f "$(gitcfg_dir)/gitconfig" ]]; then
        log_warn "directory rules reach git once it is set up: run gitx git setup"
      fi
      out_done "repositories under $(util_tilde "${abs}") now commit as identity '${ident}' (${written})" \
        "$(jq -cn --arg ident "${ident}" --arg dir "${abs}" '{identity: $ident, dir: $dir}')"
      ;;
    *) ;;
  esac
}

cmd_identity_remove() {
  local ident=${1:-} users
  if (($# != 1)); then
    die "${EX_USAGE}" "usage: gitx identity remove <name>"
  fi
  cfg_ready
  cfg_require_mutable
  identity__require "${ident}"
  if [[ ${REPLY} != user ]]; then
    die "${EX_CONFIG}" "identity '${ident}' is defined in your Nix configuration" \
      "change it in programs.gitx and switch your Home Manager configuration"
  fi
  users=$(identity_users "${ident}")
  if [[ -n ${users} ]]; then
    die "${EX_USAGE}" "identity '${ident}' is used by: $(util_join_lines "${users}")" \
      "point them at another identity first (gitx identity use <name> -a <alias> or --dir <dir>)"
  fi
  git config --file "${GITX_CFG_FILE}" --remove-section "identity.${ident}"
  cfg_invalidate
  cfg_ready
  out_done "removed identity '${ident}'" "$(jq -cn --arg ident "${ident}" '{removed: {identity: $ident}}')"
}
