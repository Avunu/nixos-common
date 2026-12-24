# A check as `nix flake check` needs it: a derivation whose only contents are strings, so the
# evaluation behind it (whole NixOS systems) is garbage once its .drv path is known. Without
# this the peak grows with the number of checks: 57 GB in nixos-cluster-orchestration, where
# this comes from and is explained at length.
#
# `mk` is `_: <the check>`. Keep `summary` and `shape` apart: one `let` holding both would keep
# the check alive. The driver and nodes are evaluated again, only when asked for:
#   nix run .#checks.x86_64-linux.upgrade.driverInteractive
let
  summary =
    d:
    let
      s = {
        inherit (d)
          drvPath
          outPath
          name
          system
          ;
        outputs = d.outputs or [ "out" ];
      };
    in
    builtins.deepSeq s (
      if s.outputs == [ "out" ] then
        s
      else
        throw "detached-check: ${s.name} has outputs ${toString s.outputs}; only [ \"out\" ] is supported"
    );

  shape =
    mk: s:
    let
      self = {
        type = "derivation";
        inherit (s)
          drvPath
          outPath
          name
          system
          outputs
          ;
        outputName = "out";
        out = self;
        all = [ self ];
        # Evaluated again from scratch, only when asked for.
        inherit (mk null) driver driverInteractive nodes;
      };
    in
    self;
in
mk: shape mk (summary (mk null))
