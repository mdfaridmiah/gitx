# Multiple accounts: how gitx works

This guide explains the model behind gitx: how it keeps accounts from GitHub,
GitLab and Bitbucket side by side, and how `gh`, `glab`, `twg` and `git` each
end up using the right one. For every command and flag, see the
[CLI reference](cli.md); for every configuration key, see
[Configuration](configuration.md).

## The idea in one paragraph

Every account belongs to **one provider and one host** (for example GitHub on
`github.com`). Whenever a tool needs a token or an SSH key, it asks gitx, and
gitx answers with the account that fits **that host** and **where you are**:
the terminal, the repository, the directory. You keep using plain `git`, `gh`,
`glab` and `twg`; gitx only decides which account they act as.

## 1. Accounts: one list, every provider

```sh
gitx account add github personal                    # runs gh auth login
gitx account add github work --login alice-acme     # adopts an existing gh login
gitx account add gitlab company                     # asks for a GitLab token (scope: api)
gitx account add bitbucket client --email alice@client.example
                                                    # asks for an Atlassian API token
```

`gitx acc` is a short form of `gitx account`: `gitx acc add ...`, `gitx acc ls`.

```console
$ gitx acc list
  ALIAS     PROVIDER   HOST           LOGIN       CREDENTIAL  SOURCE
  personal  github     github.com     alice       gh          user
  work      github     github.com     alice-acme  gh          user
  company   gitlab     gitlab.com     alice-gl    keyring     user
  client    bitbucket  bitbucket.org  alice-c     keyring     user
```

The alias (`personal`, `work`, ...) is your name for the account. Everything
else refers to it.

### Where the tokens are

Accounts are listed in `~/.config/gitx/config`. **Tokens never go in that
file**:

| Account | Token kept by | Login |
|---|---|---|
| GitHub | gh's own login store; gitx stores no copy | `gh auth login` (gitx runs it), or adopt one with `--login` |
| GitLab | the OS keyring (macOS Keychain, Secret Service on Linux) | a personal access token, prompted or `--with-token` |
| Bitbucket | the OS keyring | Atlassian email (`--email`) plus an API token |
| Any, with `tokenFile` | your secret manager (sops-nix, agenix) | the file, decrypted at runtime |

Details: [Security](security.md).

## 2. Sources: the tools that act as an account

A **source** is a tool that does work as an account. Each one has its own
setting, so one terminal can use different accounts for different tools.

| Source | Tool | Takes accounts of |
|---|---|---|
| `gh` | GitHub CLI | GitHub |
| `glab` | GitLab CLI | GitLab |
| `bb` | `twg` (Teamwork Graph CLI, for Bitbucket) | Bitbucket |
| `git` | git: HTTPS push/pull/clone, SSH, commits | any provider |

## 3. How gitx picks the account

Every request has a host: a push to `gitlab.com` only considers GitLab accounts
on `gitlab.com`, and `gh` only considers GitHub accounts. Among those, the first
of these that gives an answer wins:

1. **Explicit:** `-a <alias>` on the command, `gitx exec`, or this terminal's
   choice (`gitx gh use`, `gitx git use`, ...).
2. **Repository:** `gitx project assign <alias>`, stored in that repository's
   `.git/config`.
3. **Directory rule:** `gitx project rule add ~/work --account work`, the
   longest matching path wins.
4. **The remote:** the host's only account, a username in the remote URL, the
   account whose login owns the repository (`github.com/alice-acme/...` means
   `work`), then the host's default account (`gitx acc use <alias>`).
5. **Global default:** `gitx acc use <alias> --global`, if its host fits.
   Outside a repository: the global default, or the only account.
6. **Otherwise gitx stops** with "several accounts match" and suggests the
   command that settles it. It never guesses.

A choice that does not fit is skipped, not an error. With `gitx git use work`
(a `github.com` account) set, a push to `gitlab.com` ignores it and follows the
normal rules for GitLab, so a terminal's choice never breaks work on other
hosts.

