# lib.hostSecrets: the recipients it declares, what it refuses, and its commands on real keys.
{ pkgs, self, ... }:
let
  inherit (pkgs) lib;
  expect = import ./lib/expect.nix { inherit lib pkgs; };
  inherit (self.lib.hostSecrets) declare;
  throws = v: !(builtins.tryEval (builtins.deepSeq v v)).success;

  admin = "ssh-ed25519 AAAAadmin";
  one = declare {
    admins.alice = admin;
    hosts.web.identity = "age1web";
    secrets."secrets/token.age" = { };
  };
  two = declare {
    admins.alice = admin;
    hosts = {
      desk = {
        identity = "ssh-ed25519 AAAAdesk";
        identityFile = "hosts/desk/secrets/key.age";
        extraKeys = [ "ssh-ed25519 AAAAdeskhost" ];
      };
      lap = {
        identity = "ssh-ed25519 AAAAlap";
        identityFile = "hosts/lap/secrets/key.age";
      };
    };
    secrets = {
      "secrets/both.age" = { };
      "secrets/lap.age".hosts = [ "lap" ];
    };
  };

  facts = expect "host-secrets-rules" {
    "one host: the identity is for admins only" =
      one.rules == {
        "secrets/key.age".publicKeys = [ admin ];
        "secrets/token.age".publicKeys = [
          admin
          "age1web"
        ];
      };
    "two hosts: each secret goes to the hosts it names" =
      two.rules == {
        "hosts/desk/secrets/key.age".publicKeys = [ admin ];
        "hosts/lap/secrets/key.age".publicKeys = [ admin ];
        "secrets/both.age".publicKeys = [
          admin
          "ssh-ed25519 AAAAdesk"
          "ssh-ed25519 AAAAdeskhost"
          "ssh-ed25519 AAAAlap"
        ];
        "secrets/lap.age".publicKeys = [
          admin
          "ssh-ed25519 AAAAlap"
        ];
      };
    "two hosts with one identity are refused" =
      throws
        (declare {
          admins.alice = admin;
          hosts = {
            a = {
              identity = "age1same";
              identityFile = "a.age";
            };
            b = {
              identity = "age1same";
              identityFile = "b.age";
            };
          };
        }).rules;
    "an unknown host is refused" =
      throws
        (declare {
          admins.alice = admin;
          hosts.web.identity = "age1web";
          secrets."secrets/x.age".hosts = [ "wbe" ];
        }).rules;
  };

  # Throwaway keys (tests/fixtures/test-key.py).
  pub =
    name:
    lib.concatStringsSep " " (
      lib.take 2 (lib.splitString " " (lib.trim (builtins.readFile ./fixtures/${name}.pub)))
    );
  live =
    hosts:
    (declare {
      admins.alice = pub "admin";
      hosts = lib.genAttrs hosts (host: {
        identity = pub host;
        identityFile = "hosts/${host}/secrets/key.age";
      });
      secrets."secrets/shared.age" = { };
    }).tools
      pkgs;
  commands = hosts: lib.makeBinPath (live hosts).packages;
in
pkgs.runCommand "host-secrets"
  {
    nativeBuildInputs = [
      pkgs.gitMinimal
      (pkgs.python3.withPackages (ps: [ ps.cryptography ]))
      pkgs.rage
    ];
  }
  ''
      ln -s ${facts} rules
      export HOME=$PWD/home XDG_RUNTIME_DIR=$PWD/run REPO_ROOT=$PWD/repo
      mkdir -p $HOME/.ssh $XDG_RUNTIME_DIR $REPO_ROOT
      python3 ${./fixtures/test-key.py} admin > $HOME/.ssh/id_ed25519
    chmod 600 $HOME/.ssh/id_ed25519
      git init -q $REPO_ROOT
      one=${commands [ "desk" ]} both=${
        commands [
          "desk"
          "lap"
        ]
      }
      old=$PATH

      # An identity only the admin can open, whose public half is what the command printed.
      PATH=$one:$old new-host-identity desk > printed
      rage -d -i $HOME/.ssh/id_ed25519 $REPO_ROOT/hosts/desk/secrets/key.age > identity
      chmod 600 identity
      [ "$(${pkgs.openssh}/bin/ssh-keygen -y -f identity | cut -d' ' -f1,2)" = "$(cat printed)" ]
      if PATH=$one:$old new-host-identity nobody; then echo "accepted an unknown host" >&2; exit 1; fi

      # A secret written through a pipe, in a repository with several secret directories.
      mkdir -p $REPO_ROOT/secrets
      printf hunter2 | PATH=$one:$old edit-secret secrets/shared
      [ "$(rage -d -i $HOME/.ssh/id_ed25519 $REPO_ROOT/secrets/shared.age)" = hunter2 ]

      # A host is added: the check notices until the secret is encrypted to it.
      PATH=$both:$old new-host-identity lap > /dev/null
      if PATH=$both:$old check-secrets 2> drift; then echo "drift was not noticed" >&2; exit 1; fi
      grep -q 'not encrypted to 1 declared recipient' drift
      PATH=$both:$old rekey-secrets
      PATH=$both:$old check-secrets
        cp rules $out
  ''
