# gitx doctor: dependencies, credentials, git wiring, SSH keys

DOC_GROUP=()
DOC_STATUS=()
DOC_NAME=()
DOC_DETAIL=()
DOC_HINT=()

# doc_add <group> <ok|warn|fail|info> <check> <detail> [hint]
doc_add() {
  DOC_GROUP+=("$1")
  DOC_STATUS+=("$2")
  DOC_NAME+=("$3")
  DOC_DETAIL+=("$4")
  DOC_HINT+=("${5:-}")
}

# First x.y[.z] in a command's version output (empty when absent).
doc__version() {
  local out
  out=$("$@" 2>/dev/null | head -n 1 || true)
  if [[ ${out} =~ ([0-9]+\.[0-9]+(\.[0-9]+)?) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

# doc__private <group> <check> <path>: a file or directory only we can read.
doc__private() {
  local mode
  if [[ ! -e $3 ]]; then
    return 0
  fi
  mode=$(util_file_mode "$3" || printf '700')
  if ((8#${mode} & 8#077)); then
    doc_add "$1" warn "$2" "$(util_tilde "$3") has mode ${mode}" "chmod go-rwx $(util_tilde "$3")"
  else
    doc_add "$1" ok "$2" "$(util_tilde "$3") (${mode})"
  fi
}

doc_core() {
  local v
  doc_add core ok "bash" "${BASH_VERSION}"
  v=$(doc__version git --version)
  if [[ -z ${v} ]]; then
    doc_add core fail "git" "not found" "install git 2.30 or newer"
  elif util_version_ge "${v}" 2.30; then
    doc_add core ok "git" "${v}"
  else
    doc_add core fail "git" "${v} is too old" "gitx needs git 2.30 or newer"
  fi
  for v in jq curl; do
    if util_has_cmd "${v}"; then
      doc_add core ok "${v}" "$(command -v "${v}")"
    else
      doc_add core fail "${v}" "not found" "install ${v}"
    fi
  done
  if cfg_validate; then
    doc_add core ok "configuration" "valid ($(util_count_lines "$(account_list)") accounts)"
  else
    doc_add core fail "configuration" "$(util_join_lines "$(printf '%s\n' "${CFG_ERRORS[@]}")")" \
      "fix it (gitx config edit), then: gitx config validate"
  fi
  # The config directory holds no secrets (tokens never go into config), and
  # Home Manager creates it 0755, so only the writable file is checked.
  doc__private core "config file" "${GITX_CFG_FILE}"
  doc__private core "state directory" "${GITX_STATE_DIR}"
  doc__private core "data directory" "${GITX_DATA_DIR}"
}

doc_providers() {
  local kinds="" name kind cli v gh_tokens=0
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    kind=$(account_provider "${name}" 2>/dev/null || true)
    if [[ -n ${kind} ]] && ! util_line_in "${kind}" "${kinds}"; then
      kinds+="${kind}"$'\n'
    fi
    if [[ $(account_credential "${name}" 2>/dev/null || true) == gh ]]; then
      gh_tokens=1
    fi
  done < <(account_list)
  if [[ -z ${kinds} ]]; then
    doc_add providers info "provider CLIs" "no accounts yet" "add one with: gitx account add <provider> <alias>"
    return 0
  fi
  while IFS= read -r kind; do
    [[ -n ${kind} ]] || continue
    cli=$(provider_cli "${kind}")
    if ! util_has_cmd "${cli}"; then
      case ${kind}:${gh_tokens} in
        github:1)
          doc_add providers fail "gh" "not found, but GitHub accounts take their token from gh" "install gh"
          ;;
        bitbucket:*)
          doc_add providers warn "${cli}" "not found" "needed for 'gitx bb' only; install Atlassian's twg CLI"
          ;;
        *)
          doc_add providers warn "${cli}" "not found; git works, but not 'gitx auth login/status' or 'gitx ${cli}' for $(provider_title "${kind}")" \
            "install ${cli}"
          ;;
      esac
      continue
    fi
    v=$(doc__version "${cli}" --version)
    if [[ ${cli} == gh ]] && [[ -n ${v} ]] && ! util_version_ge "${v}" 2.40; then
      doc_add providers fail "gh" "${v} has no multi-account support" "upgrade gh to 2.40 or newer"
    else
      doc_add providers ok "${cli}" "${v:-installed} ($(command -v "${cli}"))"
    fi
  done <<<"${kinds}"
}

doc_credentials() {
  local name backend need_keyring=0 token rc
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    backend=$(account_credential "${name}")
    if [[ ${backend} == keyring ]]; then
      need_keyring=1
    fi
    rc=0
    (secret_get "${name}" token >/dev/null 2>&1) || rc=$?
    if ((rc == 0)); then
      doc_add credentials ok "${name}" "token available (${backend}); check it online with: gitx auth status ${name}"
    elif [[ ${backend} == tokenfile ]]; then
      doc_add credentials fail "${name}" "$( (secret_tokenfile_check "$(cfg_get "account.${name}.tokenfile")" >/dev/null) 2>&1 | sed -e 's/^gitx: error: //' -e '/^  hint:/d' | head -n 1)" \
        "check the file your secret manager writes"
    else
      doc_add credentials warn "${name}" "no token in ${backend}" "log in with: gitx auth login ${name}"
    fi
  done < <(account_list)
  secret_keyring_kind
  if ((need_keyring)) && [[ ${REPLY} == none ]]; then
    doc_add credentials fail "keyring" "no OS keyring available" \
      "use tokenFile, or opt in to the file store: gitx.credentialStore = file"
  elif [[ ${REPLY} != none ]]; then
    doc_add credentials ok "keyring" "${REPLY}"
  fi
  if [[ -d ${GITX_DATA_DIR}/credentials ]]; then
    doc__private credentials "file store" "${GITX_DATA_DIR}/credentials"
  fi
}

# Store paths in mutable git or ssh config break after an upgrade and GC.
doc__store_paths() {
  local entry origin store=${NIX_STORE:-/nix/store} found="" line ssh_cfg="${HOME}/.ssh/config"
  store=${store%/}
  # --show-origin --null: "<origin>\0<key>\n<value>\0" per entry
  while IFS= read -r -d $'\036' origin && IFS= read -r -d $'\036' entry; do
    origin=${origin#file:}
    if [[ ${entry} == *"${store}/"* ]] && ! util_in_nix_store "${origin}" \
      && ! util_in_nix_store "$(util_resolve_file "${origin}" 2>/dev/null || true)"; then
      found+="${entry%%$'\t'*} = ${entry#*$'\t'} (in $(util_tilde "${origin}"))"$'\n'
    fi
  done < <(run_in_root git config --show-origin --null --list 2>/dev/null | tr '\0\n' '\036\t' || true)
  if [[ -f ${ssh_cfg} ]] && ! util_in_nix_store "$(util_resolve_file "${ssh_cfg}" 2>/dev/null || true)"; then
    while IFS= read -r line; do
      if [[ ${line} == *"${store}/"* && ${line} != [[:space:]]#* && ${line} != \#* ]]; then
        found+="${line#"${line%%[![:space:]]*}"} (in ~/.ssh/config)"$'\n'
      fi
    done <"${ssh_cfg}"
  fi
  if [[ -n ${found} ]]; then
    doc_add git warn "Nix store paths" "$(util_join_lines "${found}")" \
      "they break after an upgrade and garbage collection; use a profile path (e.g. ~/.nix-profile/bin/...)"
  else
    doc_add git ok "Nix store paths" "none in your git or ssh config"
  fi
}

doc_git() {
  local stage target url missing="" path_gitx gui installed runs=""
  run_tmpdir
  stage="${GITX_TMPDIR}/doctor-stage"
  gitcfg_generate "${stage}"
  if [[ ! -f "$(gitcfg_dir)/gitconfig" ]]; then
    doc_add git warn "managed config" "not set up: git does not ask gitx for credentials" "run: gitx git setup"
  elif gitcfg__differs "${stage}"; then
    doc_add git warn "managed config" "out of date" "run: gitx git setup"
  else
    doc_add git ok "managed config" "$(util_tilde "$(gitcfg_dir)/gitconfig") is up to date"
  fi
  gitcfg_installed_helper
  installed=${REPLY}
  if [[ -n ${installed} && ! -x ${installed} ]]; then
    doc_add git fail "gitx for git" "git runs $(util_tilde "${installed}"), which is gone, so it gets no credentials for gitx hosts" \
      "run: gitx git setup"
  fi
  target=$(gitcfg_global_file)
  gitcfg_file_mode "${target}"
  if gitcfg_is_included; then
    doc_add git ok "include" "git includes gitx's managed config"
  elif [[ -f "$(gitcfg_dir)/gitconfig" ]]; then
    if [[ ${REPLY} == nix ]]; then
      doc_add git fail "include" "$(util_tilde "${target}") is managed by Home Manager and does not include gitx's config" \
        "set programs.gitx.manageGit = true, or add: programs.git.includes = [ { path = \"$(gitcfg_include_path)\"; } ];"
    else
      doc_add git fail "include" "git does not include gitx's managed config" "run: gitx git setup"
    fi
  fi
  if [[ ${REPLY} == nix ]]; then
    doc_add git info "global git config" "$(util_tilde "${target}") is managed by Nix (Home Manager)"
  fi
  if gitcfg_is_included; then
    while IFS= read -r url; do
      [[ -n ${url} ]] || continue
      gitcfg__chain_for "${url}"
      if ((CRED_GITX == 0)); then
        missing+="${url}"$'\n'
      fi
    done < <(gitcfg_credential_urls)
    if [[ -n ${missing} ]]; then
      doc_add git fail "credential helper" "git does not ask gitx for $(util_join_lines "${missing}")" \
        "a later 'helper =' in your git config resets it; see: gitx git status"
    else
      doc_add git ok "credential helper" "git asks gitx first for every host that has an account"
    fi
  fi
  path_gitx=$(PATH=${GITX_USER_PATH:-${PATH}} command -v gitx 2>/dev/null || true)
  # what git runs: gitx by the full path in the managed config, else by name
  if [[ -n ${installed} && -x ${installed} ]]; then
    runs=${installed}
  fi
  if [[ -z ${path_gitx} && -n ${runs} ]]; then
    doc_add git warn "gitx on PATH" "not found: git runs $(util_tilde "${runs}") by its full path, but your shell does not find gitx" \
      "install gitx on your PATH (e.g. nix profile install, or a Home Manager package)"
  elif [[ -z ${path_gitx} ]]; then
    doc_add git fail "gitx on PATH" "not found: git cannot run 'gitx credential'" \
      "install gitx on your PATH (e.g. nix profile install, or a Home Manager package)"
  elif ! self_is_gitx "${path_gitx}"; then
    doc_add git fail "gitx on PATH" "$(util_tilde "${path_gitx}") is a different program (the GitX GUI's CLI?)" \
      "put this gitx earlier on PATH, or remove the other one (brew uninstall --cask gitx)"
  else
    doc_add git ok "gitx on PATH" "$(util_tilde "${path_gitx}")"
    if [[ -n ${runs} ]]; then
      doc_add git ok "gitx for apps" "git runs $(util_tilde "${runs}") by its full path, so GUI clients and tools with their own PATH (Homebrew) reach it"
    elif [[ $(uname -s) == Darwin ]] && util_has_cmd launchctl; then
      gui=$(launchctl getenv PATH 2>/dev/null || true)
      gui=${gui:-/usr/bin:/bin:/usr/sbin:/sbin}
      if ! PATH=${gui} command -v gitx >/dev/null 2>&1; then
        doc_add git warn "gitx for GUI apps" "apps started from the Dock or Finder use PATH ${gui}, without gitx" \
          "git clients that do not load your shell environment cannot run it; for all apps: sudo launchctl config user path \"$(self_stable_bin "${path_gitx}"):${gui}\" and log in again"
      else
        doc_add git ok "gitx for GUI apps" "reachable through the GUI PATH"
      fi
    fi
  fi
  doc__store_paths
  doc__aliases
}

# Each alias must run gitx, not another program, and be on PATH.
doc__aliases() {
  local name
  while IFS= read -r name; do
    [[ -n ${name} ]] || continue
    alias__state "${name}"
    case ${REPLY} in
      ok) doc_add git ok "alias ${name}" "$(util_tilde "$(command -v "${name}")")" ;;
      missing)
        doc_add git warn "alias ${name}" "not on PATH" "run: gitx alias sync"
        ;;
      *)
        doc_add git fail "alias ${name}" "runs another program: $(util_tilde "${REPLY#other:}")" \
          "remove one of them, or pick another name (gitx alias remove ${name})"
        ;;
    esac
  done < <(alias_names)
}

doc_ssh() {
  local name key abs mode any=0 shadow
  while IFS=$'\t' read -r name key; do
    [[ -n ${name} ]] || continue
    any=1
    abs=$(util_expand_home "${key}")
    if [[ ! -f ${abs} ]]; then
      doc_add ssh fail "${name}" "${key} does not exist" "create it with: gitx ssh keygen, or fix the path"
      continue
    fi
    mode=$(util_file_mode "${abs}" || printf '600')
    if ((8#${mode} & 8#077)); then
      doc_add ssh fail "${name}" "${key} has mode ${mode}; ssh refuses it" "chmod 600 ${key}"
    elif [[ ${name} == account\ * ]] && shadow=$(ssh_shadowing_keys "${name#account }") && [[ -n ${shadow} ]]; then
      doc_add ssh warn "${name}" "ssh offers $(util_join_lines "${shadow}") before ${key}: ssh-agent holds it and your ssh config gives it to the same host" \
        "$(ssh_shadowing_hint "${shadow}")"
    else
      doc_add ssh ok "${name}" "${key}"
    fi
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
  if ((any)) && ! util_has_cmd ssh; then
    doc_add ssh fail "ssh" "not found, but SSH keys are configured" "install OpenSSH"
  fi
}

doc_repo() {
  local rc=0
  if ! git_in_worktree; then
    return 0
  fi
  project_require_repo
  resolve_gather ""
  resolve_account cli || rc=$?
  if ((rc == 0)); then
    doc_add repository ok "account" "${RES_ALIAS} - ${RES_REASON}"
  else
    doc_add repository warn "account" "${RES_ERROR}" "${RES_HINT}"
  fi
  if project_identity_stale; then
    doc_add repository warn "identity" "the copy of identity '$(git config --local --get gitx.identity)' in .git/config is stale" \
      "refresh it with: gitx identity use $(git config --local --get gitx.identity)"
  fi
}

# gitx help doctor
help_doctor() {
  cat <<'EOF'
Usage: gitx doctor [--json] [--quiet]

Check that gitx can work here, offline: tools and versions (git, jq, curl,
gh 2.40+, glab, twg), the configuration and its file permissions, a token for
every account (online check: gitx auth status), the OS keyring, git's wiring
(managed config, include, credential helper order, the gitx on PATH and, on
macOS, for GUI apps), Nix store paths in your git or ssh config, SSH keys,
and the account that applies in the current repository.

--quiet prints only warnings and failures. Exits 1 when a check fails.
EOF
}

cmd_doctor() {
  local i n fails=0 warns=0 group="" mark
  cli_no_args "doctor" "$@"
  cfg_load
  doc_core
  if ((${#CFG_ERRORS[@]} == 0)); then
    doc_providers
    doc_credentials
    doc_git
    doc_ssh
    doc_repo
  fi
  n=${#DOC_STATUS[@]}
  for ((i = 0; i < n; i++)); do
    case ${DOC_STATUS[i]} in
      fail) fails=$((fails + 1)) ;;
      warn) warns=$((warns + 1)) ;;
      *) ;;
    esac
  done
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    for ((i = 0; i < n; i++)); do
      jq -cn --arg group "${DOC_GROUP[i]}" --arg status "${DOC_STATUS[i]}" --arg check "${DOC_NAME[i]}" \
        --arg detail "${DOC_DETAIL[i]}" --arg hint "${DOC_HINT[i]}" \
        '{group: $group, status: $status, check: $check, detail: $detail}
          + (if $hint == "" then {} else {hint: $hint} end)'
    done | jq -s --argjson fails "${fails}" --argjson warns "${warns}" \
      '{ok: ($fails == 0), failures: $fails, warnings: $warns, checks: .}'
  else
    for ((i = 0; i < n; i++)); do
      if [[ ${DOC_GROUP[i]} != "${group}" ]]; then
        group=${DOC_GROUP[i]}
        if ((i > 0)) && [[ ${OPT_QUIET} != 1 ]]; then
          printf '\n'
        fi
        if [[ ${OPT_QUIET} != 1 ]]; then
          printf '%s\n' "${group}"
        fi
      fi
      if [[ ${OPT_QUIET} == 1 && ${DOC_STATUS[i]} != fail && ${DOC_STATUS[i]} != warn ]]; then
        continue
      fi
      case ${DOC_STATUS[i]} in
        ok) mark="ok  " ;;
        warn) mark="WARN" ;;
        fail) mark="FAIL" ;;
        *) mark="info" ;;
      esac
      printf '  %s  %s: %s\n' "${mark}" "${DOC_NAME[i]}" "${DOC_DETAIL[i]}"
      if [[ -n ${DOC_HINT[i]} && ${DOC_STATUS[i]} != ok ]]; then
        printf '        -> %s\n' "${DOC_HINT[i]}"
      fi
    done
    if [[ ${OPT_QUIET} != 1 ]]; then
      printf '\n%s failure%s, %s warning%s\n' "${fails}" "$( ((fails == 1)) || printf s)" \
        "${warns}" "$( ((warns == 1)) || printf s)"
    fi
  fi
  if ((fails > 0)); then
    return "${EX_ERROR}"
  fi
}
