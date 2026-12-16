# gitx git: setup, status, rollback of git's wiring

# gitx help git (credential)
help_git() {
  cat <<'EOF'
Usage: gitx git <command>

Commands:
  setup [--dry-run]     Write gitx's managed git config and include it from your
                        global git config: one marked block, appended after a
                        preview, your confirmation and a backup
  setup --files-only    Only (re)write gitx's own generated files; never the
                        user's git config (Home Manager's manageGit uses this)
  status                What is wired: the include, the credential helpers git
                        asks for each host with accounts, and the directory rules
  rollback [--dry-run]  Remove the include block and gitx's managed git config
  use [<alias> | --off] This terminal's account for git: HTTPS, SSH and commits
                        (see 'gitx help use')

For every host that has an account in gitx, git asks 'gitx credential' for HTTPS
credentials. gitx answers with the account that applies to the repository
(see 'gitx account current'), or with nothing when it cannot be sure.

Your other credential helpers (osxkeychain, Git Credential Manager, ...) keep
working: gitx runs them itself when it has no answer, and never lets them
store a token that gitx provided. gitx.helperFallback chooses when they are
asked: after (default), before gitx, or off.

Directory rules with an identity or SSH key become conditional includes
(includeIf "gitdir:..."), so commits and SSH pushes under that directory use
them without any per-repository setup.
EOF
}

cmd_git() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    setup) cmd_git_setup "$@" ;;
    status) cmd_git_status "$@" ;;
    use) cmd_use git "$@" ;;
    rollback) cmd_git_rollback "$@" ;;
    "" | help) cli_help git ;;
    *) die "${EX_USAGE}" "unknown git command '${sub}'" "run: gitx help git" ;;
  esac
}

# Ask once how gitx should use the user's other helpers (gitx.helperFallback).
cmd__ask_fallback() {
  local helpers=$1 choice=""
  printf '\nYour other credential helpers (%s) keep working for these hosts.\n' "${helpers}" >/dev/tty
  printf 'When should gitx ask them?\n' >/dev/tty
  printf '  1) only when gitx has no account for the request (recommended)\n' >/dev/tty
  printf '  2) first, before gitx\n' >/dev/tty
  printf '  3) never\n' >/dev/tty
  prompt_text "Choice" choice 1
  case ${choice} in
    1) cfg_set gitx.helperFallback after ;;
    2) cfg_set gitx.helperFallback before ;;
    3) cfg_set gitx.helperFallback off ;;
    *) die "${EX_USAGE}" "please answer 1, 2 or 3" ;;
  esac
}

