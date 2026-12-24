# lib.hostSecrets: who can decrypt what in a host repository, declared once.
#
# Replaces a hand-kept `secrets.nix`. The commands are nix-devops' own
# (lib.secrets.tools); this only describes hosts to them.
#
#   secrets = nixos-common.lib.hostSecrets.declare {
#     admins.alice = "ssh-ed25519 AAAA…";
#     hosts.web.identity = "ssh-ed25519 AAAA…";
#     secrets."secrets/token.age" = { };
#   };
#
#   secrets.rules         what secrets.nix held: { "<path>".publicKeys = [ … ]; }
#   secrets.tools pkgs    { packages, scripts, check }
{ lib, nix-devops }:
let
  inherit (lib) attrNames attrValues concatMap;

  # agenix wants bare keys; a comment names the key in the drift check's messages.
  label = name: key: if lib.length (lib.splitString " " key) == 2 then "${key} ${name}" else key;
in
{
  declare =
    {
      # name -> public key: the people, who can decrypt everything.
      admins,
      # name -> {
      #   identity      public half of the host's /etc/agenix/key
      #   identityFile  its private half, encrypted to the admins only, for the installer.
      #                 null where the repository does not hold it.
      #   extraKeys     further keys of the same machine, such as its SSH host key
      # }
      hosts,
      # path -> { hosts ? every host }, by name
      secrets ? { },
      # The name the commands use for this repository in messages.
      name ? "host",
    }:
    let
      hostsFull = lib.mapAttrs (
        _: host:
        {
          identityFile = "secrets/key.age";
          extraKeys = [ ];
        }
        // host
      ) hosts;

      adminKeys = lib.mapAttrsToList label admins;
      hostKeys =
        host:
        let
          h = hostsFull.${host} or (throw "hostSecrets: no host named ${host}");
        in
        [ (label host h.identity) ] ++ map (label host) h.extraKeys;

      # A shared identity means one machine's disk decrypts the other's secrets.
      identities = concatMap (host: map (key: { inherit host key; }) (hostKeys host)) (attrNames hosts);
      bare = key: lib.concatStringsSep " " (lib.take 2 (lib.splitString " " key));
      shared = lib.filterAttrs (_: uses: lib.length uses > 1) (lib.groupBy (x: bare x.key) identities);
      sharedText = lib.concatMapStringsSep "; " (uses: lib.concatMapStringsSep " and " (x: x.host) uses) (
        attrValues shared
      );

      identityFiles = lib.filter (f: f != null) (map (h: h.identityFile) (attrValues hostsFull));

      recipients =
        assert lib.assertMsg (shared == { })
          "hostSecrets: these hosts share an identity, so each can decrypt the other's secrets: ${sharedText}";
        assert lib.assertMsg (lib.allUnique identityFiles)
          "hostSecrets: two hosts name the same identityFile. Give each its own.";
        lib.genAttrs identityFiles (_: adminKeys)
        // lib.mapAttrs (
          _: secret: adminKeys ++ concatMap hostKeys (secret.hosts or (attrNames hosts))
        ) secrets;

      # nix-devops names a secret relative to one directory. Where a repository has several,
      # that is the root, and it then needs the leading "./" in the paths too.
      relDir = if lib.all (lib.hasPrefix "secrets/") (attrNames recipients) then "secrets" else ".";
      relPath = path: if relDir == "." then "./${path}" else path;
    in
    {
      rules = lib.mapAttrs (_: publicKeys: { publicKeys = map bare publicKeys; }) recipients;

      tools =
        pkgs:
        let
          tools = nix-devops.lib.secrets.tools {
            inherit pkgs;
            label = name;
            optionPath = "hostSecrets";
            restoreCommand = "";
            bucketExample = "";
            verifyListing = "";
            cfg = {
              enable = true;
              inherit relDir;
              declared = lib.mapAttrsToList (path: publicKeys: {
                relPath = relPath path;
                inherit publicKeys;
                format = "raw";
                var = path;
              }) recipients;
            };
          };

          # An SSH key and not an age one: only an SSH recipient leaves a tag in the file,
          # which is what lets the drift check see that a secret really is encrypted to it.
          newIdentity = pkgs.writeShellApplication {
            name = "new-host-identity";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.openssh
              pkgs.rage
            ];
            text = ''
              case "''${1:-}" in
              ${lib.concatStrings (
                lib.mapAttrsToList (
                  host: h:
                  lib.optionalString (h.identityFile != null) ''
                    ${lib.escapeShellArg host}) out=${lib.escapeShellArg h.identityFile} ;;
                  ''
                ) hostsFull
              )}
              *)
                echo "Usage: new-host-identity <host>" >&2
                echo "Replaces the identity of one of: ${toString (attrNames hosts)}" >&2
                exit 2
                ;;
              esac
              cd "''${REPO_ROOT:?run this from the dev shell}"
              # In RAM: the private half must never reach a disk unencrypted.
              work=$(mktemp -d -p "''${XDG_RUNTIME_DIR:-/dev/shm}")
              trap 'rm -rf "$work"' EXIT
              ssh-keygen -q -t ed25519 -N "" -C "$1" -f "$work/key"
              mkdir -p "$(dirname "$out")"
              rage --encrypt ${
                lib.concatMapStringsSep " " (key: "-r ${lib.escapeShellArg (bare key)}") adminKeys
              } -o "$work/key.age" "$work/key"
              cp "$work/key.age" "$out"
              echo "Wrote $out. In the flake, set hosts.$1.identity to:" >&2
              cut -d' ' -f1,2 "$work/key.pub"
              echo "Then run rekey-secrets, while your own key still decrypts them." >&2
            '';
          };
        in
        {
          packages =
            tools.packages
            ++ [ newIdentity ]
            ++ lib.mapAttrsToList (cmd: script: pkgs.writeShellScriptBin cmd script.exec) (tools.scripts { });

          # Every declared secret exists and is encrypted to its declared recipients. No key needed.
          check =
            src:
            pkgs.runCommand "${name}-secrets" { } ''
              ${lib.getExe tools.agecheck} check ${tools.rulesJSON} --root ${src}
              touch $out
            '';
        };
    };
}
