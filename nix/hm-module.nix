# Home Manager module: programs.gitx.
#
# Generates gitx's read-only configuration layer (~/.config/gitx/declarative.config)
# from Nix options, validated with `gitx config validate` at build time. Tokens
# never enter the Nix store: use tokenFile (sops-nix, agenix) or a one-time
# `gitx auth login`. With manageGit, git includes gitx's generated config and
# every switch regenerates it (`gitx git setup --files-only`). The zsh and bash
# integrations load `gitx shell init` (gitx use, completion).
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkOption
    mkEnableOption
    mkIf
    types
    ;
  cfg = config.programs.gitx;
  system = pkgs.stdenv.hostPlatform.system;

  builtinHosts = {
    github = "github.com";
    gitlab = "gitlab.com";
    bitbucket = "bitbucket.org";
  };
  providers = [
    "github"
    "gitlab"
    "bitbucket"
  ];

  # A string option that must never point into the world-readable Nix store.
  # (types.str also rejects Nix path literals, which would copy files there.)
  outsideStore =
    what:
    types.addCheck types.str (s: !lib.hasPrefix "${builtins.storeDir}/" s)
    // {
      description = "string (a ${what} outside the Nix store)";
    };
  # A name gitx accepts for hosts, accounts, identities and rules.
  gitxName = types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*";

  hostModule = types.submodule {
    options = {
      provider = mkOption {
        type = types.enum providers;
        description = "Provider of this self-hosted instance.";
      };
      webUrl = mkOption {
        type = types.str;
        example = "https://gitlab.acme.io";
        description = "Web URL (https; plain http only for localhost).";
      };
      apiUrl = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "REST API URL, when it is not derived from webUrl.";
      };
      sshHost = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "ssh.gitlab.acme.io:2222";
        description = "SSH host[:port], when it differs from the web host.";
      };
    };
  };

  accountModule = types.submodule {
    options = {
      provider = mkOption {
        type = types.nullOr (types.enum providers);
        default = null;
        description = "Provider; picks the built-in host (github.com, gitlab.com, bitbucket.org) when host is unset.";
      };
      host = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "gitlab.acme.io";
        description = "Host id: a built-in host or a key of programs.gitx.hosts.";
      };
      id = mkOption {
        type = types.nullOr gitxName;
        default = null;
        description = "Stable id (defaults to the alias). Set it before renaming an alias, so repository assignments and stored tokens keep working.";
      };
      login = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Login on the host. GitHub accounts need it (gh picks the user by login).";
      };
      userId = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Numeric user id, checked on login.";
      };
      email = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Atlassian account email (Bitbucket).";
      };
      credential = mkOption {
        type = types.nullOr (
          types.enum [
            "gh"
            "keyring"
            "file"
            "tokenfile"
          ]
        );
        default = null;
        description = "Where the token comes from; derived when unset (tokenFile, gh for GitHub, else the keyring).";
      };
      tokenFile = mkOption {
        type = types.nullOr (outsideStore "path");
        default = null;
        example = lib.literalExpression ''config.sops.secrets."gitlab/company".path'';
        description = "File with the token, e.g. a sops-nix or agenix secret. Must not be in the Nix store.";
      };
      identity = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Identity (programs.gitx.identities) that `gitx project assign` applies.";
      };
      sshKey = mkOption {
        type = types.nullOr (outsideStore "path");
        default = null;
        example = "~/.ssh/gitx_work";
        description = "Private SSH key of this account (absolute or ~/).";
      };
      default = mkOption {
        type = types.bool;
        default = false;
        description = "Make this the default account for its host.";
      };
    };
  };

  identityModule = types.submodule {
    options = {
      name = mkOption {
        type = types.str;
        description = "user.name for commits.";
      };
      email = mkOption {
        type = types.str;
        description = "user.email for commits.";
      };
      signingKey = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "user.signingKey.";
      };
      signingFormat = mkOption {
        type = types.nullOr (
          types.enum [
            "openpgp"
            "ssh"
            "x509"
          ]
        );
        default = null;
        description = "gpg.format for the signing key.";
      };
    };
  };

  ruleModule = types.submodule {
    options = {
      name = mkOption {
        type = types.nullOr gitxName;
        default = null;
        description = "Rule name (defaults to the directory's base name).";
      };
      path = mkOption {
        type = types.str;
        example = "~/Developer/Company";
        description = "Directory (absolute or ~/) whose repositories this rule covers.";
      };
      account = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Account used for repositories under path.";
      };
      identity = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Identity for commits under path (needs manageGit or `gitx git setup`).";
      };
      sshKey = mkOption {
        type = types.nullOr (outsideStore "path");
        default = null;
        description = "SSH key for repositories under path (core.sshCommand).";
      };
    };
  };

  # --- git-config rendering ---------------------------------------------------

  quote = v: ''"${lib.escape [ "\\" "\"" ] (toString v)}"'';
  render =
    v:
    if builtins.isBool v then
      lib.boolToString v
    else if builtins.isInt v then
      toString v
    else
      assert lib.assertMsg (!lib.hasInfix "\n" (toString v)) "programs.gitx: values must be single lines";
      quote v;
  section =
    header: attrs:
    let
      set = lib.filterAttrs (_: v: v != null && v != [ ]) attrs;
      # a list becomes one line per value (git config multi-values)
      lines = k: v: lib.concatMapStrings (x: "\t${k} = ${render x}\n") (lib.toList v);
    in
    lib.optionalString (set != { }) (
      "[${header}]\n" + lib.concatStrings (lib.mapAttrsToList lines set)
    );
  sub = kind: name: "${kind} ${quote name}";

  accountHost = a: if a.host != null then a.host else builtinHosts.${a.provider};
  ruleName =
    r:
    if r.name != null then
      r.name
    else
      lib.strings.sanitizeDerivationName (baseNameOf (lib.removeSuffix "/" r.path));
  defaults = lib.filterAttrs (_: a: a.default) cfg.accounts;

  declarative = lib.concatStrings (
    [
      (section "gitx" {
        schemaVersion = 1;
        mutable = cfg.mutable;
        defaultAccount = cfg.defaultAccount;
        credentialStore = cfg.credentialStore;
        helperFallback = cfg.helperFallback;
        alias = cfg.aliases;
      })
    ]
    ++ lib.mapAttrsToList (n: h: section (sub "host" n) h) hostsWithDefaults
    # defaults on built-in hosts, which have no hosts entry
    ++ lib.mapAttrsToList (n: a: section (sub "host" (accountHost a)) { defaultAccount = n; }) (
      lib.filterAttrs (_: a: !(cfg.hosts ? ${accountHost a})) defaults
    )
    ++ lib.mapAttrsToList (
      n: a:
      section (sub "account" n) {
        inherit (a)
          id
          login
          userId
          email
          credential
          tokenFile
          identity
          sshKey
          ;
        host = accountHost a;
      }
    ) cfg.accounts
    ++ lib.mapAttrsToList (n: i: section (sub "identity" n) i) cfg.identities
    ++ map (
      r:
      section (sub "rule" (ruleName r)) {
        inherit (r)
          path
          account
          identity
          sshKey
          ;
      }
    ) cfg.rules
  );

  # Host sections, with defaultAccount folded in for configured hosts.
  hostsWithDefaults = lib.mapAttrs (
    n: h:
    h
    // {
      defaultAccount =
        let
          d = lib.attrNames (lib.filterAttrs (_: a: accountHost a == n) defaults);
        in
        if d == [ ] then null else lib.head d;
    }
  ) cfg.hosts;

  # The package with the aliases linked in (when it supports that override).
  finalPackage =
    if cfg.aliases == [ ] then
      cfg.package
    else
      cfg.package.override (old: {
        aliases = (old.aliases or [ ]) ++ cfg.aliases;
      });

  declarativeFile =
    pkgs.runCommand "gitx-declarative.config"
      {
        nativeBuildInputs = [ cfg.package ];
        text = declarative;
        passAsFile = [ "text" ];
      }
      ''
        export HOME=$TMPDIR/home GITX_CONFIG_DIR=$TMPDIR/gitx
        mkdir -p $HOME $GITX_CONFIG_DIR
        cp $textPath $GITX_CONFIG_DIR/declarative.config
        if ! gitx --no-color config validate >/dev/null 2>$TMPDIR/err; then
          echo "programs.gitx: invalid configuration:" >&2
          cat $TMPDIR/err >&2
          exit 1
        fi
        cp $textPath $out
      '';