cmd_git_setup() {
  local dry=0 files_only=0 stage target file_mode include_ok=0 changed=0 url h helpers="" fallback
  while (($# > 0)); do
    case $1 in
      --dry-run | -n) dry=1 ;;
      --files-only) files_only=1 ;;
      *) die "${EX_USAGE}" "unexpected argument '$1'" "usage: gitx git setup [--dry-run] [--files-only]" ;;
    esac
    shift
  done
  cfg_ready
  if ((files_only)); then
    # Only gitx's own generated files: never the user's git config, never a
    # prompt, allowed with mutable = false (Home Manager activation runs this).
    run_tmpdir
    stage="${GITX_TMPDIR}/git-stage"
    gitcfg_generate "${stage}"
    if gitcfg__differs "${stage}"; then
      if ((dry)); then
        out_done "would update $(util_tilde "$(gitcfg_dir)/gitconfig")" '{"changed": true, "dryRun": true}'
        return 0
      fi
      gitcfg__install "${stage}"
      out_done "updated $(util_tilde "$(gitcfg_dir)/gitconfig")" '{"changed": true}'
    else
      out_done "$(util_tilde "$(gitcfg_dir)/gitconfig") is up to date" '{"changed": false}'
    fi
    return 0
  fi
  if ! cfg_is_mutable; then
    die "${EX_CONFIG}" "gitx configuration is read-only (gitx.mutable = false)" \
      "wire git from Nix instead: programs.gitx.manageGit = true"
  fi
  run_tmpdir
  stage="${GITX_TMPDIR}/git-stage"
  gitcfg_generate "${stage}"
  if gitcfg__differs "${stage}"; then
    changed=1
  fi
  target=$(gitcfg_global_file)
  gitcfg_file_mode "${target}"
  file_mode=${REPLY}
  if gitcfg__include_listed; then
    include_ok=1
  fi
  fallback=$(cfg_get gitx.helperfallback after)
  while IFS= read -r url; do
    [[ -n ${url} ]] || continue
    gitcfg__chain_for "${url}"
    for h in ${CRED_OTHERS[@]+"${CRED_OTHERS[@]}"}; do
      if ! util_line_in "${h}" "${helpers}"; then
        helpers+="${h}"$'\n'
      fi
    done
  done < <(gitcfg_credential_urls)
  helpers=$(util_join_lines "${helpers}")

  if [[ ${OPT_QUIET} != 1 && ${OPT_JSON} != 1 ]]; then
    if ((changed)); then
      printf '%s %s:\n' "$( ((dry)) && printf 'Would write' || printf 'Writing')" \
        "$(util_tilde "$(gitcfg_dir)/gitconfig")"
      out_indent "${stage}/gitconfig"
    else
      printf '%s is up to date.\n' "$(util_tilde "$(gitcfg_dir)/gitconfig")"
    fi
    if [[ -z $(gitcfg_credential_urls) ]]; then
      out_prog_text "No accounts yet, so no credential helper entries. Add one with: gitx account add"
      printf '%s\n' "${REPLY}"
    fi
    if ((include_ok)); then
      printf 'Your git config already includes it.\n'
    elif [[ ${file_mode} == writable ]]; then
      gitcfg__block
      printf '\n%s this block to %s (after a backup):\n' \
        "$( ((dry)) && printf 'Would append' || printf 'Appending')" "$(util_tilde "${target}")"
      printf '    %s\n' "${GITCFG_MARKER}" "[include]" "$(printf '\tpath = "%s"' "$(gitcfg_include_path)")"
    fi
    if [[ -n ${helpers} ]]; then
      printf '\nExisting credential helpers stay in use for gitx hosts: %s (gitx.helperFallback = %s).\n' \
        "${helpers}" "${fallback}"
    fi
  fi
  if ((dry)); then
    return 0
  fi

  if ((include_ok == 0)) && [[ ${file_mode} == writable ]]; then
    confirm_or_die "Add the include block to $(util_tilde "${target}")?"
  fi
  if [[ -n ${helpers} ]] && ! cfg_lookup gitx.helperfallback && [[ ${OPT_YES} != 1 ]] && prompt_can; then
    cmd__ask_fallback "${helpers}"
  fi
  if ((changed)); then
    gitcfg__install "${stage}"
  fi
  if ((include_ok == 0)); then
    case ${file_mode} in
      writable) gitcfg__add_include "${target}" ;;
      nix)
        log_warn "$(util_tilde "${target}") is managed by Nix (Home Manager); gitx does not edit it"
        printf '\nWire git from your Home Manager configuration, then switch:\n'
        printf '    programs.gitx.manageGit = true;    # with the gitx module, or:\n'
        printf '    programs.git.includes = [ { path = "%s"; } ];\n' "$(gitcfg_include_path)"
        return 0
        ;;
      *)
        die "${EX_ERROR}" "$(util_tilde "${target}") is not writable" \
          "add this to your git config yourself: [include] path = \"$(gitcfg_include_path)\""
        ;;
    esac
  fi
  self_helper_path
  if [[ -z ${REPLY} ]] && ! PATH=${GITX_USER_PATH:-${PATH}} util_has_cmd gitx; then
    log_warn "'gitx' is not on PATH, so git cannot run 'gitx credential'; install gitx on PATH (see: gitx doctor)"
  fi
  out_done "git is set up: credentials for gitx hosts come from gitx (check with: gitx git status)" \
    "$(jq -cn --arg file "$(gitcfg_dir)/gitconfig" --arg target "${target}" '{setup: {managed: $file, includedFrom: $target}}')"
}

