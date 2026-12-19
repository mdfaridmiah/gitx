# gitx completion: bash and zsh

# gitx help completion
help_completion() {
  cat <<'EOF'
Usage: gitx completion <bash|zsh>

  bash:  eval "$(gitx completion bash)"   (in ~/.bashrc; works with bash 3.2)
  zsh:   eval "$(gitx completion zsh)"    (in ~/.zshrc, or save it as _gitx in $fpath)

The script completes gitx and its aliases (gitx alias list); --name <name>
adds more names.
EOF
}

# gitx completion <bash|zsh> [--name <name>]...: the script registers gitx,
# the configured aliases, the name gitx was started as, and every --name.
cmd_completion() {
  local shell="" names=$'gitx\n' name
  while (($# > 0)); do
    case $1 in
      --name) cli_value "$1" $# "${2:-}" && names+="$2"$'\n' && shift ;;
      --name=*) names+="${1#*=}"$'\n' ;;
      -*) die "${EX_USAGE}" "unknown flag '$1' for completion" ;;
      *)
        if [[ -n ${shell} ]]; then
          die "${EX_USAGE}" "unexpected argument '$1'"
        fi
        shell=$1
        ;;
    esac
    shift
  done
  names+="${GITX_PROG}"$'\n'
  # aliases from the configuration (a broken configuration only drops them)
  names+="$( (cfg_load && alias_names) 2>/dev/null || true)"$'\n'
  REPLY=""
  while IFS= read -r name; do
    if [[ -n ${name} ]] && util_valid_name "${name}" && [[ " ${REPLY} " != *" ${name} "* ]]; then
      REPLY+="${REPLY:+ }${name}"
    fi
  done <<<"${names}"
  case ${shell} in
    bash) completion_bash "${REPLY}" ;;
    zsh) completion_zsh "${REPLY}" ;;
    "") die "${EX_USAGE}" "usage: gitx completion <bash|zsh> [--name <name>]..." ;;
    *) die "${EX_UNSUPPORTED}" "no completion for shell '${shell}' (supported: bash, zsh)" ;;
  esac
}

