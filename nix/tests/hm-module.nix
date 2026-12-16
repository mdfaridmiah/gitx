# programs.gitx module checks: option validation at evaluation time, gitx's
# own validation at build time, and the exact declarative.config it renders.
{
  pkgs,
  self,
  home-manager,
}:
let
  inherit (pkgs) lib;

  hmConfig =
    gitx: extra:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        self.homeManagerModules.default
        {
          home.username = "test";
          home.homeDirectory = "/home/test";
          home.stateVersion = "25.11";
          programs.git.enable = lib.mkDefault true;
          programs.gitx = {
            enable = true;
          }
          // gitx;
        }
        extra
      ];
    };

  # True when evaluating the configuration fails (assertion or type error).
  rejected = gitx: extra: !(builtins.tryEval (hmConfig gitx extra).activationPackage.drvPath).success;

  github = login: {
    provider = "github";
    inherit login;
  };

  evalChecks = {
    # positive control: without it, a broken base config would "pass" the rest
    "a valid configuration is accepted" =
      !(rejected {
        accounts.a = (github "a") // {
          tokenFile = "/run/secrets/a";
        };
      } { });
    "tokenFile inside the Nix store" = rejected {
      accounts.a = (github "a") // {
        tokenFile = "${builtins.storeDir}/abc-secret";
      };
    } { };
    "two default accounts for one host" = rejected {
      accounts.a = (github "a") // {
        default = true;
      };
      accounts.b = (github "b") // {
        default = true;
      };
    } { };
    "duplicate rule names" = rejected {
      accounts.a = github "a";
      rules = [
        {
          path = "~/x/src";
          account = "a";
        }
        {
          path = "~/y/src";
          account = "a";
        }
      ];
    } { };
    "manageGit without programs.git" = rejected {
      manageGit = true;
    } { programs.git.enable = false; };
    "an account without provider or host" = rejected { accounts.a.login = "a"; } { };
  };
  failedEvalChecks = lib.attrNames (lib.filterAttrs (_: ok: !ok) evalChecks);

  sampleConfig =
    hmConfig
      {
        mutable = false;
        aliases = [ "gx" ];
        defaultAccount = "personal";
        helperFallback = "before";
        hosts.acme = {
          provider = "gitlab";
          webUrl = "https://gitlab.acme.example";
          sshHost = "ssh.acme.example:2222";
        };
        accounts = {
          personal = (github "farid") // {
            default = true;
            identity = "personal";
          };
          company = {
            host = "acme";
            login = "fmiah";
            tokenFile = "/run/secrets/gitlab-company";
            sshKey = "~/.ssh/gitx_company";
            default = true;
          };
        };
        identities.personal = {
          name = ''Farid "F" Miah'';
          email = "farid@users.example";
        };
        rules = [
          {
            path = "~/Developer/Company";
            account = "company";
          }
        ];
      }
      {
        programs.zsh.enable = true;
        programs.bash.enable = true;
      };
  sample = sampleConfig.config.xdg.configFile."gitx/declarative.config".source;
  homeFiles = sampleConfig.config.home-files;

  expected = pkgs.writeText "expected-declarative.config" ''
    [gitx]
    	alias = "gx"
    	defaultAccount = "personal"
    	helperFallback = "before"
    	mutable = false
    	schemaVersion = 1
    [host "acme"]
    	defaultAccount = "company"
    	provider = "gitlab"
    	sshHost = "ssh.acme.example:2222"
    	webUrl = "https://gitlab.acme.example"
    [host "github.com"]
    	defaultAccount = "personal"
    [account "company"]
    	host = "acme"
    	login = "fmiah"
    	sshKey = "~/.ssh/gitx_company"
    	tokenFile = "/run/secrets/gitlab-company"
    [account "personal"]
    	host = "github.com"
    	identity = "personal"
    	login = "farid"
    [identity "personal"]
    	email = "farid@users.example"
    	name = "Farid \"F\" Miah"
    [rule "Company"]
    	account = "company"
    	path = "~/Developer/Company"
  '';

  # gitx rejects it (unknown account), so the build must fail with its message.
  invalid = pkgs.testers.testBuildFailure (
    (hmConfig {
      accounts.a = github "a";
      rules = [
        {
          path = "~/x";
          account = "nobody";
        }
      ];
    } { }).config.xdg.configFile."gitx/declarative.config".source
  );
in
assert lib.assertMsg (failedEvalChecks == [ ])
  "programs.gitx accepted configurations it must reject: ${lib.concatStringsSep ", " failedEvalChecks}";
pkgs.runCommand "gitx-hm-module" { } ''
  diff -u ${expected} ${sample}
  # aliases are installed with the package and run gitx under their name
  ${sampleConfig.config.home.path}/bin/gx help | grep -F "Usage: gx [flags]"
  # the shell integrations are loaded and are valid shell code
  grep -F "shell init zsh" ${homeFiles}/.zshrc
  grep -F "shell init bash" ${homeFiles}/.bashrc
  export HOME=$TMPDIR GITX_CONFIG_DIR=$TMPDIR/gitx
  mkdir -p $GITX_CONFIG_DIR && cp ${sample} $GITX_CONFIG_DIR/declarative.config
  ${sampleConfig.config.home.path}/bin/gitx shell init zsh >zsh-init
  ${pkgs.zsh}/bin/zsh -n zsh-init
  grep -q '^gx() {' zsh-init
  ${sampleConfig.config.home.path}/bin/gitx shell init bash >bash-init
  ${pkgs.bash}/bin/bash -n bash-init
  grep -q "rule 'x' refers to unknown account 'nobody'" ${invalid}/testBuildFailure.log
  touch $out
''
