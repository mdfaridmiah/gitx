# gitx config: path, show, validate, edit

# gitx help config
help_config() {
  cat <<'EOF'
Usage: gitx config <command>

Commands:
  path       Show configuration, state and data locations
  show       Show all configuration entries and where they come from
  validate   Check the configuration and list every problem
  edit       Open the writable configuration in $VISUAL / $EDITOR
EOF
}

cmd_config() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    path) cmd_config_path "$@" ;;
    show) cmd_config_show "$@" ;;
    validate) cmd_config_validate "$@" ;;
    edit) cmd_config_edit "$@" ;;
    "" | help) cli_help config ;;
    *) die "${EX_USAGE}" "unknown config command '${sub}'" "run: gitx help config" ;;
  esac
}

cmd_config_path() {
  cli_no_args "config path" "$@"
  cfg_init_paths
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    jq -n --arg config "${GITX_CFG_FILE}" --arg declarative "${GITX_DECL_FILE}" \
      --arg state "${GITX_STATE_DIR}" --arg data "${GITX_DATA_DIR}" \
      '{config: $config, declarative: $declarative, state: $state, data: $data}'
    return 0
  fi
  if [[ ${OPT_QUIET} == 1 ]]; then
    printf '%s\n' "${GITX_CFG_FILE}"
    return 0
  fi
  printf '%s\n' "config       ${GITX_CFG_FILE}" "declarative  ${GITX_DECL_FILE}" \
    "state        ${GITX_STATE_DIR}" "data         ${GITX_DATA_DIR}"
}

cmd_config_show() {
  cli_no_args "config show" "$@"
  cfg_load
  local i n=${#CFG_KEYS[@]}
  if [[ ${OPT_JSON} == 1 ]]; then
    out_require_json
    for ((i = 0; i < n; i++)); do
      printf '%s\0%s\0%s\0' "${CFG_KEYS[i]}" "${CFG_VALS[i]}" "${CFG_SRCS[i]}"
    done | jq -sR 'split("\u0000") | .[:-1] as $f
      | [range(0; $f | length; 3) as $i | {key: $f[$i], value: $f[$i + 1], source: $f[$i + 2]}]
      | {entries: .}'
    return 0
  fi
  if ((n == 0)); then
    log_info "no configuration yet (${GITX_CFG_FILE})"
    return 0
  fi
  for ((i = 0; i < n; i++)); do
    printf '%s\t%s\t%s\n' "${CFG_KEYS[i]}" "${CFG_VALS[i]}" "(${CFG_SRCS[i]})"
  done | out_table
}

cmd_config_validate() {
  cli_no_args "config validate" "$@"
  cfg_load
  if cfg_validate; then
    if [[ ${OPT_JSON} == 1 ]]; then
      out_require_json
      jq -n '{valid: true}'
    elif [[ ${OPT_QUIET} != 1 ]]; then
      printf 'configuration is valid (%s accounts)\n' "$(util_count_lines "$(account_list)")"
    fi
    return 0
  fi
  local msg="invalid gitx configuration:" e
  for e in "${CFG_ERRORS[@]}"; do
    msg+=$'\n'"  - ${e}"
  done
  die "${EX_CONFIG}" "${msg}" "" "$(out_json_errors_extra)"
}

cmd_config_edit() {
  cli_no_args "config edit" "$@"
  cfg_load
  cfg_require_mutable
  cfg_ensure_file
  local editor=${VISUAL:-${EDITOR:-vi}}
  if [[ ${OPT_NO_INPUT} == 1 ]]; then
    die "${EX_USAGE}" "config edit is interactive and --no-input is set"
  fi
  # The editor command may carry arguments (e.g. "code --wait"): split on
  # whitespace deliberately, without eval.
  local -a editor_cmd
  read -r -a editor_cmd <<<"${editor}"
  "${editor_cmd[@]}" "${GITX_CFG_FILE}"
  cfg_invalidate
  cfg_load
  if ! cfg_validate; then
    local e
    log_warn "the configuration has problems:"
    for e in "${CFG_ERRORS[@]}"; do
      log_warn "  ${e}"
    done
    return "${EX_CONFIG}"
  fi
  gitcfg_refresh
}
