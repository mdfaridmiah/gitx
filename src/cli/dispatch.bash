# cli_dispatch - commands to functions

cli_dispatch() {
  local cmd=${CLI_ARGS[0]:-}
  local -a rest=()
  # short command names
  case ${cmd} in
    acc) cmd=account ;;
    *) ;;
  esac
  if ((${#CLI_ARGS[@]} > 1)); then
    rest=("${CLI_ARGS[@]:1}")
  fi
  if [[ ${CLI_HELP} == 1 ]]; then
    case ${cmd} in
      "" | help) cli_help "" ;;
      *) cli_help "${cmd}" ;;
    esac
    return 0
  fi
  if [[ ${GITX_PROG} != gitx ]] && cli__own_output "${cmd}" "${rest[0]:-}"; then
    # Started as an alias: show its name in what gitx prints. Only for
    # commands whose stdout is gitx's own (no passthrough, protocol,
    # completion script or interactive child program).
    cli__command "${cmd}" ${rest[@]+"${rest[@]}"} | out_prog
    return 0
  fi
  cli__command "${cmd}" ${rest[@]+"${rest[@]}"}
}

# True when a command's stdout is only gitx's own text.
cli__own_output() {
  case $1:${2:-} in
    gh:* | glab:* | bb:* | exec:* | credential:* | completion:* | ssh:command) return 1 ;;
    # shell code, and previews of the line gitx adds to a startup file
    use:* | git:use | shell:*) return 1 ;;
    account:add | auth:login | config:edit | ssh:keygen) return 1 ;;
    # previews of file content must show exactly what gets written
    git:setup) return 1 ;;
    *) return 0 ;;
  esac
}

cli__command() {
  local cmd=$1
  local -a rest=()
  shift
  if (($# > 0)); then
    rest=("$@")
  fi
  case ${cmd} in
    "") cli_help "" ;;
    help) cli_help "${rest[0]:-}" ;;
    version) cmd_version ;;
    config) cmd_config ${rest[@]+"${rest[@]}"} ;;
    account) cmd_account ${rest[@]+"${rest[@]}"} ;;
    auth) cmd_auth ${rest[@]+"${rest[@]}"} ;;
    host) cmd_host ${rest[@]+"${rest[@]}"} ;;
    provider) cmd_provider ${rest[@]+"${rest[@]}"} ;;
    gh | glab | bb)
      # `gitx gh use` is gitx's; `gitx gh -- use` (and everything else) is gh's
      if [[ ${rest[0]:-} == use ]]; then
        cmd_use "${cmd}" ${rest[@]+"${rest[@]:1}"}
      else
        if [[ ${rest[0]:-} == -- ]]; then
          rest=(${rest[@]+"${rest[@]:1}"})
        fi
        use__provider "${cmd}"
        cmd_passthrough "${REPLY}" ${rest[@]+"${rest[@]}"}
      fi
      ;;
    exec) cmd_exec ${rest[@]+"${rest[@]}"} ;;
    project) cmd_project ${rest[@]+"${rest[@]}"} ;;
    identity) cmd_identity ${rest[@]+"${rest[@]}"} ;;
    ssh) cmd_ssh ${rest[@]+"${rest[@]}"} ;;
    doctor) cmd_doctor ${rest[@]+"${rest[@]}"} ;;
    git) cmd_git ${rest[@]+"${rest[@]}"} ;;
    credential) cmd_credential ${rest[@]+"${rest[@]}"} ;;
    completion) cmd_completion ${rest[@]+"${rest[@]}"} ;;
    alias) cmd_alias ${rest[@]+"${rest[@]}"} ;;
    use) cmd_use "" ${rest[@]+"${rest[@]}"} ;;
    shell) cmd_shell ${rest[@]+"${rest[@]}"} ;;
    *) die "${EX_USAGE}" "unknown command '${cmd}'" "run: gitx help" ;;
  esac
}
