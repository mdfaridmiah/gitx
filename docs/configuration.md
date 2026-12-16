# Configuring gitx

## Files

| File | Written by | Holds |
|---|---|---|
| `~/.config/gitx/config` | gitx commands, `gitx config edit` | accounts, hosts, identities, rules, defaults (mode 0600) |
| `~/.config/gitx/declarative.config` | Home Manager (`programs.gitx`) | the same, read-only |
| `~/.config/gitx/git/gitconfig`, `git/rules/*.gitconfig` | gitx (`gitx git setup`) | generated git config: credential helper per host, rule includes |
| `.git/config` of a repository | `gitx project assign`, `gitx identity use` | the repository's account, and what gitx wrote there |
| `~/.local/state/gitx/` | gitx | backups, project index, `git setup` record, rejected-token marks |
| `~/.local/share/gitx/credentials/` | gitx, only with `credentialStore = file` | plaintext tokens (0600) |

`gitx config path` prints the actual locations (they follow `GITX_CONFIG_DIR`
and the XDG variables). Tokens are never in any config file.

Both config files use git's config format and are read with `git config`.
Section and key names are case-insensitive; names (the quoted part) are not.
Names use letters, digits, `.`, `_` and `-`.

## Two layers

gitx reads `declarative.config` first, then `config`:

- Settings in `[gitx]` and a host's `defaultAccount` in `config` override the
  declarative ones, so `gitx account use` works with a Nix setup.
- Accounts, hosts, identities and rules from Nix are read-only to gitx commands.
- Defining the same account (host, identity, rule) in both files is an error,
  never silently resolved.
- `mutable = false` (in `[gitx]`) turns off every runtime write.

`gitx config validate` lists every problem at once; `gitx config show` shows
each entry with its source (`nix` or `user`).

## Example

```ini
[gitx]
	schemaVersion = 1
	defaultAccount = personal
[host "gitlab.acme.io"]
	provider = gitlab
	webUrl = https://gitlab.acme.io
	sshHost = ssh.gitlab.acme.io:2222
[account "personal"]
	host = github.com
	login = farid
	identity = personal
[account "work"]
	host = github.com
	login = farid-acme
	sshKey = ~/.ssh/gitx_work
[account "company"]
	host = gitlab.acme.io
	login = fmiah
	tokenFile = ~/.config/sops-nix/secrets/gitlab-company
[identity "personal"]
	name = Farid
	email = 1234567+farid@users.noreply.github.com
[rule "company"]
	path = ~/Developer/Company
	account = company
	sshKey = ~/.ssh/gitx_company
```

## Reference

### `[gitx]`

| Key | Values | Default | Meaning |
|---|---|---|---|
| `schemaVersion` | number | `1` | Config format version. Older files are migrated (with a backup) by any gitx command. |
| `defaultAccount` | alias | none | Global default for CLI commands when nothing else decides. The credential helper never uses it. |
| `credentialStore` | `keyring`, `file` | `keyring` | Where gitx stores the tokens it keeps. `file` is a plaintext store for machines without a keyring. |
| `helperFallback` | `after`, `before`, `off` | `after` | When gitx runs your other git credential helpers for gitx hosts: when gitx has no answer, before gitx, or never. |
| `mutable` | boolean | `true` | `false`: gitx commands never write configuration. |
| `alias` | command name, repeatable | none | Extra names for gitx, e.g. `gx` (`gitx alias add`, or write it here and run `gitx alias sync`). Each runs gitx and shows its own name in help and messages. |

### `[host "<id>"]`

github.com, gitlab.com and bitbucket.org are built in. A section for them may
set `apiUrl`, `sshHost` and `defaultAccount`; their `provider` and `webUrl` are
fixed.

| Key | Meaning |
|---|---|
| `provider` | `github`, `gitlab` or `bitbucket`. Required for self-hosted instances. |
| `webUrl` | Web URL, `https://` (plain `http://` only for localhost). Required for self-hosted instances. The git credential helper answers for exactly this scheme and host:port. |
| `apiUrl` | REST API URL when it is not the default (`<webUrl>/api/v3` for GitHub Enterprise, `<webUrl>/api/v4` for GitLab). |
| `sshHost` | `host[:port]` for SSH, when it differs from the web host. |
| `defaultAccount` | Account used for this host when nothing more specific decides (`gitx account use`). |

`gitx host add gitlab https://gitlab.acme.io` writes such a section (the id
defaults to the host name).

### `[account "<alias>"]`

| Key | Meaning |
|---|---|
| `host` | Host id (required): a built-in host or a `[host]` section. |
| `id` | Stable id, default: the alias. Keyring entries and repository assignments use it, so renaming the alias keeps them. |
| `login` | User name on the host. GitHub accounts need it; gitx fills it in on login and refuses a token of another user. |
| `userId` | Numeric user id, filled in on login and checked afterwards. |
| `email` | Atlassian account email (Bitbucket). |
| `credential` | `gh`, `keyring`, `file` or `tokenfile`. Derived when unset: `tokenfile` with a `tokenFile`, `gh` for GitHub, else `credentialStore`. |
| `tokenFile` | File with the token (absolute or `~/`), e.g. a sops-nix or agenix secret. It must be a regular file with mode 0600 or stricter and must not be in the Nix store; symlinks are followed. |
| `identity` | Identity that `gitx project assign` applies to the account's repositories. |
| `sshKey` | Private SSH key (absolute or `~/`) that `gitx project assign` sets as `core.sshCommand`. |

