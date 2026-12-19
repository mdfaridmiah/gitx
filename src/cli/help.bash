# cli_help - help text. Each command's help is help_<topic> in its own file
# (help_account in commands/account.bash, ...); the top-level help is here.

cli_help() {
  cli__help_text "$@" | out_prog
}

cli__help_text() {
  local topic=${1:-}
  case ${topic} in
    "" | help) topic=gitx ;;
    acc) topic=account ;;
    gh | glab | bb | exec) topic=passthrough ;;
    credential) topic=git ;;
    gitx | passthrough) topic="" ;;
    *) ;;
  esac
  if [[ ! ${topic} =~ ^[a-z]+$ ]] || ! declare -F "help_${topic}" >/dev/null; then
    die "${EX_USAGE}" "no help for unknown command '$1'" "run: gitx help"
  fi
  "help_${topic}"
}

# gitx help: the top-level help
help_gitx() {
  cat <<EOF
gitx - one CLI for multiple Git hosting accounts

Usage: gitx [flags] <command> [args]

Commands:
  account, acc Add, list and switch accounts; which one applies here
  auth         Log in and out, check tokens
  host         Self-hosted instances (GitHub Enterprise, GitLab)
  provider     Supported providers and their CLIs
  project      Which account a repository uses: assign, detect, directory rules
  identity     Commit identities (name, email, signing key) per repo, directory, account
  ssh          SSH keys per account: create, adopt, list, test
  gh, glab, bb Run gh / glab / twg bitbucket as the right account
  exec         Run any command with the right account's credentials
  git          Wire git to gitx: credential helper, per-directory identity
  config       Inspect, validate and edit configuration
  doctor       Check dependencies, credentials, git wiring and SSH keys
  use          What this terminal uses; set one per source: gitx gh use <account>
  shell        Shell integration for gitx use: init, setup, rollback
  alias        Extra command names for gitx, e.g. gx
  completion   Print a shell completion script (bash, zsh)
  version      Show the version
  help         Show help for a command

Flags:
  -a, --account <alias>   Use this account instead of detecting one
      --json              Machine-readable JSON output
  -q, --quiet             Minimal output
  -v, --verbose           Explain decisions
      --debug             Debug logging (secrets are redacted)
      --no-input          Never prompt
  -y, --yes               Answer yes to confirmations
      --no-color          Disable color
  -h, --help              Show help

Run 'gitx help <command>' for details. ${GITX_HOMEPAGE}
EOF
}