completion_bash() {
  cat <<'EOF'
# bash completion for gitx                                  -*- shell-script -*-
_gitx() {
  local cur prev cmd="" i
  cur=${COMP_WORDS[COMP_CWORD]}
  prev=${COMP_WORDS[COMP_CWORD-1]}
  case $prev in
    -a | --account)
      COMPREPLY=($(compgen -W "$(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      return
      ;;
  esac
  for ((i = 1; i < COMP_CWORD; i++)); do
    case ${COMP_WORDS[i]} in
      -a | --account) ((i++)) ;;
      -*) ;;
      *) cmd=${COMP_WORDS[i]}; break ;;
    esac
  done
  if [[ $cur == -* ]]; then
    COMPREPLY=($(compgen -W "--account --json --quiet --verbose --debug --no-input --yes --no-color --help --dry-run" -- "$cur"))
    return
  fi
  case $cmd in
    "") COMPREPLY=($(compgen -W "account auth host provider project identity ssh gh glab bb exec git config doctor use shell alias completion help version" -- "$cur")) ;;
    use) [[ $prev == use ]] && COMPREPLY=($(compgen -W "--off" -- "$cur")) ;;
    gh | glab | bb)
      if [[ $prev == "$cmd" ]]; then
        COMPREPLY=($(compgen -W "use" -- "$cur"))
      elif [[ $prev == use && ${COMP_WORDS[COMP_CWORD-2]} == "$cmd" ]]; then
        COMPREPLY=($(compgen -W "--off $(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    shell)
      if [[ $prev == shell ]]; then
        COMPREPLY=($(compgen -W "init setup rollback" -- "$cur"))
      elif [[ " init setup " == *" $prev "* ]]; then
        COMPREPLY=($(compgen -W "zsh bash" -- "$cur"))
      fi
      ;;
    account | acc)
      if [[ $prev == "$cmd" ]]; then
        COMPREPLY=($(compgen -W "add list show current use rename remove" -- "$cur"))
      elif [[ " show use rename remove " == *" $prev "* ]]; then
        COMPREPLY=($(compgen -W "$(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    auth)
      if [[ $prev == auth ]]; then
        COMPREPLY=($(compgen -W "login logout status import" -- "$cur"))
      elif [[ " login logout status " == *" $prev "* ]]; then
        COMPREPLY=($(compgen -W "$(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    host) [[ $prev == host ]] && COMPREPLY=($(compgen -W "add list show remove" -- "$cur")) ;;
    provider) [[ $prev == provider ]] && COMPREPLY=($(compgen -W "list show" -- "$cur")) ;;
    project)
      if [[ $prev == project ]]; then
        COMPREPLY=($(compgen -W "show detect assign unassign list rule" -- "$cur"))
      elif [[ $prev == rule ]]; then
        COMPREPLY=($(compgen -W "add list remove" -- "$cur"))
      elif [[ $prev == assign || $prev == --account ]]; then
        COMPREPLY=($(compgen -W "$(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    identity)
      if [[ $prev == identity ]]; then
        COMPREPLY=($(compgen -W "add list show use remove" -- "$cur"))
      elif [[ " show use remove " == *" $prev "* || $prev == --identity ]]; then
        COMPREPLY=($(compgen -W "$(gitx identity list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    ssh)
      if [[ $prev == ssh ]]; then
        COMPREPLY=($(compgen -W "keygen key list test" -- "$cur"))
      elif [[ " keygen key test " == *" $prev "* ]]; then
        COMPREPLY=($(compgen -W "$(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    git)
      if [[ $prev == git ]]; then
        COMPREPLY=($(compgen -W "setup status rollback use" -- "$cur"))
      elif [[ $prev == use ]]; then
        COMPREPLY=($(compgen -W "--off $(gitx account list --quiet 2>/dev/null)" -- "$cur"))
      fi
      ;;
    alias) [[ $prev == alias ]] && COMPREPLY=($(compgen -W "add list remove sync" -- "$cur")) ;;
    config) [[ $prev == config ]] && COMPREPLY=($(compgen -W "path show validate edit" -- "$cur")) ;;
    completion) [[ $prev == completion ]] && COMPREPLY=($(compgen -W "bash zsh" -- "$cur")) ;;
    help) COMPREPLY=($(compgen -W "account auth host provider project identity ssh gh exec git config doctor use shell alias completion version" -- "$cur")) ;;
  esac
}
EOF
  printf 'complete -F _gitx %s\n' "$1"
}

completion_zsh() {
  printf '#compdef %s\n' "$1"
  cat <<'EOF'
# zsh completion for gitx

_gitx_accounts() {
  local -a accounts
  accounts=(${(f)"$(gitx account list --quiet 2>/dev/null)"})
  _describe -t accounts 'account' accounts
}

_gitx() {
  local curcontext=$curcontext state line
  local -a commands
  commands=(
    'account:add, list and switch accounts; which one applies here'
    'auth:log in and out, check tokens'
    'host:self-hosted instances'
    'provider:supported providers and their CLIs'
    'project:which account a repository uses; directory rules'
    'identity:commit identities per repository, directory or account'
    'ssh:SSH keys per account (create, adopt, list, test)'
    'gh:run gh as the right account'
    'glab:run glab as the right account'
    'bb:run twg bitbucket as the right account'
    'exec:run any command with the right account credentials'
    'git:wire git to gitx (credential helper, per-directory identity)'
    'config:inspect, validate and edit configuration'
    'doctor:check dependencies, credentials, git wiring and SSH keys'
    'use:what this terminal uses (set one per source: gitx gh use)'
    'shell:shell integration for gitx use'
    'alias:extra command names for gitx, e.g. gx'
    'completion:print shell completion script'
    'help:show help for a command'
    'version:show version'
  )
  _arguments -C \
    '(-a --account)'{-a,--account}'[use this account]:account:_gitx_accounts' \
    '--json[machine-readable JSON output]' \
    '(-q --quiet)'{-q,--quiet}'[minimal output]' \
    '(-v --verbose)'{-v,--verbose}'[explain decisions]' \
    '--debug[debug logging, secrets redacted]' \
    '--no-input[never prompt]' \
    '(-y --yes)'{-y,--yes}'[answer yes to confirmations]' \
    '--no-color[disable color]' \
    '(-h --help)'{-h,--help}'[show help]' \
    '1: :->command' \
    '*:: :->args'
  case $state in
    command) _describe -t commands 'gitx command' commands ;;
    args)
      case $line[1] in
        account | acc)
          if (( CURRENT == 2 )); then
            _values 'account command' add list show current use rename remove
          elif [[ $line[2] == (show|use|rename|remove) ]]; then
            _gitx_accounts
          fi
          ;;
        auth)
          if (( CURRENT == 2 )); then
            _values 'auth command' login logout status import
          elif [[ $line[2] == (login|logout|status) ]]; then
            _gitx_accounts
          fi
          ;;
        host) (( CURRENT == 2 )) && _values 'host command' add list show remove ;;
        provider) (( CURRENT == 2 )) && _values 'provider command' list show ;;
        project)
          if (( CURRENT == 2 )); then
            _values 'project command' show detect assign unassign list rule
          elif [[ $line[2] == rule ]] && (( CURRENT == 3 )); then
            _values 'rule command' add list remove
          elif [[ $line[2] == assign ]]; then
            _gitx_accounts
          fi
          ;;
        identity) (( CURRENT == 2 )) && _values 'identity command' add list show use remove ;;
        ssh)
          if (( CURRENT == 2 )); then
            _values 'ssh command' keygen key list test
          elif [[ $line[2] == (keygen|key|test) ]] && (( CURRENT == 3 )); then
            _gitx_accounts
          fi
          ;;
        git)
          if (( CURRENT == 2 )); then
            _values 'git command' setup status rollback use
          elif [[ $line[2] == use ]] && (( CURRENT == 3 )); then
            _gitx_accounts
            _values 'option' --off
          fi
          ;;
        gh | glab | bb)
          if (( CURRENT == 2 )); then
            _values 'command' use
          elif [[ $line[2] == use ]] && (( CURRENT == 3 )); then
            _gitx_accounts
            _values 'option' --off
          fi
          ;;
        alias) (( CURRENT == 2 )) && _values 'alias command' add list remove sync ;;
        use) (( CURRENT == 2 )) && _values 'option' --off ;;
        shell)
          if (( CURRENT == 2 )); then
            _values 'shell command' init setup rollback
          elif [[ $line[2] == (init|setup) ]] && (( CURRENT == 3 )); then
            _values 'shell' zsh bash
          fi
          ;;
        config) (( CURRENT == 2 )) && _values 'config command' path show validate edit ;;
        completion) (( CURRENT == 2 )) && _values 'shell' bash zsh ;;
        help) (( CURRENT == 2 )) && _values 'command' account auth host provider project identity ssh gh exec git config doctor use shell alias completion version ;;
      esac
      ;;
  esac
}

EOF
  # shellcheck disable=SC2016 # zsh code, expanded by zsh
  printf 'if [[ $zsh_eval_context[-1] == loadautofunc ]]; then\n  _gitx "$@"\nelif (( $+functions[compdef] )); then\n  compdef _gitx %s\nfi\n' "$1"
}