GitHub tokens are never stored by gitx: it asks gh for the token of the
account's login (`gh auth token --user`). GitLab and Bitbucket tokens are kept
in the OS keyring (macOS Keychain, Secret Service on Linux) under the service
`gitx` and the account id, unless a `tokenFile` is set.

### `[identity "<name>"]`

| Key | Meaning |
|---|---|
| `name`, `email` | `user.name` and `user.email` for commits (required). |
| `signingKey` | `user.signingKey`. |
| `signingFormat` | `gpg.format`: `openpgp`, `ssh` or `x509`. |

### `[rule "<name>"]`

A rule applies to every repository under `path` (the longest matching path
wins). It needs at least one of `account`, `identity`, `sshKey`.

| Key | Meaning |
|---|---|
| `path` | Directory, absolute or `~/`. No wildcards. |
| `account` | Account for repositories under `path`. Also used for `git clone` into it. |
| `identity` | Identity for commits under `path`. |
| `sshKey` | SSH key for repositories under `path` (`core.sshCommand`). |

The identity and SSH key reach git through gitx's generated config, as
`[includeIf "gitdir:<path>/"]`, once `gitx git setup` (or `manageGit`) is in
place.

## Which account applies

For CLI commands (`gitx account current` shows the choice and the reason):

1. `--account` / `-a`. Then `GITX_ACCOUNT` (which `gitx exec` sets for its
   command), then the terminal's account for the source that asks
   (`GITX_GH_ACCOUNT` for `gitx gh` and plain gh, likewise glab and twg, and
   `GITX_GIT_ACCOUNT` for git and every other command), set by
   `gitx [gh|glab|bb|git] use`. Both only where they fit: a command for
   another provider, or a repository on another host, skips them and goes on
   below.
2. The repository's assignment (`gitx project assign`). An unknown account or
   one for another host is an error, not a fallback.
3. The directory rule with the longest matching path, if its account serves the
   remote's host.
4. The remote's host: its only account; else the username in the remote URL;
   else the account whose login is the repository owner; else the host's
   `defaultAccount`; else the global `defaultAccount`.
5. Outside a repository: the global `defaultAccount`, or the only account.

Otherwise gitx stops with exit code 4 and lists the candidates. The remote is
the current branch's remote, else `origin`, else the only remote (`--remote`
picks one).

The git credential helper is stricter: a real username in the remote URL names
the account; then `GITX_ACCOUNT`, `GITX_GIT_ACCOUNT`, the assignment, the rule, the only account,
the owner and the host default, all only for the exact host git asks about. It
never uses the global default and answers nothing when unsure.

## Inside a repository

`gitx project assign` and `gitx identity use` write to the repository's shared
`.git/config` (all worktrees see it; it is never committed):

| Key | Meaning |
|---|---|
| `gitx.account` | The assigned account's id. |
| `gitx.identity`, `gitx.sshKey` | Which identity and key gitx applied (for display). |
| `gitx.written` | Each `key=value` gitx wrote (`user.*`, `gpg.format`, `core.sshCommand`), so `gitx project unassign` removes exactly those. |

## Home Manager

`programs.gitx` (from the flake's `homeManagerModules.default`) generates
`declarative.config` and checks it with `gitx config validate` at build time.

| Option | Type | Notes |
|---|---|---|
| `enable` | bool | Installs `package`. |
| `package` | package | Default: this flake's gitx. |
| `aliases` | list of names | Extra command names, e.g. `[ "gx" ]`: linked into the package, with completion. Avoid names other programs use (`gs` is Ghostscript). |
| `enableZshIntegration`, `enableBashIntegration` | bool | Load `gitx shell init` in zsh / bash: `gitx <source> use <account>` and completion. Default: Home Manager's `home.shell.enable*Integration` (true). |
| `manageGit` | bool | Adds `programs.git.includes` for gitx's generated git config and regenerates it on every switch (`gitx git setup --files-only`). Needs `programs.git.enable`. |
| `mutable` | bool | `true` (default) keeps gitx commands working next to the Nix layer. |
| `defaultAccount`, `credentialStore`, `helperFallback` | | As in `[gitx]`. |
| `hosts.<id>` | `provider`, `webUrl`, `apiUrl`, `sshHost` | As in `[host]`. |
| `accounts.<alias>` | `provider` or `host`, `id`, `login`, `userId`, `email`, `credential`, `tokenFile`, `identity`, `sshKey`, `default` | `provider` picks the built-in host. `default = true` makes it its host's default. `tokenFile` and `sshKey` are strings and may not point into the Nix store (a path literal like `./token` is rejected, so a secret is never copied there). |
| `identities.<name>` | `name`, `email`, `signingKey`, `signingFormat` | |
| `rules` | list of `{ path, account, identity, sshKey, name }` | `name` defaults to the directory's base name. |

Tokens: use `tokenFile` with sops-nix or agenix, run `gitx auth login <alias>`
once for the keyring, or rely on gh for GitHub. With `mutable = false`, set
SSH keys and identities in Nix too; `gitx ssh keygen` then prints the line to
add.
