# gitx provider: what each provider supports

# gitx help provider
help_provider() {
  cat <<'EOF'
Usage: gitx provider <command>

Commands:
  list            Supported providers, their CLI and how you log in
  show <provider> Details and capabilities of one provider
EOF
}

cmd_provider() {
  local sub=${1:-}
  if (($# > 0)); then
    shift
  fi
  case ${sub} in
    list | ls) cmd_provider_list "$@" ;;
    show) cmd_provider_show "$@" ;;
    "" | help) cli_help provider ;;
    *) die "${EX_USAGE}" "unknown provider command '${sub}'" "run: gitx help provider" ;;
  esac
}

cmd_provider_list() {
  local p rows json="[]" cli installed
  cli_no_args "provider list" "$@"
  rows=$'PROVIDER\tCLI\tINSTALLED\tDEFAULT HOST\tLOGIN\n'
  for p in ${GITX_PROVIDERS}; do
    cli=$(provider_cli "${p}")
    installed=no
    if util_has_cmd "${cli}"; then
      installed=yes
    fi
    rows+="${p}"$'\t'"${cli}"$'\t'"${installed}"$'\t'"$(provider_default_host "${p}")"$'\t'"$(provider__auth_methods "${p}")"$'\n'
    json=$(jq -c --arg p "${p}" --arg title "$(provider_title "${p}")" --arg cli "${cli}" \
      --argjson installed "$([[ ${installed} == yes ]] && echo true || echo false)" \
      --arg host "$(provider_default_host "${p}")" --arg auth "$(provider__auth_methods "${p}")" \
      --arg caps "$(provider__capabilities "${p}")" \
      '. + [{provider: $p, title: $title, cli: $cli, cliInstalled: $installed, defaultHost: $host,
             login: $auth, capabilities: ($caps | split(", "))}]' <<<"${json}")
  done
  if [[ ${OPT_JSON} == 1 ]]; then
    jq . <<<"${json}"
  else
    printf '%s' "${rows}" | out_table
  fi
}

cmd_provider_show() {
  local p=${1:-} cli
  if (($# != 1)) || [[ ${GITX_PROVIDERS} != *" ${p} "* ]]; then
    die "${EX_USAGE}" "usage: gitx provider show <github|gitlab|bitbucket>"
  fi
  cli=$(provider_cli "${p}")
  if [[ ${OPT_JSON} == 1 ]]; then
    jq -n --arg p "${p}" --arg title "$(provider_title "${p}")" --arg cli "${cli}" \
      --arg host "$(provider_default_host "${p}")" --arg auth "$(provider__auth_methods "${p}")" \
      --arg caps "$(provider__capabilities "${p}")" \
      '{provider: $p, title: $title, cli: $cli, defaultHost: $host, login: $auth, capabilities: ($caps | split(", "))}'
    return 0
  fi
  {
    printf 'provider\t%s (%s)\n' "${p}" "$(provider_title "${p}")"
    printf 'CLI\t%s (%s)\n' "${cli}" "$(util_has_cmd "${cli}" && echo installed || echo 'not installed')"
    printf 'default host\t%s\n' "$(provider_default_host "${p}")"
    printf 'login\t%s\n' "$(provider__auth_methods "${p}")"
    printf 'capabilities\t%s\n' "$(provider__capabilities "${p}")"
  } | out_table
}
