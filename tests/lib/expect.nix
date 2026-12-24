# Named facts about an evaluated configuration, as a check: { "what is true" = bool; }.
{ lib, pkgs }:
name: facts:
let
  wrong = lib.attrNames (lib.filterAttrs (_: ok: !ok) facts);
in
if wrong == [ ] then
  pkgs.writeText name (lib.concatLines (lib.attrNames facts))
else
  throw "${name}: not true:\n${lib.concatMapStrings (f: "  - ${f}\n") wrong}"