The git credential helper is stricter still: it never uses the global default
and answers nothing when unsure, so git falls back to your other helpers
instead of using a wrong token. The exact rules:
[Which account applies](configuration.md#which-account-applies).

## 4. Ways to choose an account

From the longest-lived to the shortest:

| Scope | Command | Lasts until |
|---|---|---|
| Every repository on a host | `gitx acc use personal` | you change the default |
| Every repository under a folder, future clones too | `gitx project rule add ~/work --account work` | `gitx project rule remove` |
| One repository | `gitx project assign work` | `gitx project unassign` |
| One terminal, one source | `gitx gh use work`, `gitx git use work` | `gitx use --off` or closing the terminal |
| One command | `gitx -a work gh pr create` | the command ends |

`gitx project assign` also sets the account's commit identity
(`user.name`/`user.email`) and SSH key in the repository, and
`gitx project unassign` removes exactly what it wrote.

### Per terminal

Two terminals can work as two accounts at the same time:

```console
# terminal 1                         # terminal 2
$ gitx gh use personal               $ gitx gh use work
$ gitx git use personal              $ gitx git use work
$ gh pr list      # as alice         $ gh pr list      # as alice-acme
$ git push        # as alice         $ git push        # as alice-acme
```

And one terminal can mix sources:

```console
$ gitx gh use work          # plain gh runs as work
$ gitx glab use company     # plain glab runs as company
$ gitx git use personal     # git pushes and commits as personal
$ gitx use                  # shows all three
$ gitx use --off            # everything back to normal
```

This needs the shell integration once: `gitx shell setup` (or
`programs.gitx.enableZshIntegration` with Home Manager). Scripts started from
the terminal follow its choices; new terminals start with none.

`gh` commands that run git underneath (`gh repo clone`, `gh pr checkout`) follow
the **git** source, so set both `gitx gh use` and `gitx git use` for them.

## 5. What happens underneath

```mermaid
flowchart LR
  cfg[("gitx config<br/>accounts, rules, defaults")]
  gh["gh"] --> lgh["launcher"] --> xgh["gitx gh"]
  glab["glab"] --> lgl["launcher"] --> xgl["gitx glab"]
  twg["twg"] --> ltw["launcher"] --> xbb["gitx bb"]
  https["git push / pull (HTTPS)"] --> cred["gitx credential"]
  ssh["git push / pull (SSH)"] --> sshc["core.sshCommand"]
  commit["git commit"] --> ident["account identity"]
  cfg -. picks the account .-> xgh
  cfg -.-> xgl
  cfg -.-> xbb
  cfg -.-> cred
  cfg -.-> sshc
  cfg -.-> ident
  xgh --> tgh["gh with GH_TOKEN"]
  xgl --> tgl["glab with GITLAB_TOKEN"]
  xbb --> ttw["twg with TWG_BBC_TOKEN"]
  cred --> tok["token for that host"]
  sshc --> key["ssh -i the account's key"]
  ident --> uid["user.name, user.email, signing key"]
```

- **CLIs (gh, glab, twg):** `gitx gh use` puts a small launcher named `gh`
  first on that terminal's `PATH`. Each call asks gitx for the token and passes
  it only to that one process, so the token never sits in your shell's
  environment. gh's own `gh auth login/switch/logout` keep managing gh's
  logins.
- **git over HTTPS:** `gitx git setup` (once) makes git ask `gitx credential`
  for every host that has a gitx account. When gitx has no sure answer, your
  other helpers (osxkeychain, Git Credential Manager) answer instead, and they
  never get a copy of a gitx token.
- **git over SSH:** each account can have its own key
  (`gitx ssh keygen work --upload`). Remotes stay `git@github.com:...`; gitx
  picks the key through `core.sshCommand` in assigned repositories, directory
  rules and `gitx git use` terminals.
- **Commits:** an account can have an identity (`gitx identity`), applied by
  `gitx project assign`, directory rules and `gitx git use`.

## 6. A complete setup

```sh
# accounts
gitx acc add github personal
gitx acc add github work --login alice-acme
gitx acc add gitlab company

# git asks gitx for HTTPS credentials; the shell gets gitx use
gitx git setup
gitx shell setup

# an SSH key and a commit identity per account
gitx ssh keygen work --upload
gitx identity add work --name "Alice" --email alice@acme.example
gitx identity use work -a work

# who is used where
gitx acc use personal                                  # github.com default
gitx project rule add ~/code/acme --account work       # all Acme repositories
gitx project rule add ~/code/company --account company # all GitLab work
cd ~/code/side-project && gitx project assign work     # one exception
```

From then on, plain `git`, `gh` and `glab` use the right account in each
repository, and `gitx <source> use` overrides it for a single terminal.

## 7. Checking and fixing

```sh
gitx acc current      # which account applies here, and why
gitx project show     # account, identity, SSH key, and where each comes from
gitx use              # this terminal's choices
gitx auth status      # every token checked with its provider
gitx ssh test work    # the key signs in as the account's login
gitx doctor           # tools, tokens, git wiring, SSH keys, in one pass
```

Common problems and their fixes: [Troubleshooting](troubleshooting.md).

## With Home Manager

Everything above can be declared in your dotfiles with `programs.gitx`:
accounts, identities, rules, the git wiring (`manageGit`) and the shell
integration. Tokens still come from gh, the keyring or a `tokenFile`, never
from Nix. See [Configuration](configuration.md#home-manager).