in
{
  options.programs.gitx = {
    enable = mkEnableOption "gitx, one CLI for multiple Git hosting accounts";

    package = mkOption {
      type = types.package;
      default = self.packages.${system}.default;
      defaultText = lib.literalExpression "gitx.packages.\${system}.default";
      description = "The gitx package.";
    };

    mutable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Allow runtime changes with gitx commands (they go to ~/.config/gitx/config,
        next to the declarative layer). false makes the Nix configuration the only
        source of truth.
      '';
    };

    defaultAccount = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Global default account (CLI commands only; the credential helper never uses it).";
    };

    credentialStore = mkOption {
      type = types.nullOr (
        types.enum [
          "keyring"
          "file"
        ]
      );
      default = null;
      description = "Store for tokens gitx keeps: the OS keyring (default) or, by opt-in, a plaintext file.";
    };

    helperFallback = mkOption {
      type = types.nullOr (
        types.enum [
          "after"
          "before"
          "off"
        ]
      );
      default = null;
      description = "When gitx runs your other git credential helpers: after gitx (default), before, or never.";
    };

    hosts = mkOption {
      type = types.attrsOf hostModule;
      default = { };
      description = "Self-hosted instances, by host id.";
    };

    accounts = mkOption {
      type = types.attrsOf accountModule;
      default = { };
      description = "Accounts, by alias.";
    };

    identities = mkOption {
      type = types.attrsOf identityModule;
      default = { };
      description = "Commit identities, by name.";
    };

    rules = mkOption {
      type = types.listOf ruleModule;
      default = [ ];
      description = "Directory rules: account, identity and SSH key for repositories under a path.";
    };

    aliases = mkOption {
      type = types.listOf gitxName;
      default = [ ];
      example = [ "gx" ];
      description = ''
        Extra command names for gitx. Each runs gitx (help and messages show the
        name you typed) and gets shell completion. Avoid names other programs
        use, such as gs (Ghostscript).
      '';
    };

    enableZshIntegration = lib.hm.shell.mkZshIntegrationOption { inherit config; } // {
      description = ''
        Load gitx's shell integration in zsh: `gitx gh use <account>`,
        `gitx git use <account>` and so on set the accounts of one terminal (plain
        gh, glab, twg and git run as them), plus completion.
      '';
    };

    enableBashIntegration = lib.hm.shell.mkBashIntegrationOption { inherit config; } // {
      description = ''
        Load gitx's shell integration in bash: `gitx gh use <account>`,
        `gitx git use <account>` and so on set the accounts of one terminal (plain
        gh, glab, twg and git run as them), plus completion.
      '';
    };

    manageGit = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Wire git to gitx through programs.git: include gitx's generated git config
        (credential helper per host, directory-rule identities and SSH keys) and
        regenerate it on every switch. Your other credential helpers keep working.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (a: a.provider != null || a.host != null) (lib.attrValues cfg.accounts);
        message = "programs.gitx.accounts: every account needs a provider or a host.";
      }
      {
        assertion =
          let
            hosts = map accountHost (lib.attrValues defaults);
          in
          lib.length hosts == lib.length (lib.unique hosts);
        message = "programs.gitx.accounts: at most one default account per host.";
      }
      {
        assertion =
          let
            names = map ruleName cfg.rules;
          in
          lib.length names == lib.length (lib.unique names);
        message = "programs.gitx.rules: rule names must be unique (set name on rules with the same directory name).";
      }
      {
        assertion = !(lib.elem "gitx" cfg.aliases);
        message = "programs.gitx.aliases: \"gitx\" is the command itself.";
      }
      {
        assertion = !cfg.manageGit || config.programs.git.enable;
        message = "programs.gitx.manageGit needs programs.git.enable = true (or run `gitx git setup` instead).";
      }
    ];

    home.packages = [ finalPackage ];

    xdg.configFile."gitx/declarative.config".source = declarativeFile;

    # After compinit (570), so completion registers.
    programs.zsh.initContent = mkIf cfg.enableZshIntegration (
      lib.mkOrder 851 ''
        eval "$(${lib.getExe finalPackage} shell init zsh)"
      ''
    );

    programs.bash.initExtra = mkIf cfg.enableBashIntegration ''
      eval "$(${lib.getExe finalPackage} shell init bash)"
    '';

    programs.git.includes = mkIf cfg.manageGit [
      { path = "${config.xdg.configHome}/gitx/git/gitconfig"; }
    ];

    # gitx's generated git files are regular files that gitx owns (gitx commands
    # update them too), so they are written by gitx itself, not linked from the
    # store.
    home.activation.gitx = mkIf cfg.manageGit (
      # after installPackages, so the profile holds the gitx that git runs
      lib.hm.dag.entryAfter
        [
          "writeBoundary"
          "installPackages"
        ]
        ''
          if ! XDG_CONFIG_HOME=${lib.escapeShellArg config.xdg.configHome} \
            run ${lib.getExe finalPackage} --quiet --no-input git setup --files-only; then
            warnEcho "gitx: could not update its git config; run: gitx doctor"
          fi
        ''
    );
  };
}
