# Troubleshooting

Start with `gitx doctor`: it checks tools, configuration, credentials, git's
wiring and SSH keys, and prints a fix for each problem. Add `--debug` to any
command (or `GITX_DEBUG=1` in front of `git`) to see what gitx decides;
secrets are redacted.

## gitx uses the wrong account, or none

```sh
gitx account current -v     # which account applies here, and why
gitx project show           # account, identity, SSH command and their sources
gitx project detect         # every candidate account and what gitx would pick
```

- **A terminal uses an account you did not expect:** `gitx use` shows the
  terminal's accounts per source (`GITX_GH_ACCOUNT`, `GITX_GIT_ACCOUNT`, ...);
  `gitx use --off` returns it to normal, `gitx gh use --off` only gh. They win
  over assignments and rules wherever they fit.
- **"gitx gh use needs gitx's shell integration":** run `gitx shell setup`, then
  open a new terminal.
- **"several accounts match github.com" (exit 4):** pick one for this
  repository with `gitx project assign <alias>`, for a whole directory with
  `gitx project rule add <dir> -a <alias>`, or for the host with
  `gitx account use <alias>`.
- **"this repository is assigned to unknown account":** the account was removed
  or renamed without its id. Run `gitx project unassign`, then assign again.
- **"account X is for gitlab.com, but this repository's remote is on
  github.com":** the assignment or `--account` does not fit the remote. With
  several remotes, pass `--remote <name>`.

## git still asks for a password, or uses an old token

```sh
gitx git status                                  # is git wired, and in which order
GITX_DEBUG=1 git push                            # what the helper decided
printf 'protocol=https\nhost=github.com\n' | gitx credential get   # ask it directly
```

- **Not set up:** run `gitx git setup` (or set `programs.gitx.manageGit` with
  Home Manager). `gitx git status` should show `gitx` under GIT ASKS for the
  host.
- **The helper has no answer:** usually several accounts fit the repository
  (see above). Then git asks your other helpers (osxkeychain, GCM) or prompts.
- **An old token from the Keychain:** that comes from your other helper,
  answering because gitx had none. Fix the account choice, and remove the
  stale entry, e.g. `git credential-osxkeychain erase` (or Keychain Access).
- **A later `helper =` in your git config resets the list:** `gitx doctor`
  reports "git does not ask gitx". Remove the reset, or keep gitx's include
  after it.
- **GUI git clients and Homebrew** run git with their own, minimal PATH. git
  runs gitx by the full path in gitx's managed config, so that works; if you
  moved or reinstalled gitx, `gitx doctor` reports "gitx for git: git runs
  ..., which is gone": run `gitx git setup`. Only when gitx has no stable path (no Nix
  profile) does git look it up on PATH, and `gitx doctor` then prints the
  `launchctl config user path` command that fixes it for all apps on macOS.
- **The token is rejected:** `gitx auth status` shows `rejected` or `invalid`.
  Log in again with `gitx auth login <alias>`.

## Tokens and login

- **"no OS keyring available":** on Linux, install libsecret (`secret-tool`)
  and run a Secret Service (e.g. GNOME Keyring), use a `tokenFile`, or opt in
  to the plaintext store (`gitx.credentialStore = file`).
- **tokenFile errors:** the file must exist, contain exactly one token, have
  mode 0600 or stricter, and not be in the Nix store. With sops-nix or agenix,
  check that the secret was decrypted for your user.
- **"this token belongs to X, but account Y is Z":** the token is for another
  user. Use the right token, or add a separate account.
- **GitHub:** gitx uses gh's logins. `gh auth status` lists them; an account's
  `login` must be one of them. gitx restores gh's active account after a login.
- **"gitx: command not found" in git output:** git runs `gitx credential`
  through `PATH`. Install gitx on your `PATH` (see [install.md](install.md)).

## SSH

```sh
gitx ssh list            # keys, permissions, fingerprints, ssh-agent
gitx ssh test <alias>    # does the host accept the key, as the right user?
```

- **"rejected":** add the public key to the account (`gitx ssh key <alias>
  <key> --upload` for GitHub and GitLab, or the settings page gitx names).
- **"ssh offers X before Y" / "signs in as X ... ssh offered":** ssh tries
  every key that ssh-agent holds before the key gitx passes with `-i`, so a key
  your `~/.ssh/config` gives the host (`IdentityFile`) wins when it is in the
  agent, and the host may sign you in as another account. Remove that
  `IdentityFile` line (gitx picks the key per account), or the key from the
  agent (`ssh-add -d <key>`). `gitx doctor` checks this.
- **"signs in as X, but account Y is Z":** the key is registered to another
  user. Use that user's key.
- **"accessible by other users":** `chmod 600 <key>`; ssh refuses such keys.
- **Host key verification failed:** check the host's fingerprint, then connect
  once with `ssh -T git@<host>`.

## Home Manager

- **"programs.gitx: invalid configuration" during the switch:** gitx's own
  validation message follows it; fix the option it names.
- **`gitx git setup` says the git config is managed by Nix:** set
  `programs.gitx.manageGit = true` (or add the `programs.git.includes` line it
  prints).
- **"gitx configuration is read-only":** `programs.gitx.mutable = false`.
  Change the configuration in Nix instead.

## Undo

```sh
gitx git rollback            # remove gitx's include and generated git config
gitx shell rollback          # remove the shell integration from ~/.zshrc / ~/.bashrc
gitx use --off               # this terminal back to normal
gitx project unassign        # undo assign / identity use in this repository
gitx auth logout <alias>     # delete the token gitx stores
```

`gitx git setup` and `rollback` take `--dry-run`. Backups of your git config are
in `~/.local/state/gitx/backups/`.
