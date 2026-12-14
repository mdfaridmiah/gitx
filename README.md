# gitx

One CLI for multiple Git hosting accounts: GitHub, GitLab and Bitbucket today, more later.

gitx works out which account belongs to the project you are in (from an explicit choice, a project assignment, a directory rule, or the repository's remote) and never silently uses the wrong one. Your existing tools stay in charge of the provider work: `gh` for GitHub, `glab` for GitLab, `twg` for Bitbucket.

> **Status: early development (v0.1.0-dev).** Accounts, login, account resolution, `git push`/`clone` credentials and per-project/per-directory wiring work. A Home Manager module (`programs.gitx`) wires everything from your dotfiles. Remaining for v0.1.0: the release. See [ROADMAP.md](ROADMAP.md).

## Quick start

```console
$ gitx account add github personal            # runs `gh auth login`
$ gitx account add github work --login farid-acme   # adopts an existing gh login
$ gitx account add gitlab company --with-token < token.txt
$ gitx git setup                              # git asks gitx for HTTPS credentials
$ gitx identity add work --name "Farid Miah" --email farid@acme.example
$ gitx project rule add ~/Developer/Acme -a work --identity work --ssh-key ~/.ssh/id_acme

$ cd ~/Developer/OSS/tool                     # remote: https://github.com/farid/tool.git
$ gitx account current
personal (github.com, farid) - repository owner 'farid' matches login
$ git push                                    # authenticates as 'personal'

$ cd ~/src/client-app && gitx project assign work   # an explicit choice for one repository
$ gitx gh pr list                             # gh, as the account that applies here
```

- `gitx account add | list | show | current | use | rename | remove`
- `gitx auth login | logout | status | import glab`
- `gitx project show | detect | assign | unassign | list | rule add|list|remove`
- `gitx identity add | list | show | use | remove`: commit identity per repository, directory or account
- `gitx ssh keygen | use | list | test`: an SSH key per account (`keygen --upload` adds it via gh/glab), checked against the login
- `gitx git setup | status | rollback`: the credential helper and per-directory identity / SSH key. Your other credential helpers (osxkeychain, GCM) keep working, and never get a copy of a gitx token.
- `gitx gh | glab | bb | exec -- <cmd>`: run tools as the right account
- `gitx doctor`: dependencies, credentials, git wiring (including GUI apps on macOS), SSH keys
- `gitx host`, `gitx provider`, `gitx config`, `gitx completion bash | zsh`, `gitx version`
- `--json` on every command, typed exit codes, secrets redacted from all output

## Documentation

- [Installing](docs/install.md): Nix, Home Manager, plain script, completions
- [Configuration](docs/configuration.md): every key and Home Manager option, and how gitx picks an account
- [CLI reference](docs/cli.md): every command, exit codes, environment variables (generated from `gitx help`)
- [Security](docs/security.md): where tokens live and how they are protected
- [Troubleshooting](docs/troubleshooting.md): wrong account, password prompts, tokens, SSH
- [Architecture](docs/architecture.md): design and decisions
- [Contributing](CONTRIBUTING.md): dev setup, checks, rules for the script, commit format
- [Changelog](CHANGELOG.md): generated from the commit history

## Install

With Nix (flakes):

```sh
nix run github:mdfaridmiah/gitx -- version      # try it
nix profile install github:mdfaridmiah/gitx     # install
```

In your own flake (e.g. Home Manager dotfiles):

```nix
inputs.gitx = { url = "github:mdfaridmiah/gitx"; inputs.nixpkgs.follows = "nixpkgs"; };
# then add inputs.gitx.packages.${system}.default to home.packages
```

Without Nix: `gitx` is a single bash script. It needs bash 3.2+ (the stock macOS bash is fine), git and jq. Put it on your `PATH`.

> The Homebrew cask `gitx` (the GitX macOS GUI) installs a different program with the same name. If `gitx version` doesn't print this project's URL, check `which gitx`.

## Configure

Commands write `~/.config/gitx/config`; you can also edit it (`gitx config edit`). It uses git's config format:

```ini
[gitx]
	schemaVersion = 1
	defaultAccount = personal
[account "personal"]
	host = github.com
	login = farid
[account "work"]
	host = github.com
	login = farid-acme
[account "company"]
	host = gitlab.acme.io
	login = fmiah
	tokenFile = ~/.config/sops-nix/secrets/gitlab-company
[host "gitlab.acme.io"]
	provider = gitlab
	webUrl = https://gitlab.acme.io
[rule "company"]
	path = ~/Developer/Company
	account = company
```

- **Tokens never go in this file.** GitHub tokens stay in `gh` (`gh auth login`). Other accounts use the OS keyring, or a `tokenFile` managed by sops-nix or agenix (gitx refuses files in the Nix store or readable by other users).
- **Per-repository choice:** `gitx project assign work` (stored in that repository's `.git/config`).
- `gitx config validate` lists every problem at once.

### Home Manager

The flake's `homeManagerModules.default` generates the read-only layer of that file (`~/.config/gitx/declarative.config`) from your dotfiles, checked by `gitx config validate` at build time:

```nix
imports = [ inputs.gitx.homeManagerModules.default ];

programs.git.enable = true;
programs.gitx = {
  enable = true;
  manageGit = true;        # git asks gitx for credentials; rules get their identity and SSH key
  accounts = {
    personal = { provider = "github"; login = "farid"; identity = "personal"; default = true; };
    company = {
      host = "gitlab.acme.io";
      login = "fmiah";
      tokenFile = config.sops.secrets."gitlab/company".path;   # never a Nix path literal
    };
  };
  hosts."gitlab.acme.io" = { provider = "gitlab"; webUrl = "https://gitlab.acme.io"; };
  identities.personal = { name = "Farid"; email = "1234567+farid@users.noreply.github.com"; };
  rules = [ { path = "~/Developer/Company"; account = "company"; sshKey = "~/.ssh/gitx_company"; } ];
};
```

- **Tokens:** they never go into Nix. Use `tokenFile` (sops-nix, agenix), or run `gitx auth login <alias>` once for the keyring; GitHub accounts use your `gh` logins.
- **`mutable`:** with the default `mutable = true`, gitx commands still add accounts and choices in `~/.config/gitx/config` next to the Nix layer. `mutable = false` makes your dotfiles the only source.

## Development

```sh
nix develop        # shellcheck, shfmt, bats, jq, gh, glab, zsh, nixfmt
make lint test     # strict shellcheck + shfmt, then the bats suite
make test-bash32   # the suite under stock macOS /bin/bash 3.2
nix flake check    # lint, package build, tests and Home Manager checks inside Nix
make test-hm       # programs.gitx end to end with Home Manager's real activation
make docs          # regenerate docs/cli.md from the help text
make changelog     # regenerate CHANGELOG.md from the commits
```

Design: [docs/architecture.md](docs/architecture.md). License: [MIT](LICENSE).
