# nixos-common

NixOS modules Avunu's machines share, and the installer that puts them on a disk, with the tests
that prove them. A project that uses one
tests that it is wired up, not that it works: that is done here.

```nix
inputs.nixos-common = {
  url = "github:Avunu/nixos-common/release";
  inputs.nixpkgs.follows = "nixpkgs";
};
# …
imports = [ inputs.nixos-common.nixosModules.default ];
nixosCommon.slim.enable = true;
```

`default` imports every module. Each does nothing until its `enable` is set, and sets defaults
only, so a host's own plain value wins.

| Module | What it does |
|---|---|
| `console` | A program on tty1 instead of a login prompt: btop (`monitor = true`), or one of your own, such as an installer. |
| `slim` | Drops NixOS defaults nothing here uses: the manual, logrotate, mdadm, unused filesystems and locales. One switch per item. |
| `firmware` | linux-firmware without the directories named in `exclude`: hundreds of megabytes of datacentre and phone hardware. |
| `mdns` | `<host>.local` names. Listens by default; `publish` also announces. |
| `nix` | Flakes, caches (Avunu's own with `caches.avunu`), weekly collection and deduplication, and builds that leave room for everything else (`memoryHigh`, `background`). |
| `devTools` | One set of developer tools, with direnv, and nix-ld with the libraries downloaded toolchains and browsers need. |
| `upgrade` | `system-upgrade`, by hand and on a timer, from a local flake or a repository. |

`nix`, `devTools` and `upgrade` are also in `darwinModules`, for Macs where the Determinate
installer owns Nix.

### Determinate Nix

A machine with the `nix` module runs Determinate Nix, which evaluates faster than NixOS' Nix. Its
module comes with this one, so a host must not import it too: NixOS then finds every option of it
declared twice. `nixosCommon.nix.determinate.enable = false` is NixOS' own Nix.

By itself Determinate evaluates on every core and starts with a large heap, which costs memory.
These settings hold it to two cores (`evalCores`) and a 32 MB start (`initialHeap`). They limit no
build. Evaluating a large Odoo dev shell just after a machine lost its store took 27 s and 1.7 GB,
against 49 s and 1.5 GB with NixOS' Nix; after that, 4 s and 0.9 GB against 10 s and 0.8 GB.

Determinate Nix is not in `cache.nixos.org`. Until a machine runs it, it needs another cache, or
its first switch compiles Nix. Give it one beforehand, or for that one command as `--option`s:

```nix
nix.settings = {
  extra-substituters = [ "https://install.determinate.systems" ];
  extra-trusted-public-keys = [
    "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
  ];
};
```

Determinate's daemon adds that cache itself, so later versions need nothing. A host on a version of
its own has an input for it, and `inputs.nixos-common.inputs.determinate.follows = "determinate"`.

## Encrypted disks and Secure Boot

`nixosModules.bootSecurity` gives a machine a disk that opens by itself on that machine, for its own
signed boot chain, and for nothing else. It is not in `default`, because it needs
[disko](https://github.com/nix-community/disko)'s module, which the host imports.

```nix
imports = [ inputs.disko.nixosModules.disko inputs.nixos-common.nixosModules.bootSecurity ];

nixosCommon.bootSecurity = {
  enable = true;
  identity.hash = "…";             # sha256 of the volume identity secret
  emergency.passwordHash = "$6$…"; # the initrd's emergency shell
  install = {                      # where the installer finds them; neither stays in the clear
    recoveryKeyFile = "/run/secrets-for-install/recovery-key";
    identitySecretFile = "/run/secrets-for-install/volume-identity";
  };
};

# In the disko layout, around the root filesystem, which also needs
# `postMountHook = config.nixosCommon.bootSecurity.install.rootHook`:
content = inputs.nixos-common.lib.disk.luks {
  inherit (config.nixosCommon.bootSecurity.install) leg;
  name = "crypt-root";
  content = { type = "btrfs"; … };
};
```

The layouts in `tests/boot/layouts` are complete examples: one disk with btrfs or f2fs, and a
mirrored ZFS pool (`zfs.pool`).

After the install, on the machine:

1. Put the firmware in Setup Mode and boot. The disk already opens by itself, but for *anything*
   booted on this machine.
2. `boot-seal enroll`, then reboot. Secure Boot now runs only what this machine signed. **Another
   operating system on it will no longer start.**
3. `boot-seal bind`. The disk now opens only for this boot chain. `boot-seal check` says whether
   the next boot will be unattended.

The boot tests here ran on this repository's own `nixpkgs`, `lanzaboote` and `disko`. A project
that takes those three from here (`nixpkgs.follows = "nixos-common/nixpkgs"`, and so on) runs what
was tested, and needs no boot tests of its own beyond its own additions. With other revisions, it does.

A firmware update can change what the TPM measures. That boot asks for the recovery key; then
`boot-seal bind --replace`, with the key on standard input.

What it does and does not protect:

| Someone has | They get |
|---|---|
| The disk alone, or a copy of it | Nothing readable |
| The whole machine, switched off | A machine that boots to its login screen. The disk opens before anyone logs in, so the login is what protects it |
| The disk, and puts back a changed one | A machine that refuses to boot a root that is not its own. Changing encrypted blocks at random is not detected |
| Root on the running machine | Everything |

Hibernation is not supported yet: `noresume` is always set.

## The installer

`lib.mkProject` turns a project's own options into its installer: a questionnaire, an unattended
and a guided ISO that install without a network, and a network install with nixos-anywhere.

```nix
ih = nixos-common.lib.mkProject {
  inherit nixpkgs self;
  system = "x86_64-linux";
  installModules = [ self.nixosModules.default ];
  flakeStyle = "local";
  upstream = "github:Owner/repo";
};
# …
inherit (ih) nixosConfigurations packages apps checks;
```

Then `nix run` asks the questions and builds an ISO or installs over SSH. `lib.mkHost` is the same
for machines that each have a repository of their own, which its installer creates.
[docs/installer.md](docs/installer.md) has every option.

The `offline-install-*` checks boot both ISOs in a VM without a network and install a small machine.
This was the repository nixos-install-helper; the functions and the `installHelper.*` options kept
their names, so moving is a change of input.

## Host secrets

`lib.hostSecrets.declare` replaces a hand-kept agenix `secrets.nix`:

```nix
secrets = nixos-common.lib.hostSecrets.declare {
  admins.alice = "ssh-ed25519 AAAA…";
  hosts.web.identity = "ssh-ed25519 AAAA…";   # /etc/agenix/key, public half
  secrets."secrets/github-token.age" = { };    # every host; or .hosts = [ "web" ]
};
devShells.x86_64-linux.default = pkgs.mkShell {
  packages = (secrets.tools pkgs).packages;
  shellHook = "export REPO_ROOT=$PWD";
};
checks.x86_64-linux.secrets = (secrets.tools pkgs).check self;
```

The shell has `edit-secret`, `rekey-secrets`, `check-secrets` and `new-host-identity <host>`. The
check needs no key, and fails when a secret is missing or not encrypted to someone declared.

Two hosts with one identity are refused, but only within one declaration: hosts in separate
repositories have to be compared by hand.

An `age1…` identity works, but leaves nothing in the file for the check to recognise.
`new-host-identity` makes SSH keys for that reason.

## An identity only the machine can use

agenix normally decrypts with a key file, and whoever copies the file has the secrets.
`sealedIdentity` keeps that key sealed by the machine's TPM, and the key is post-quantum:

```nix
imports = [ inputs.nixos-common.nixosModules.sealedIdentity ];   # brings agenix
nixosCommon.sealedIdentity.enable = true;
```

1. Deploy it. Nothing decrypts yet.
2. On the machine, as root: `age-identity new /var/lib/age-identity/identity.cred`. It prints an
   `age1pq1…` recipient and never overwrites an identity.
3. Encrypt the secrets to that recipient with `age` 1.3 or later, and deploy again.

It ties secrets to the machine, not to its system: anything booted on that machine can use it. So
keep it on an encrypted disk, with `bootSecurity`. A new mainboard or a cleared TPM needs a new
identity, so secrets must also be encrypted to a person's key.

`lib.hostSecrets` cannot be used with it yet: its commands use rage, which has no post-quantum keys.

## Working on it

```console
$ nix develop
$ nix fmt
$ nix build .#checks.x86_64-linux.upgrade -L     # one check
```

The security tests are run again with one protection removed at a time, to prove that the test notices:
`nix build .#legacyPackages.x86_64-linux.mutants.NAME -L`, or the `mutants` workflow for all of them.

Test a change in a consumer before releasing it with
`--override-input nixos-common path:/path/to/nixos-common`.

What only the checks need is an input of `dev/flake.nix`, not of `flake.nix`, so consumers do not
lock it. Commits follow [Conventional Commits](https://www.conventionalcommits.org): merging the
release pull request tags a version and moves the `release` branch.

nixpkgs moves every weekday. Dependabot's bump and the release merge themselves once every check
has passed (`tools/ci/merge.sh`). A release that changes boot security waits for a person, who builds
the mutants first. To hold any of them back, make its pull request a draft. Lanzaboote and agenix are
pinned by revision in `flake.nix` and move only by hand.