cmd_git_status() {
  local stage state target="" managed uptodate included path_gitx url rows="" name rpath ident key json_hosts="[]" json_rules="[]"
  cli_no_args "git status" "$@"
  cfg_ready
  run_tmpdir
  managed="$(gitcfg_dir)/gitconfig"
  stage="${GITX_TMPDIR}/git-stage"
  gitcfg_generate "${stage}"
  if [[ ! -f ${managed} ]]; then
    uptodate="not generated"
  elif gitcfg__differs "${stage}"; then
    uptodate="out of date"
  else
    uptodate="up to date"
  fi
  state=$(gitcfg__state_file)
  target=$(git config --file "${state}" --get setup.file 2>/dev/null || true)
  if gitcfg_is_included; then
    if [[ -n ${target} ]] && gitcfg__file_includes "${target}"; then
      included="yes, from $(util_tilde "${target}") (added by gitx git setup)"
    else
      included="yes (added outside gitx, e.g. by Home Manager)"
    fi
  else
    included="no"
  fi
  path_gitx=$(command -v gitx 2>/dev/null || true)

  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    while IFS= read -r url; do
      [[ -n ${url} ]] || continue
      gitcfg__chain_for "${url}"
      json_hosts=$(jq -c --arg url "${url}" --argjson gitx "${CRED_GITX}" \
        --argjson git "$(printf '%s\n' ${CRED_ACTUAL[@]+"${CRED_ACTUAL[@]}"} | jq -cRn '[inputs | select(. != "")]')" \
        --argjson fallback "$(printf '%s\n' ${CRED_FALLBACK[@]+"${CRED_FALLBACK[@]}"} | jq -cRn '[inputs | select(. != "")]')" \
        '. + [{url: $url, gitx: ($gitx == 1), gitHelpers: $git, fallback: $fallback}]' <<<"${json_hosts}")
    done < <(gitcfg_credential_urls)
    while IFS= read -r name; do
      [[ -n ${name} ]] || continue
      json_rules=$(jq -c --arg name "${name}" --arg path "$(cfg_get "rule.${name}.path" "")" \
        --arg identity "$(cfg_get "rule.${name}.identity" "")" --arg sshKey "$(cfg_get "rule.${name}.sshkey" "")" \
        --arg account "$(cfg_get "rule.${name}.account" "")" \
        '. + [{name: $name, path: $path, account: $account, identity: $identity, sshKey: $sshKey}]' <<<"${json_rules}")
    done < <(cfg_subsections rule)
    jq -n --arg managed "${managed}" --arg state "${uptodate}" --argjson included "$(gitcfg_is_included && echo true || echo false)" \
      --arg includedFrom "${target}" --arg fallback "$(cfg_get gitx.helperfallback after)" --arg gitx "${path_gitx}" \
      --argjson hosts "${json_hosts}" --argjson rules "${json_rules}" \
      '{managedConfig: $managed, managedState: $state, included: $included,
        includedFrom: (if $includedFrom == "" then null else $includedFrom end),
        helperFallback: $fallback, gitxOnPath: (if $gitx == "" then null else $gitx end),
        hosts: $hosts, rules: $rules}'
    return 0
  fi

  {
    printf 'managed config\t%s (%s)\n' "$(util_tilde "${managed}")" "${uptodate}"
    printf 'included\t%s\n' "${included}"
    printf 'helper fallback\t%s\n' "$(cfg_get gitx.helperfallback after)"
    printf 'gitx on PATH\t%s\n' "${path_gitx:-not found (git cannot run gitx credential)}"
  } | out_table
  rows=$'HOST\tGIT ASKS\tGITX FALLS BACK TO\n'
  while IFS= read -r url; do
    [[ -n ${url} ]] || continue
    gitcfg__chain_for "${url}"
    key=""
    if ((CRED_GITX)); then
      key="gitx"
    fi
    if ((${#CRED_ACTUAL[@]} > 0)); then
      key+="${key:+, }$(util_join_lines "$(printf '%s\n' "${CRED_ACTUAL[@]}")")"
    fi
    rows+="${url}"$'\t'"${key:--}"$'\t'
    if ((${#CRED_FALLBACK[@]} > 0)); then
      rows+="$(util_join_lines "$(printf '%s\n' "${CRED_FALLBACK[@]}")")"$'\n'
    else
      rows+=$'-\n'
    fi
  done < <(gitcfg_credential_urls)
  if [[ ${rows} == *$'\n'*$'\n'* ]]; then
    printf '\n'
    printf '%s' "${rows}" | out_table
  fi
  rows=$'RULE\tPATH\tACCOUNT\tIDENTITY\tSSH KEY\n'
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    rpath=$(cfg_get "rule.${name}.path" "")
    ident=$(cfg_get "rule.${name}.identity" "-")
    rows+="${name}"$'\t'"${rpath}"$'\t'"$(cfg_get "rule.${name}.account" "-")"$'\t'"${ident}"$'\t'"$(cfg_get "rule.${name}.sshkey" "-")"$'\n'
  done < <(cfg_subsections rule)
  if [[ ${rows} == *$'\n'*$'\n'* ]]; then
    printf '\n'
    printf '%s' "${rows}" | out_table
  fi
  if [[ ${uptodate} != "up to date" || ${included} == no ]]; then
    printf '\nRun gitx git setup to finish wiring git.\n'
  fi
}

cmd_git_rollback() {
  local dry state target managed have_files=0
  cli_dry_run "git rollback" "$@"
  dry=${REPLY}
  cfg_load
  state=$(gitcfg__state_file)
  target=$(git config --file "${state}" --get setup.file 2>/dev/null || true)
  managed=$(gitcfg_dir)
  if [[ -d ${managed} ]]; then
    have_files=1
  fi
  if [[ -z ${target} && ${have_files} == 0 ]]; then
    out_done "nothing to roll back: gitx git setup has not been run" '{"rolledBack": false}'
    return 0
  fi
  if ((dry)); then
    if [[ ${OPT_JSON} == 1 ]]; then
      jq -cn --arg target "${target}" --arg managed "${managed}" --argjson files "${have_files}" \
        '{dryRun: true, removeIncludeFrom: (if $target == "" then null else $target end),
          delete: (if $files == 1 then $managed else null end)}'
      return 0
    fi
    if [[ -n ${target} ]]; then
      printf 'Would remove the gitx include block from %s\n' "$(util_tilde "${target}")"
    fi
    if ((have_files)); then
      printf 'Would delete %s\n' "$(util_tilde "${managed}")"
    fi
    return 0
  fi
  confirm_or_die "Remove gitx's git wiring (the include block and $(util_tilde "${managed}"))?"
  if [[ -n ${target} ]]; then
    gitcfg__remove_include
  fi
  if ((have_files)); then
    rm -rf -- "${managed}"
    log_info "deleted $(util_tilde "${managed}")"
  fi
  rm -f -- "${state}"
  if gitcfg__include_listed; then
    log_info "your git config still includes $(gitcfg_include_path) from elsewhere (e.g. Home Manager); remove that line too"
  fi
  out_done "rolled back gitx's git wiring" '{"rolledBack": true}'
}
