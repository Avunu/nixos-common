# Changelog

## [2.0.0](https://github.com/Avunu/nixos-common/compare/v1.6.0...v2.0.0) (2027-01-02)


### ⚠ BREAKING CHANGES

* a host that imports Determinate's module itself has to drop that import, as its options are then declared twice. A machine that is not on Determinate yet needs https://install.determinate.systems among its caches before the switch, or it compiles Nix.
* nixosCommon.zswap is gone; use boot.zswap. Its defaults differ: a pool of 25% of RAM rather than 20%, and vm.swappiness left alone rather than set to 100. In the running kernel it applies a changed value one switch late, so reboot after a change.

### Features

* Determinate Nix by default, with its module included ([32ac3d3](https://github.com/Avunu/nixos-common/commit/32ac3d3c78ce1a4172d815ae03a201ca86d9944c))
* drop nixosCommon.zswap for NixOS' own boot.zswap ([#35](https://github.com/Avunu/nixos-common/issues/35)) ([f91881e](https://github.com/Avunu/nixos-common/commit/f91881ea804cd72e61541583c03af130c881671e))


### Bug Fixes

* **deps:** Bump nixpkgs ([#29](https://github.com/Avunu/nixos-common/issues/29)) ([ef161b2](https://github.com/Avunu/nixos-common/commit/ef161b279b18db75066017431e20740778c60b96))
* **deps:** Bump the host-repo-actions group ([#36](https://github.com/Avunu/nixos-common/issues/36)) ([b06c6ad](https://github.com/Avunu/nixos-common/commit/b06c6add004a194ca94ff5e6850e2646b57fda6d))

## [1.6.0](https://github.com/Avunu/nixos-common/compare/v1.5.2...v1.6.0) (2027-01-01)


### Features

* the installer, from nixos-install-helper ([#31](https://github.com/Avunu/nixos-common/issues/31)) ([cbd4184](https://github.com/Avunu/nixos-common/commit/cbd4184dcb67bf45c45ed246de34ee0d45ed4fb1))


### Bug Fixes

* **upgrade:** on a Mac, run the Nix that Determinate installed ([#30](https://github.com/Avunu/nixos-common/issues/30)) ([e7874c8](https://github.com/Avunu/nixos-common/commit/e7874c85df98bfd55e447a8c1d3194567180e203))

## [1.5.2](https://github.com/Avunu/nixos-common/compare/v1.5.1...v1.5.2) (2026-12-29)


### Bug Fixes

* **upgrade:** skipOnMetered no longer needs NetworkManager ([#26](https://github.com/Avunu/nixos-common/issues/26)) ([76e1df7](https://github.com/Avunu/nixos-common/commit/76e1df78449f389d1da2a8f8d34e59bc7001da81))

## [1.5.1](https://github.com/Avunu/nixos-common/compare/v1.5.0...v1.5.1) (2026-12-29)


### Performance Improvements

* **tests:** do not fsync the disks of VM tests ([#25](https://github.com/Avunu/nixos-common/issues/25)) ([60641c3](https://github.com/Avunu/nixos-common/commit/60641c3cf8266472a253a1b6672c63f317861058))

## [1.5.0](https://github.com/Avunu/nixos-common/compare/v1.4.1...v1.5.0) (2026-12-28)


### Features

* **nix:** a public binary cache for this repository ([#22](https://github.com/Avunu/nixos-common/issues/22)) ([f2deae3](https://github.com/Avunu/nixos-common/commit/f2deae30a02b4dd832ea853b649454168a6a6ec7))
* **zswap:** a switch applies new settings, without a reboot ([#23](https://github.com/Avunu/nixos-common/issues/23)) ([2138d37](https://github.com/Avunu/nixos-common/commit/2138d37723c2c634f1981a499d4e4e9f2335ae49))

## [1.4.1](https://github.com/Avunu/nixos-common/compare/v1.4.0...v1.4.1) (2026-12-28)


### Bug Fixes

* **deps:** Bump nixpkgs from `cdaea04` to `08188e7` in the nixpkgs group ([#20](https://github.com/Avunu/nixos-common/issues/20)) ([a04a215](https://github.com/Avunu/nixos-common/commit/a04a2157f5fe67e2b045d3892123edcc50973c06))

## [1.4.0](https://github.com/Avunu/nixos-common/compare/v1.3.1...v1.4.0) (2026-12-27)


### Features

* **nix:** Determinate Nix on NixOS, held to less memory ([#18](https://github.com/Avunu/nixos-common/issues/18)) ([c684517](https://github.com/Avunu/nixos-common/commit/c6845171f0975cb072a7bd15433d5ffbf837ca1a))

## [1.3.1](https://github.com/Avunu/nixos-common/compare/v1.3.0...v1.3.1) (2026-12-26)


### Bug Fixes

* **deps:** bump nixpkgs to 2026-12-24 ([#13](https://github.com/Avunu/nixos-common/issues/13)) ([2eb5027](https://github.com/Avunu/nixos-common/commit/2eb502770fd3cae832b140329ffc6a79f56768df))

## [1.3.0](https://github.com/Avunu/nixos-common/compare/v1.2.0...v1.3.0) (2026-12-25)


### Features

* an agenix identity sealed by the machine's TPM ([#11](https://github.com/Avunu/nixos-common/issues/11)) ([51b37ac](https://github.com/Avunu/nixos-common/commit/51b37aca4445097d045d5bea60f62e5d4b17a552))

## [1.2.0](https://github.com/Avunu/nixos-common/compare/v1.1.0...v1.2.0) (2026-12-25)


### Features

* disko is an input, so a consumer can follow what the boot tests ran on ([#9](https://github.com/Avunu/nixos-common/issues/9)) ([d8d0c39](https://github.com/Avunu/nixos-common/commit/d8d0c391c273ddf1cd8e65f3bc647f8da7e2664d))

## [1.1.0](https://github.com/Avunu/nixos-common/compare/v1.0.0...v1.1.0) (2026-12-24)


### Features

* Avunu's binary caches, and nix-ld libraries for downloaded toolchains ([#7](https://github.com/Avunu/nixos-common/issues/7)) ([ad796b4](https://github.com/Avunu/nixos-common/commit/ad796b43c95e61448bbc1eae542573b4e3375c4c))

## 1.0.0 (2026-12-24)


### Features

* a program on a virtual console instead of a login prompt ([#5](https://github.com/Avunu/nixos-common/issues/5)) ([bd3c76e](https://github.com/Avunu/nixos-common/commit/bd3c76ea3df6585b557ec7318b33910e1fbd83be))
* add the slim, mdns, nix, zswap, devTools, upgrade and hostSecrets modules ([#1](https://github.com/Avunu/nixos-common/issues/1)) ([636ed3b](https://github.com/Avunu/nixos-common/commit/636ed3b8597aa768f34e0f667daccadee8ae00b5))
* encrypted disks that unlock from the TPM, under Secure Boot ([#2](https://github.com/Avunu/nixos-common/issues/2)) ([91e8909](https://github.com/Avunu/nixos-common/commit/91e8909b9b2afcf2ad425baeeb8b42e387d4a0b0))
