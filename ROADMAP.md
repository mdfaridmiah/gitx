# gitx Roadmap

Design: [docs/architecture.md](docs/architecture.md).

Every item is done only when it passes `shellcheck`, `shfmt -d` and `bats test/` on macOS (stock bash 3.2) and Ubuntu (bash 5), has been checked for security implications, and is documented.

## Phase 1 - Research and architecture

- [x] Inspect repository
- [x] Language evaluation (Go, Rust, Python, bash), bash chosen
- [x] Verify provider auth mechanisms against official docs
- [x] Domain model, provider adapter contract, resolution algorithm
- [x] Security model
- [x] CLI command hierarchy
- [x] Architecture document

## Phase 3 - Foundation (done)

- [x] Script skeleton: strict mode, `umask 077`, `main` guard for sourcing in tests
- [x] `log_*` with secret scrubber (no xtrace), `err_*` typed exit codes and JSON errors, `run_*` helpers
- [x] `flake.nix`: dev shell (shellcheck, shfmt, bats, jq, gh, glab, zsh, nixfmt), `nix flake check` (lint, package, tests, nix format)
- [x] CI: `nix flake check` on Ubuntu + macOS (bash 5, GNU tools), bats on stock macOS bash 3.2 (BSD tools) incl. the real Keychain. Not yet run on GitHub (branch not pushed)
- [x] `cfg_*`: git-config format, schema v1, strict validation listing every problem, migration framework with backups, XDG paths
- [x] `secret_*`: macOS Keychain (`security -i`, hex, verified against the real Keychain), Linux `secret-tool`, `tokenFile` (rejects store paths and loose perms, follows sops-nix symlinks), opt-in file store, gh token reference, test stubs
- [x] Config layering: read-only `declarative.config` + writable `config`; writable scalars override; entity defined in both is an error; `mutable = false` mode
- [x] `resolve_account` with reason trace. Fully covers required scenarios 1-6 and 9 (multiple GitHub/GitLab accounts, mixed providers, multiple hosts per provider, project detection, conflicting remotes, invalid configuration). Scenarios 8 (missing credentials) and 12 (no credential leaks) are covered at the storage and logging level; their end-to-end versions, plus 7 (expired/revoked), 10 (concurrency) and 11 (git config preservation), need the auth and git commands of Phases 4-5
- [x] CLI dispatch, global flags anywhere (except after passthrough commands), output modes (human, `--json`, `--quiet`)
- [x] `gitx version`, `gitx config path|show|validate|edit`, `gitx completion bash|zsh`
- [x] Pulled forward: read-only `gitx account list|show|current`, remote URL parsing, basic Nix package (`makeWrapper` deps, completions, `nix run`)

## Phase 4 - Providers (done)

- [x] Test stubs for `glab`, `twg` (gh, security, secret-tool exist); fake Bitbucket HTTP server
- [x] GitHub via gh: login + restore active account, token reference, whoami
- [x] GitLab via glab: PAT login, `auth import glab`, whoami, token info (scopes, expiry)
- [x] Bitbucket: email + API token login, curl+jq whoami, twg operations
- [x] `gitx account add|use|remove|rename`
- [x] `gitx auth login|logout|status`
- [x] `gitx host add|list|show|remove`, `gitx provider list|show`
- [x] Passthrough: `gitx gh`, `gitx glab`, `gitx bb`, `gitx exec --`
- [x] Secret leak test across all commands with `--debug --json` (canaries for gh, keyring, tokenFile and Bitbucket tokens; mutation-checked)

## Phase 5 - Git integration (v0.1.0)

- [x] Remote URL parsing (https, ssh://, scp-style, ports, subgroups, insteadOf via `git remote get-url`)
- [x] Project index (`~/.local/state/gitx/projects`, best effort, `--prune`)
- [x] `gitx project detect|assign|unassign|show|list|rule` (assign also applies the account's identity and SSH key)
- [x] Credential helper `gitx credential get|store|erase` with input validation, live fallback to existing helpers (`gitx.helperFallback`)
- [x] Managed gitconfig include, backup, `gitx git setup|status|rollback`, `--dry-run`; directory rules as `includeIf` (identity, `core.sshCommand`)
- [x] Identities: `gitx identity add|list|show|use|remove` (project, directory, account); stale copies flagged by `project show`
- [x] SSH: `gitx ssh keygen|use|list|test`, `core.sshCommand`, `--upload` via gh/glab
- [x] `gitx doctor` (incl. gitx reachable from git's PATH and from macOS GUI apps, the right `gitx`, no `/nix/store` paths in mutable git/ssh config)
- [x] Nix package: `makeWrapper` runtime deps, completions, `withGh`/`withGlab` overrides, `nix run` works
- [x] Home Manager module `programs.gitx`: accounts, hosts, identities, rules (with `sshKey`), `tokenFile`, `manageGit` via `programs.git`, `mutable`; validated at build time
- [x] Detect Home Manager-managed (read-only) git config; `git setup` and `doctor` point to `programs.gitx.manageGit`
- [x] E2E: fresh HOME + Home Manager activation with a test config -> `git push` works with no interactive steps (`checks.home-manager` in the sandbox, `make test-hm` with the real `activate`)
- [x] E2E: real `git push`/`clone` through helper to local server; `~/.gitconfig` preserved byte-identical
- [x] Docs: README, install, CLI reference (generated, kept current by a test), configuration, security, troubleshooting
- [x] Accounts per terminal, one per source: `gitx <gh|glab|bb|git> use <account>|--off`, `gitx use [--off]` (plain gh/glab/twg through launchers on that terminal's PATH; git: HTTPS credentials, SSH key for the account's host, commit identity; no token in the shell), `gitx shell init|setup|rollback`, Home Manager `enableZshIntegration`/`enableBashIntegration`
- [x] Detect ssh-agent keys that shadow an account's key (`doctor`, `ssh test`, `git use`)
- [ ] Release v0.1.0

## Phase 6 - Advanced

- [ ] Gitea / Forgejo
- [ ] Azure DevOps (org-scoped PATs, RSA SSH keys)
- [ ] Bitbucket Data Center
- [ ] Native Windows (Git Bash)
- [ ] Profiles / account groups
- [ ] Custom CA per self-hosted host (git `http.sslCAInfo`, curl, gh/glab)
- [ ] `gitx repo clone` with binding and transport wiring
- [ ] SSH host-alias mode, commit signing setup
- [ ] fish / PowerShell completions

## Phase 7 - Production readiness (v1.0.0)

- [ ] Full security review
- [ ] Signed release checksums, checksum-verified installer
- [ ] Homebrew tap formula (document GitX cask conflict)
- [ ] Submit to nixpkgs
- [ ] Documentation complete
- [ ] Release v1.0.0
