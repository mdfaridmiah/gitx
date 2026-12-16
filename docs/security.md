# Security

gitx handles credentials for several accounts, so its first job is to never
use the wrong one and never leak one. This page describes what it protects
against, how, and where its limits are. The design details are in
[architecture.md](architecture.md#7-security-model).

## Where tokens live

| Account kind | Token kept by | gitx stores a copy? |
|---|---|---|
| GitHub (gh) | gh's own login store | No. gitx asks `gh auth token --user <login>` when it needs one. |
| `tokenFile` | your secret manager (sops-nix, agenix, ...) | No. The file must be mode 0600 or stricter, outside the Nix store. |
| GitLab, Bitbucket | the OS keyring: macOS Keychain, Secret Service on Linux | Yes, under service `gitx` and the account id. |
| `credentialStore = file` (opt-in) | `~/.local/share/gitx/credentials/<id>`, mode 0600 | Yes, in plaintext. Only for machines without a keyring. |

Tokens are never written to gitx's config files, to git config, or to the Nix
store (the Home Manager module rejects Nix path literals for `tokenFile`).

## Never in output, logs or process lists

- Every message goes through a scrubber that knows the token values gitx has
  loaded and the shapes of common tokens (`ghp_`, `github_pat_`, `glpat-`,
  `ATATT`, JWTs, `Authorization:` headers, passwords in URLs). `--debug` output
  is scrubbed too. gitx never uses shell tracing.
- Tokens reach other programs only through their environment or stdin, never
  their argument list: `GH_TOKEN` for gh, `GITLAB_TOKEN` for glab,
  `TWG_BBC_TOKEN` for twg, a curl config on a pipe for HTTP calls, `security -i`
  on stdin for the Keychain, stdin for `secret-tool`.
- `gitx exec` gives the token only to the command it starts.
- The test suite runs every command with `--debug`, in human and JSON mode,
  with canary tokens of every kind, and fails if one appears in any output,
  argument list or file.

## The git credential helper

git runs `gitx credential` for each host that has a gitx account.

- **Input is validated.** A request with a NUL byte or a carriage return is
  refused (the class of bugs behind CVE-2020-5260 and CVE-2024-52006). Unknown
  operations are ignored.
- **Exact host match.** gitx answers only when the request's scheme and
  host:port equal an account host's web URL, and only over https (plain http
  only for localhost). A token is never sent to another host.
- **No guessing.** gitx answers only when the account is certain (see
  [configuration.md](configuration.md#which-account-applies)). Otherwise it
  answers nothing, and your other helpers or git's prompt take over. The global
  default account is never used here.
- **Repository content cannot steer it.** Only `.git/config` and your own git
  config are read; files committed to a repository play no part.
- **Your other helpers never get a gitx token.** git asks every helper in the
  chain to store a credential after a successful push. For gitx hosts, gitx
  runs your other helpers itself and forwards `store` and `erase` to them only
  for credentials it did not provide, so osxkeychain or Git Credential Manager
  never keep a copy (and can never answer later with another account's token).
- **Rejected tokens are not deleted.** When a server rejects a gitx token, gitx
  records it for `gitx auth status` and asks you to log in again.

## Changes to your files

- gitx adds at most one marked `[include]` block to your global git config,
  after showing it, asking, and backing the file up. `gitx git rollback`
  removes exactly those bytes. A config managed by Home Manager is never
  edited.
- `gitx shell setup` adds one marked block to `~/.zshrc` or `~/.bashrc` the
  same way; `gitx shell rollback` removes it.
- `gitx <source> use` never puts a token in the terminal's environment. It sets the
  account's name per source (`GITX_GH_ACCOUNT`, `GITX_GIT_ACCOUNT`, ...) and
  puts a launcher first on PATH that asks gitx for the token on each call, so
  other programs started from that terminal cannot read it. For SSH it adds a
  `core.sshCommand` entry to the terminal's environment that names a launcher
  in `~/.local/state/gitx/shims/git` (mode 700); it picks the account's key
  only for the account's own host.
- In a repository, gitx records every value it writes to `.git/config`, so
  `gitx project unassign` removes only those, and keeps values you changed.
- gitx never overwrites an SSH key, and refuses keys in the Nix store.
- Files and directories gitx creates are private (`umask 077`); `gitx doctor`
  checks permissions.

## Limits

- Malware running as your user can read your keyring and the environment of
  your processes. gitx keeps tokens in memory only as long as a command runs,
  but bash cannot wipe memory.
- `credentialStore = file` stores tokens in plaintext (mode 0600). It is
  opt-in and gitx warns about it.
- gitx trusts the provider CLIs (gh, glab, twg) you install.
- A repository's own `.git/config` can name a credential helper that git runs;
  this is how git works, and gitx's fallback runs the same helpers git would.

## Reporting a vulnerability

Please report security issues privately through GitHub's
[private vulnerability reporting](https://github.com/mdfaridmiah/gitx/security/advisories/new)
for this repository, not in a public issue.
