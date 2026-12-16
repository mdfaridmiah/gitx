# gitx Architecture

Status: approved design (Phase 1). Implementation has not started. See [ROADMAP.md](../ROADMAP.md) for progress.

## Overview

`gitx` is an independent CLI that manages multiple Git hosting accounts (GitHub, GitLab, Bitbucket, and later Gitea, Forgejo, Azure DevOps and self-hosted servers). It manages three separate things: provider API identity, Git commit identity and Git transport authentication. It picks the right account per project.

Key decisions:
- **Language: bash.** Shipped as a single executable script named `gitx`.
- **Provider CLIs are required per provider:** `gh` (GitHub), `glab` (GitLab), `twg` (Bitbucket, Atlassian's official CLI). A user only needs the CLIs for providers they actually have accounts on. gitx owns which account is used and which token; the CLIs do the work.
- **Name: `gitx`.** The clash with the GitX Homebrew cask is documented.
- **Bash 3.2 compatible**, so it runs on stock macOS with no extra install.
- **v0.1.0 platforms:** macOS, Linux, WSL. Native Windows (Git Bash) comes later.

---

## 1. Technology: bash, and how we make it production-grade

### Why bash works for this design
gitx is mostly orchestration. `git`, `ssh`, `ssh-keygen`, `gh`, `glab` and `twg` do the real work, and bash is the natural language for gluing them together. Iteration is fast and nothing needs compiling.

Speed: bash starts in a few ms. The cost is each external program launched (`git config` about 2-5 ms, `gh auth token` about 20-40 ms). Rule: **read all gitx config in one `git config --list -z` call per run**, keep it in shell variables, and avoid launching programs inside loops.

### Known bash limits and how we handle each
| Limit | Handling |
|---|---|
| macOS ships bash **3.2** | Write 3.2-compatible code: no associative arrays, `mapfile`, `${x,,}`, `|&` or `declare -n`. CI runs on stock macOS bash 3.2 and on bash 5. |
| No TOML/JSON parser | Config uses **git-config format via `git config --file`** (parser, writer, locking and atomic rename for free). JSON comes from `gh --jq` where possible, else **`jq`** (required dependency). |
| Native Windows | **Out of MVP.** Supported on macOS, Linux and WSL. Git Bash on Windows comes later, using Git Credential Manager as the secret store (to be validated). |
| Quoting / injection | `set -euo pipefail`. Every expansion quoted. `--` before user values. **No `eval`, never `source` data files.** Enforced by shellcheck at the strictest level in CI. |
| `set -x` leaks secrets | xtrace is never used for debug. `--debug` goes through a redacting `log_debug` function. |
| `set -e` is not inherited by `$(...)` in bash 3.2 (no `inherit_errexit`) | Every command substitution that calls a function which may fail ends with `\|\| return $?` (or sits in an `if`). Tests run each function in a fresh strict-mode shell to catch misses. |
| `grep -q` + `pipefail` races (SIGPIPE on the writer) | Line membership and counting use pure-bash helpers (`util_line_in`, `util_count_lines`) instead of pipes. |
| No `flock` on macOS | `git config` locks its own file. Other critical sections use `mkdir`-based locks (atomic on every filesystem). |

### Runtime dependencies
Required: `bash >= 3.2`, `git >= 2.30`, `jq`, `curl`, plus `gh` (GitHub accounts), `glab` (GitLab accounts) and `twg` (Bitbucket operations). Optional: `ssh`/`ssh-keygen` (SSH features), `secret-tool` (Linux keyring), `fzf` (nicer picker). `gitx doctor` checks all of them and their versions.

### Dev tooling
`shellcheck` (lint), `shfmt` (format), `bats-core` (tests), GitHub Actions (macOS + Ubuntu matrix), and a release workflow that publishes the script with checksums, a Homebrew tap formula and a `curl | install` path that verifies the checksum.

### Nix (first-class distribution and dev environment)

- **Flake:** `flake.nix` exposes `packages.default`, `apps.default`, `devShells.default` and `checks`.
  - Install with `nix profile install github:mdfaridmiah/gitx`.
  - Try without installing: `nix run github:mdfaridmiah/gitx -- <args>`.
- **Package:** the same `gitx` script as every other channel, wrapped with `makeWrapper --prefix PATH` for its hard dependencies: jq, curl, coreutils, plus libsecret on Linux. git and openssh come with `--suffix PATH`, only as a fallback: they read the user's own `~/.gitconfig` and `~/.ssh/config` and run in the user's terminal, so gitx must use the same git and ssh as the user (Nix's OpenSSH rejects Apple's `UseKeychain`, for one). Completions are installed with `installShellCompletion`.
- **Provider CLIs are not bundled.** gh, glab and twg are only needed for providers in use; twg is proprietary and likely not in nixpkgs; and users usually already manage gh/glab themselves. The opt-in override `gitx.override { withGh = true; withGlab = true; }` bundles them.
- **macOS Keychain:** always `/usr/bin/security` by absolute path, since it cannot come from Nix.
- **Never write `/nix/store` paths into user config.**
  - The credential helper names gitx by a full path that survives upgrades, such as `!~/.nix-profile/bin/gitx credential`: the gitx on PATH, mapped from the store to the Nix profile that holds it. Tools such as Homebrew and GUI git clients run git with a minimal PATH that lacks `~/.nix-profile/bin`, so a bare `gitx` would leave git with no helper at all for gitx hosts (osxkeychain included, since the list is reset). Only when there is no such path does the helper fall back to `!gitx credential` through PATH. `core.sshCommand` uses `ssh`. Store paths would break after an upgrade plus garbage collection.
  - Those tools also start gitx without the user's PATH, so gitx appends the usual homes of gh, glab and twg (the Nix profiles, `/opt/homebrew/bin`, `/usr/local/bin`) to its own PATH. Appended, never prepended: whatever the user's PATH finds wins, and doctor reports on the user's PATH, not gitx's.
  - `gitx doctor` fails when the gitx that git runs is gone (`gitx git setup` rewrites the path), warns when git can only find gitx through PATH and GUI apps lack it, and flags any store paths in git or ssh config.
- **Reproducible use from Nix dotfiles (v0.1.0):** see "Declarative mode" below.
- **Dev shell:** `nix develop` provides shellcheck, shfmt, bats, jq, git, gh, glab, zsh and nixfmt. `nix flake check` runs lint (shellcheck, shfmt, nixfmt), the package build with its install check, and the full test suite.
- **CI** still has a job on stock macOS `/bin/bash` 3.2, because Nix always provides bash 5 and would hide 3.2 incompatibilities.

### Declarative mode (Home Manager module, primary use case)

gitx is designed to be used from Nix dotfiles (Home Manager, standalone or under nix-darwin/NixOS), so a new machine is fully set up by `home-manager switch`.

| Concern | In dotfiles? | Mechanism |
|---|---|---|
| gitx version | yes | flake input pinned by the dotfiles `flake.lock` (`inputs.nixpkgs.follows = "nixpkgs"`) |
| Accounts, hosts, identities, directory rules, SSH key paths | yes | `programs.gitx` options generate a read-only `~/.config/gitx/declarative.config` |
| Git wiring (credential helper, per-directory identity and SSH key) | yes | `programs.gitx.manageGit = true`: one `programs.git.includes` entry for gitx's generated git config, which each switch regenerates with `gitx git setup --files-only` |
| Tokens | **never in plain Nix** (the store is world-readable) | `tokenFile` pointing at a sops-nix / agenix secret, or the OS keyring via a one-time `gitx auth login` |
| Per-repo bindings | no (per-clone state) | Directory rules are the declarative equivalent; `project assign` stays for exceptions |

Example dotfiles usage:
```nix
inputs.gitx = { url = "github:mdfaridmiah/gitx"; inputs.nixpkgs.follows = "nixpkgs"; };

imports = [ inputs.gitx.homeManagerModules.default ];
programs.gitx = {
  enable = true;
  manageGit = true;
  accounts = {
    personal = { provider = "github"; login = "farid"; identity = "personal"; default = true; };
    company  = { provider = "gitlab"; host = "gitlab.acme.io"; login = "fmiah";
                 tokenFile = config.sops.secrets."gitlab/company".path; };
  };
  identities.personal = { name = "Farid"; email = "1234567+farid@users.noreply.github.com"; };
  rules = [{ path = "~/Developer/Company"; account = "company"; identity = "work";
             sshKey = "~/.ssh/gitx_company"; }];
};
```

Rules:
- **Mutable + declarative coexist.** gitx reads both files: `declarative.config` first, then the writable `config`.
  - Scalar settings in `config` (e.g. `gitx.defaultAccount`) override the declarative ones, so runtime choices like `gitx account use` work.
  - Declared accounts are read-only to gitx: `account remove/rename` refuses with "defined in your Nix config".
  - An entity (account, host, identity, rule) defined in both files is an error, never silently resolved.
  - `programs.gitx.mutable = false` disables all runtime writes, leaving the dotfiles as the single source of truth.
- **Stable IDs.** Declared accounts get `id` defaulting to the alias. Set `id` explicitly before renaming an alias so existing `.git/config` bindings keep working.
- **Read-only git config.** When `~/.config/git/config` or `~/.gitconfig` is a Home Manager store symlink, `gitx git setup` never edits it. It writes gitx's own files and prints the `programs.git.includes` line to add (the `programs.gitx.manageGit` option once the module exists), and `doctor` reports the mode.
- **Store paths.** gitx's own runtime edits never write `/nix/store` paths. Module-generated config may reference the package's store path, because Home Manager regenerates it on every switch and keeps it as a GC root.
- **Directory rules carry transport too.** A rule's `sshKey` becomes `core.sshCommand` inside the generated `includeIf`, so SSH key selection needs no per-repo writes.
- **Module mechanics** (`nix/hm-module.nix`, flake output `homeManagerModules.default`, alias `homeModules.default`):
  - Options mirror the config file: `hosts`, `accounts` (`provider` or `host`, `login`, `tokenFile`, `identity`, `sshKey`, `default`, ...), `identities`, `rules` (a list; `name` defaults to the directory's base name), `defaultAccount`, `credentialStore`, `helperFallback`, `mutable`, `manageGit`, `package`.
  - `tokenFile` and `sshKey` are strings that must not point into the store; Nix path literals are rejected by type, so a secret can never be copied into the store by accident.
  - `declarative.config` is built by a derivation that runs `gitx config validate`, so an invalid configuration fails the switch with gitx's own message.
  - gitx's generated git files stay regular files that gitx owns (gitx commands update them too); the module only adds the include and runs `gitx git setup --files-only` at activation (allowed with `mutable = false`). Store-path symlinks there would break `account add` and conflict on the next switch.
  - Checks: `checks.hm-module` (evaluation errors, build-time validation, golden `declarative.config`) and `checks.home-manager` (a fresh HOME, the generated home files and the module's activation step, then `git clone`/`push` through the helper with tokenFiles). `nix run .#e2e-home-manager` (`make test-hm`) runs the same scenario with Home Manager's real `activate`, which needs the Nix daemon and so cannot run inside a build.

---

## 2. System architecture

One script, organized into clearly separated **function namespaces** (bash's version of modules). Dependencies point inward only:

```
              +-----------------------------------------------------------------+
user / git -> | cli_*   arg parsing, dispatch, output (human | json | quiet)    |
              |         `gitx credential` = git credential helper endpoint      |
              +--------------------------------+--------------------------------+
                                               |
              +--------------------------------v--------------------------------+
              | svc_*   use cases: account, auth, project, gitsetup, doctor     |
              +----+-------------+-------------+-------------+-------------+----+
                   |             |             |             |             |
            +------v-----+ +-----v------+ +----v-------+ +---v--------+ +--v---------+
            | resolve_   | | provider_* | | secret_*   | | git_*      | | cfg_*      |
            | account    | | github:gh  | | macOS      | | remotes    | | git-config |
            | resolution | | gitlab:glab| |  Keychain  | | credential | |  format    |
            | (pure      | | bitbucket: | | Linux      | |  protocol  | | schema     |
            |  logic)    | |  twg + curl| |  secret-   | | managed    | | migrations |
            |            | |            | |  tool      | |  includes  | |            |
            |            | |            | | opt-in file| | ssh_*      | |            |
            +------------+ +------------+ +------------+ +------------+ +------------+

cross-cutting: log_* (redacting), err_* (typed exit codes), run_* (safe exec, no argv secrets)
```

Three identity systems stay **separate and explicitly linked**:
```
 Account (API identity) --default--> Identity (commit author: user.name/email)
        |
        +--transport--> HTTPS: gitx credential helper | SSH: per-account key via core.sshCommand
 Project binding (.git/config [gitx] account=...) -> account [+ identity] [+ transport]
```
Switching the API account **never** silently changes commit identity or transport.

---

## 3. Domain model and storage

gitx config is git-config format, read with `git config --file` (git does the parsing, locking and atomic writes). There are two layers in `~/.config/gitx/` (directory 0700, files 0600). Secrets never go in either:
- `declarative.config`: generated by the Home Manager module, read-only to gitx.
- `config`: written by gitx commands and `gitx config edit`.

Unknown sections or keys are errors that name the file, so typos never pass silently.

```ini
[gitx]
	schemaVersion = 1
	defaultAccount = personal
	helperFallback = after   # optional: after | before | off (other credential helpers)
[host "ghe-acme"]
	provider = github
	webUrl = https://github.acme.corp
	defaultAccount = work
[account "personal"]
	id = acc_7f3kq2          # optional, defaults to the alias; keyring key and binding value
	host = github.com
	login = farid
	userId = 1234567
	credential = gh          # optional: gh | keyring | file | tokenfile (derived when unset)
	identity = personal
	sshKey = ~/.ssh/gitx_personal
[account "company"]
	host = gitlab.acme.io
	login = fmiah
	tokenFile = /run/user/501/secrets/gitlab-company   # implies credential = tokenfile
[identity "personal"]
	name = Farid
	email = 1234567+farid@users.noreply.github.com
[rule "company"]
	path = ~/Developer/Company   # no wildcards; becomes includeIf "gitdir:~/Developer/Company/"
	account = company
	identity = work
	sshKey = ~/.ssh/gitx_company # becomes core.sshCommand for repositories under path
```

- Aliases are the subsection names: globally unique, case-sensitive, and validated against `^[A-Za-z0-9._-]+$`.
- `id` is stable, so a rename changes only the alias.
- `credential` is derived when unset: `tokenfile` if `tokenFile` is set, `gh` for GitHub accounts, otherwise `gitx.credentialStore` (`keyring` by default, `file` only by opt-in).
- Built-in hosts: `github.com`, `gitlab.com`, `bitbucket.org`. Self-hosted instances are `[host]` entries.
- **Project binding** is stored as `[gitx] account = <alias or id>` in the repo's *common* git config (shared across worktrees). It is read with `git config --local` only, so a `gitx.account` in the global git config can never act as a binding. It survives directory moves, is never committed and is never cloned. A best-effort index at `~/.local/state/gitx/projects` powers `project list`.
- **Migrations:** each migration is a `cfg_migrate_vN_to_vN+1` function, run in order. The file is backed up before migrating. A config newer than the script supports is refused.

### Account resolution (`resolve_account`, pure logic, heavily tested)
1. **Explicit:** `--account`, then `GITX_ACCOUNT` (set by `gitx exec` for its command), then the terminal's account for the asking source (`GITX_GH_ACCOUNT`, `GITX_GLAB_ACCOUNT`, `GITX_BB_ACCOUNT`, or `GITX_GIT_ACCOUNT` for git and everything else; from `gitx [<source>] use`). It must exist. With `--account`, a host or provider that does not fit is an error; the variables are skipped there instead, so a terminal's account never blocks work on other hosts.
2. **Project binding:** `git config --local gitx.account`. If it names an unknown account, or one whose host doesn't match the remote, that's an error (exit 8), not a fallback.
3. **Directory rule:** the longest matching path prefix (path-component aware). It is skipped, not obeyed, when its account cannot serve the remote's host.
4. **Remote detection.** Pick the target remote: `--remote`, else the upstream of the current branch, else `origin`, else the only remote. Parse the URL into host, owner, repo and username. Narrow the host's accounts by username in the URL, then by owner == login. Exactly one match wins.
5. **Default:** the host's default account, then the global default, used only if its host matches. Outside a repository (no host to match), the global default applies, else the only configured account.
6. Otherwise **ambiguity error** (exit 4), listing the candidates (also as `candidates` in JSON errors) and a ready-to-run `gitx project assign <alias>`. When the remotes point at different hosts and none is preferred, that is also ambiguous; `--remote <name>` resolves it.

Every result carries a **reason** string, which `account current` and `project show` print (e.g. `work - from project binding`). The credential helper uses a stricter mode: it skips the global default and **returns nothing rather than guessing**.

---

## 4. Provider adapters (function-name interfaces)

A provider is a set of functions named `provider_<kind>_<capability>`:

```
provider_<kind>_describe        # name, default host, auth methods
provider_<kind>_login           # interactive login for an account
provider_<kind>_token           # print token to stdout for internal use (never to terminal)
provider_<kind>_whoami          # validate: prints login<TAB>userId, typed exit on 401
provider_<kind>_token_info      # scopes / expiry (optional)
provider_<kind>_git_username    # username for HTTPS git auth
provider_<kind>_parse_remote    # optional, for odd URL shapes (Azure later)
provider_<kind>_exec            # optional: run the provider CLI as an account (gh/glab/twg)
```

- **Capability discovery** is `declare -F "provider_${kind}_${cap}"`. A missing function means the provider doesn't support that capability, reported as exit 7 with no fake stubs.
- Adding a provider means adding one function group and a line in the provider list. The core never changes.

| Provider | Style | Login | Token source | Validate |
|---|---|---|---|---|
| **GitHub/GHES** | via **gh** | `gh auth login -h H`, then restore the previously active gh account with `gh auth switch` (the only time gitx calls it) | `gh auth token -h H -u U` (no copy stored) | `GH_TOKEN=... GH_HOST=H gh api user --jq` |
| **GitLab** | via **glab** | PAT via hidden prompt or stdin, or `gitx auth import glab` | gitx keyring (glab keeps one token per host, so it can't hold multiple accounts) | `GITLAB_TOKEN=... GITLAB_HOST=H glab api user` + `personal_access_tokens/self` |
| **Bitbucket Cloud** | via **twg** (Atlassian's official Teamwork Graph CLI, `twg bitbucket ...`) for operations | Email + scoped API token (app passwords were removed 2026-07-28) entered into gitx | gitx keyring; the email is stored in config (not secret) | `GET /2.0/user` via curl+jq (Bearer header through `curl -K -` on stdin), so account checks don't depend on twg |
| Gitea/Forgejo, Azure DevOps | native, Phase 6 | PAT (Azure: org-scoped only, since global PATs end 2027-01-27; SSH keys must be RSA) | keyring | per API |

Passthrough: `gitx gh ...`, `gitx glab ...`, `gitx bb ...` and `gitx exec -- cmd` run the tool with the resolved account's token **in that child's environment only**:
- gh gets `GH_TOKEN` + `GH_HOST`
- glab gets `GITLAB_TOKEN` + `GITLAB_HOST`
- twg gets `TWG_BBC_TOKEN` + `TWG_USER`

gitx never touches these tools' own login state or storage. (twg stores its own credentials in a plaintext file by default, so gitx bypasses that storage entirely.)

twg covers Bitbucket PRs, repos, pipelines, branches, commits and deployments, but not issues or clone. Caveats: it is young (profiles arrived in v1.3.6), and some twg commands consume Rovo credits; the PR commands are free.

Git push/pull is **not** delegated. gh/glab/twg git helpers only know their single active account, so gitx's own credential helper serves git.

---

## 5. Authentication and secret storage

`secret_get/set/delete <account-id>`, with the backend chosen per OS:

| OS | Backend | How the secret travels |
|---|---|---|
| macOS | Keychain via `/usr/bin/security -i` | Command sent on **stdin** (the same technique go-keyring uses), never in argv |
| Linux / WSL | Secret Service via `secret-tool store` / `lookup` | Secret on **stdin** |
| Token file (sops-nix, agenix, any secret manager) | Per-account `tokenFile = <path>`, read-only reference | Read at use time. Refused if under `/nix/store` or readable by group/other. Works for every provider, including GitHub (`GH_TOKEN`, no `gh auth login` needed) |
| No keyring | **Opt-in** file `~/.local/share/gitx/credentials` (0600, separate from config) | Loud warning; refused unless `credentialStore = file` is set |
| GitHub | none, because gh owns it | `gh auth token -u` |

Rules:
- Tokens enter gitx via hidden prompt (`read -rs`) or stdin (`--with-token`), never as flag values.
- They live only in a local variable, are `unset` after use, and go to children only by env prefix (`GH_TOKEN="$t" gh ...`) or stdin.
- **Ownership check:** on re-login, the token's `userId` must match the existing account, otherwise refuse.
- **Expiry and revocation:** a 401 becomes exit 3 with a `gitx auth login <alias>` hint. `auth status` shows expiry warnings.
- **Logout** deletes the keyring entry. `--purge` also removes the account.

---

## 6. Git integration

**gitx owns its own files and adds at most one marked `include` block to the user's git config, only after a preview, consent and a backup.**
- `~/.config/gitx/git/gitconfig` (generated, rewritten by gitx) holds one credential section per host that has an account, and one `includeIf "gitdir:<rule path>/"` per directory rule with an identity or SSH key. Each rule's settings live in `~/.config/gitx/git/rules/<rule>.gitconfig` (`user.name/email`, `user.signingKey`, `gpg.format`, `core.sshCommand`). Include paths are relative or `~/`, never `/nix/store`.
- `gitx git setup` appends one block to the global git config that git itself writes to (`$GIT_CONFIG_GLOBAL`, else `~/.gitconfig`, else `$XDG_CONFIG_HOME/git/config`): a marker comment, `[include]` and `path = "~/.config/gitx/git/gitconfig"`. The file is backed up first to `~/.local/state/gitx/backups/<timestamp>/`, and `~/.local/state/gitx/git-setup` records exactly what was appended.
- `gitx git rollback` cuts exactly those bytes off the end of the file, so an untouched file is restored byte for byte. If the user edited the file below the block, only the three block lines are removed. It then deletes `~/.config/gitx/git/`.
- `--dry-run` on setup and rollback prints the would-be content and changes nothing. A setup that would edit the user's file needs `--yes` without a terminal.
- If the global git config is a symlink into the Nix store (Home Manager), setup writes gitx's own files but never edits it; it prints the `programs.git.includes` line to add. With `gitx.mutable = false`, setup refuses and points at `programs.gitx.manageGit`.
- Once set up, commands that change accounts (`account add/remove`, `config edit`) regenerate gitx's own files. `gitx git status` shows whether they are current and included, what git asks per host and what gitx falls back to, and the rules.

**HTTPS credential helper** (`gitx credential get|store|erase`, hidden; git runs it):
- Parses git's `key=value` lines with `IFS= read -r`. **Rejects NUL and CR** anywhere in the request (the CVE-2020-5260 / CVE-2024-52006 class of bugs). Unknown operations are ignored, as the protocol requires.
- Answers only for https (or http on loopback) whose scheme and authority exactly equal the web URL of a host that has an account.
- Account choice: a real username in the remote URL names the account (placeholders like `oauth2` or `x-access-token` don't). Otherwise the resolver in its strict helper mode: `GITX_ACCOUNT`, `GITX_GIT_ACCOUNT`, project binding, directory rule, the only account for the host, repository owner (with `credential.useHttpPath`), host default. The global default is never used. Anything unsure gives no answer.
- The repository is the one git works on: during `git clone`, git runs helpers from the parent directory with `GIT_DIR` pointing into the new clone, so a directory rule matches the clone's destination.
- `erase` of a gitx token (the server rejected it) records the time for `gitx auth status` and prints a `gitx auth login <alias>` hint. A later `store` of the same token (git succeeded) clears it. gitx never deletes tokens on `erase`.

**Existing helpers keep working ("live fallback"):**
- The generated section is `helper =` (git's reset of the helper list) followed by `helper = !<full path>/gitx credential` (see "Never write `/nix/store` paths"), so for gitx hosts git runs gitx alone, whatever PATH git runs with.
- On each request gitx reads the helper chain from git's config (`git config --get-regexp`, URLs matched by git's own `--get-urlmatch`), drops its own reset-plus-helper pair, and runs the helpers git would otherwise have run: `!cmd`, absolute paths, or `git credential-<name>`, through `sh`, with the original request on stdin. Helpers git still runs itself (e.g. from a repository's `.git/config`) are not run twice.
- When gitx picks an account but cannot load its token (not logged in, or its CLI cannot run), the fallback helpers are asked for that account's username only, and an answer for any other user is dropped: osxkeychain may hold the same account's credential, but never answers as another account. A generic username (`oauth2`, `x-access-token`, ...) names no account, so such an account gets no fallback at all.
- git calls `store` on every helper in the chain after a success, not only on the one that answered (verified). So gitx forwards `store` and `erase` to the fallback helpers only for credentials it did not serve. osxkeychain or GCM never keep a copy of a gitx token, and can therefore never answer later with another account's token.
- `gitx.helperFallback` sets the order: `after` (default: fallback only when gitx has no answer), `before` (fallback first, gitx when they have none), `off`. Interactive setup asks once when other helpers exist.
- No snapshot of the user's helpers is written anywhere, so changing helpers later needs no re-setup, and Nix store paths in Home Manager-generated helpers are never copied.
- A nested call (`GITX_CREDENTIAL_FALLBACK=1`) never answers, so gitx can never recurse into itself.

**SSH:**
- `gitx ssh keygen <alias>` wraps `ssh-keygen -t ed25519` (RSA for Azure later), default `~/.ssh/gitx_<alias>`. It never overwrites a file. Passphrases stay with ssh-keygen and ssh-agent or the Keychain; without a terminal, `--no-passphrase` must be explicit. `gitx ssh key <alias> <key>` adopts an existing key instead.
- `--upload` registers the public key through the provider adapter (`provider_<kind>_ssh_key_add`: `gh ssh-key add`, `glab ssh-key add`, token only in their env). Bitbucket has no adapter yet (exit 7, with the settings URL).
- The default mode sets per-repo `core.sshCommand = ssh -i <key> -o IdentitiesOnly=yes` (on `project assign`, recorded like identities) and per-directory through a rule's include, so remote URLs stay canonical. Changing an account's key updates `core.sshCommand` in the repositories assigned to it. Host-alias mode is optional (Phase 6).
- `gitx ssh test [alias]` runs `ssh -T` with exactly that key against the host's `sshHost` (port included) and parses the greeting (GitHub `Hi <user>!`, GitLab `Welcome to GitLab, @<user>!`, Bitbucket `authenticated via ssh key` / `logged in as`). A different user than the account's login is an auth error (exit 3), as is `Permission denied`.
- In a terminal with `gitx git use <alias>`, SSH to the account's host uses its key through a per-connection launcher (decision 13); other hosts keep their own SSH command.
- `gitx ssh list` shows every key of accounts and rules: present, permissions (ssh refuses group/other-readable keys), fingerprint, and whether ssh-agent holds it.

**Commit identity:** per project, `user.name/email` in `.git/config`; per directory, an `includeIf` rule.
- `project assign <alias>` writes `gitx.account = <account id>` (the stable id, so renames keep working) and, when the account has them, its identity (`user.*`, `gpg.format`) and SSH key (`core.sshCommand`).
- Every value gitx writes to `.git/config` is recorded as `gitx.written = <key>=<value>` (plus `gitx.identity` / `gitx.sshKey` for display). `project unassign` and a later `identity use` remove exactly those values, even after the identity was edited or deleted; a value the user changed since is kept, with a warning. Replacing a value the user had set is reported.
- `identity use <name>` applies an identity to the current repository (the same mechanism), to a directory (`--dir`: sets or adds the rule for exactly that path, applied through the managed `includeIf`), or to an account (`-a`: `account.<alias>.identity`, applied by `project assign`).
- Repository copies are snapshots: when an identity changes, `project show` flags the stale copy (`staleCopyOf` in JSON) and `identity use` refreshes it. Directory rules need no refresh, because gitx regenerates their files.
- `project detect` shows the candidates for the remote and what the resolver picks when the repository has no assignment; `--assign` binds that account.
- `project list` reads the index and marks entries `missing` (repository gone) or `unassigned` (binding removed by hand); `--prune` forgets them.

**Remote parsing:** https, `ssh://`, scp-style, ports, `.git` suffix and GitLab subgroups, read via `git remote get-url` (which applies `insteadOf` rewrites).

**Doctor** (`gitx doctor`, offline, exit 1 on any failure; `--quiet` shows only problems):
- core: bash, git >= 2.30, jq, curl, a valid configuration, private permissions on config, state and data.
- providers in use: gh >= 2.40 (multiple accounts), glab, twg (warning only: needed for `gitx bb`).
- credentials: a token for every account (presence only; `auth status` checks online), tokenFile problems with their reason, an OS keyring when one is needed.
- git: managed config current and included (a Home Manager config without the include gets the `programs.git.includes` line), gitx first in the helper chain for every gitx host, the gitx that git runs still exists, the `gitx` on PATH is this program (not the GitX GUI's CLI), on macOS whether GUI apps (launchd PATH) can find it when git runs it by name, and `/nix/store` paths in *mutable* git or ssh config (store files from Home Manager are fine).
- SSH keys of accounts and rules exist with mode 600; inside a repository, the account that applies and stale identity copies.

---

## 7. Security model

| Threat | Mitigation |
|---|---|
| Token in output or logs | No xtrace. `log_*` passes every line through a scrubber that knows the current token values and token patterns (`ghp_`, `github_pat_`, `glpat-`, `ATATT`, JWTs). Child stderr is scrubbed too. Tests assert the token never appears in any stream. |
| Token in argv / `ps` / history | Only stdin and env-prefix. `curl -K -` for headers. `security -i`. `secret-tool` stdin. |
| Shell injection | Strict quoting, no `eval`/`source` of data, `--` separators, alias validation regex, shellcheck in CI. |
| Credential sent to the wrong host | Exact protocol+host match in the helper. `curl --proto =https`. No redirect following with auth (`--location` off for authenticated calls). |
| Wrong account used silently | Strict resolver, ambiguity error, reason trace. The helper returns nothing when unsure. |
| Malicious repository | Only `.git/config` and global config are trusted. Committed files never route credentials. Helper input is validated. |
| Unwanted config edits | Consent, diff preview, backup, `git config` atomic writes, `rollback`. |
| File exposure | `umask 077` at start, 0700 directories, permission check in `doctor`. Temp files come from `mktemp` with trap cleanup. |
| Supply chain | Few dependencies, release checksums (signed), pinned Actions. The install script verifies the checksum before installing. |
| Honest limits | Malware running as the same user can read the keyring and process environments. Bash cannot zero memory. gitx keeps tokens short-lived and doesn't claim more. |

---

## 8. CLI command hierarchy

Global flags: `-a/--account`, `--json`, `-q/--quiet`, `-v/--verbose`, `--debug`, `--no-input`, `--no-color`. Env: `GITX_ACCOUNT`, `GITX_GH_ACCOUNT`, `GITX_GLAB_ACCOUNT`, `GITX_BB_ACCOUNT`, `GITX_GIT_ACCOUNT`, `GITX_CONFIG_DIR`, `NO_COLOR`.

```
gitx account   add <provider|host> <alias> | list | show | current | use <alias> | remove | rename
gitx auth      login [alias] | logout [alias] [--purge] | status [alias] | import glab
gitx host      add <provider> <url> | list | show | remove
gitx provider  list | show <kind>
gitx project   show | detect [--assign] | assign <alias> | unassign | list [--prune] | rule add <dir>|list|remove
gitx identity  add | list | show | use <name> [--project | --dir <dir> | -a <alias>] | remove
gitx ssh       keygen <alias> [--upload] | use <alias> <key> | list | test [alias]
gitx git       setup [--dry-run] | status | rollback
gitx gh ...  |  gitx glab ...  |  gitx bb ... (twg bitbucket)  |  gitx exec -- <cmd>
gitx credential get|store|erase                      (hidden; called by git)
gitx config    show | path | validate | edit
gitx doctor  |  gitx completion bash|zsh  |  gitx version
```
- `account use` sets that host's default account. `project assign` is the per-repo choice.
- The interactive picker uses `fzf` if installed, else a numbered menu. With `--no-input` or no TTY, a missing alias is a usage error.
- JSON is built with `jq -n --arg`, so escaping is always correct.
- Exit codes: 0 ok, 1 error, 2 usage, 3 auth, 4 ambiguous account, 5 not found, 6 network/provider, 7 unsupported, 8 config, 130 interrupted.

Sample:
```
$ gitx account list
  ALIAS     PROVIDER   HOST            USER        AUTH   STATUS
* personal  github     github.com      farid       gh     ok
  work      github     github.com      farid-acme  gh     ok
  company   gitlab     gitlab.acme.io  fmiah       pat    expires in 5d
  client    bitbucket  bitbucket.org   farid-c     token  invalid - run: gitx auth login client
```

---

## 9. Source layout

```
gitx/
  gitx                      # THE executable: one bash script, generated from src/ by src/build
  src/                      # the program in files: core/ config/ providers/ git/ commands/ sources/ cli/
  completions/gitx.bash  completions/_gitx
  install.sh                # checksum-verified installer
  flake.nix  flake.lock     # Nix package, app, dev shell, checks (Home Manager module later)
  test/
    *.bats                  # one file per namespace + e2e scenarios
    stubs/                  # fake gh, glab, twg, security, secret-tool, curl-server helpers
    helpers.bash            # sandbox HOME/XDG, temp git repos
  docs/                     # architecture, cli reference, configuration, providers, security, troubleshooting, install
  .github/workflows/        # ci.yml (nix flake check on Ubuntu + macOS, bats on stock macOS bash 3.2), release.yml
  README.md CONTRIBUTING.md SECURITY.md ROADMAP.md LICENSE   (CHANGELOG generated at release)
```
The script runs `main` only when executed, not sourced, so bats tests can `source` it and call functions directly. Past 8k lines, the source moved to `src/`, one file per layer, provider, command (with its help text, `help_<topic>`) and `gitx use` source; `src/build` joins them in a fixed order into `gitx`, which stays committed so every channel (curl, Nix) ships one file and every `gh` call and SSH connection through a `gitx use` launcher starts one file, not ~50. A test fails when `gitx` is stale, as with `docs/cli.md`. shellcheck runs on the whole `gitx` (it needs every function at once), shfmt on each part.

---

## 10. Testing strategy

- **Unit (bats):** the resolver covers all 12 required scenarios as cases. Also URL parsing, config read/write/migrate, alias validation, scrubber, credential-protocol parsing (including CR/NUL injection).
- **Provider:** stub `gh`/`glab`/`twg`/`security`/`secret-tool` scripts on PATH record their arguments and return canned output (success, 401, expired), so tests can assert that tokens never appear in any argv. Bitbucket runs against a local fake HTTP server (test-only, never needed at runtime).
- **End-to-end:**
  - sandboxed `HOME`, temp repos, a real `git push` through the credential helper to a local smart-HTTP server
  - existing `~/.gitconfig` stays byte-identical after setup + rollback
  - parallel helper calls
  - account switching never leaks another account's token into output or env
- **Secret leak test:** every command runs with `--debug --json`, and stdout/stderr are grepped for the canary token.
- **CI:** shellcheck, shfmt diff, and bats on macOS (stock `/bin/bash` 3.2) and Ubuntu (bash 5). No real credentials anywhere.

---

## 11. MVP (v0.1.0)

In:
- **Providers:** GitHub/GHES (gh), GitLab/self-managed (glab + PAT), Bitbucket Cloud (twg + API token).
- **Commands:**
  - account, auth, host and provider commands
  - project assign/detect/show/list, plus directory rules with reasons
  - credential helper, plus `git setup/status/rollback`
  - identities
  - SSH keygen/test with `core.sshCommand`
  - `gitx gh`/`glab`/`bb`/`exec` passthrough
  - doctor, config, bash/zsh completion, `--json`, exit codes
- **Nix:** flake package and dev shell, plus the Home Manager module (`programs.gitx`) with `tokenFile` and `manageGit`, so the whole setup is reproducible from dotfiles.
- **Docs.**

Out (later): native Windows/Git Bash, Gitea/Forgejo, Azure DevOps, Bitbucket Data Center, profiles/groups, SSH alias mode, commit signing, fish/PowerShell completion.

## 12. Roadmap

| Phase | Milestones |
|---|---|
| 3 Foundation | script skeleton (strict mode, logging, errors, safe exec), CI, `cfg_` + schema v1 + validate, `secret_` (macOS, Linux, file, stub), `resolve_` with full tests, CLI dispatch, output modes, `version`/`config`/`completion` |
| 4 Providers | gh adapter (login + restore active, token, whoami), glab adapter (PAT, import, whoami, token_info), Bitbucket (curl+jq validate, twg operations), account/auth/host/provider commands, `gh`/`glab`/`bb`/`exec` passthrough |
| 5 Git integration | remote parsing, project binding + rules, credential helper, managed includes + backup/rollback, identities, SSH, doctor, e2e push tests, then **v0.1.0** |
| 6 Advanced | Gitea/Forgejo, Azure DevOps, Bitbucket DC, Windows Git Bash, profiles, repo clone wiring |
| 7 Production | security review, release signing, Homebrew tap, docs, v1.0.0 |

Each phase ends with shellcheck, shfmt, bats, a security review and doc updates. `ROADMAP.md` tracks the checklist.

## 13. Key decisions and trade-offs

1. **Bash, shipped as a single script** (built from `src/`, see section 9). Fast to iterate, natural fit for orchestration. The costs: bash 3.2 constraints, no native Windows, and more discipline needed for safety, which shellcheck and tests enforce.
2. **git-config format for gitx config**, instead of TOML. Git provides parsing, locking and atomic writes. The cost: less familiar than TOML, and comments are kept only for hand edits.
3. **jq is a hard dependency.** Safe JSON both ways, a single small binary.
4. **gh/glab/twg required per provider.** Almost no provider HTTP code and full features. The costs: coupling to their flags and JSON (pinned-version contract tests, min versions in `doctor`), GitLab and Bitbucket tokens still stored by gitx, and twg is young.
5. **Managed include files** instead of editing user config in place. Easy rollback; the cost is one include block.
6. **Binding stored in `.git/config`.** Survives moves and can't be poisoned by repo content. `project list` is best-effort.
7. **`core.sshCommand` default.** Remote URLs stay canonical.
8. **Helper returns nothing when unsure.** Never uses the wrong account; the user's other helpers or git's own prompt take over.
9. **Opt-in plaintext file store** for keyring-less machines, kept separate from config.
10. **Keep the name `gitx`.** Distributed via our own tap; the GitX cask clash is documented.
11. **Live fallback to existing credential helpers** instead of replacing them (gh's approach) or copying their list into gitx's file. Users keep osxkeychain/GCM for gitx hosts, gitx tokens never leak into them, and nothing goes stale. The cost: gitx reimplements how git invokes helpers, and each request reads the helper chain from git config.
12. **Aliases are symlinks, applied by `gitx alias sync`.** `gitx.alias` in the config is the source of truth; `sync` makes the links match it (like `home-manager switch`), and `add`/`remove` are shortcuts that edit the config and sync one name. Links are real commands, so they work in scripts, IDEs and every shell, unlike shell functions from an init script. gitx records the links it makes (`~/.local/state/gitx/aliases`) and deletes only those. gitx does not sync on every run: read-only commands and git's credential calls never write to a bin directory. The cost: one command after editing the file.
13. **Accounts per terminal, per source, through launchers, not a token in the shell.** `gitx <source> use <account>` (a shell function from `gitx shell init`, since a command cannot change its parent shell; the command prints shell code on fd 3 and everything else on stderr) sets that terminal's account for one source: `gh`, `glab`, `bb` (twg) or `git`. An account always names its source (no `gitx use <account>`): an account name alone does not say which tool should run as it. `gitx use` shows them all, `gitx use --off` drops them all. Each source has its own variable (`GITX_GH_ACCOUNT`, ..., `GITX_GIT_ACCOUNT`), so one terminal can run gh as one account and push as another. A CLI source puts a launcher directory (`~/.local/state/gitx/shims/<provider>`) first on that terminal's PATH; the launcher runs `gitx gh` (or glab, twg), which fetches the token for that one call, so the token never sits in the shell's environment where every program started there could read it. Scripts started from the terminal follow it, because they inherit PATH. gitx strips launcher directories from its own PATH first thing, so it can never run itself in a loop. The git source covers everything git does as an account: HTTPS credentials (the helper reads `GITX_GIT_ACCOUNT`), commits (the account's identity as `GIT_CONFIG_*` entries) and SSH: git has no per-host SSH setting, so `core.sshCommand` (a `GIT_CONFIG_*` entry) names a launcher called `ssh` (so git passes OpenSSH options) that asks `gitx ssh command` which command to run, per connection: the account's key for the account's own host, else exactly what git would have run (the repository's or a rule's `core.sshCommand`, else `ssh`), run in git's environment, not gitx's. `GITX_ACCOUNT` (set by `gitx exec` for its command) beats the terminal's variables. The cost: each gh call and each SSH connection goes through gitx (about 70 ms). ssh offers keys that ssh-agent holds before `-i` keys, so a key that the user's ssh config gives the host and the agent holds wins; gitx detects that (`doctor`, `ssh test`, `git use`) and says how to fix it instead of disabling the agent.

## Quality gates

Every change must pass `shellcheck`, `shfmt -d` and `bats test/` on macOS (stock bash 3.2) and Ubuntu (bash 5). Each phase ends with a security review and documentation updates.
