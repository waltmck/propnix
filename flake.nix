{
  description = "propnix — reproducible Nix packaging of proprietary games/apps (GOG, MS Store) via wine (+FEX/ARM64EC on aarch64, native on x86_64), without muvm";

  # Keep the native runtime new enough to load the system graphics drivers: the host's Mesa 26.3 needs
  # GLIBC_2.43 symbols that the previous pin's glibc 2.42 lacked. This revision supplies glibc 2.44.
  # Re-verify the emulator builds and game startup when advancing the pin.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/619c39f6eac5d1ed6b8f073a9414baf7034b2356";

  outputs =
    { self, nixpkgs }:
    let
      lib = nixpkgs.lib;

      # aarch64-linux is the primary/tested host (wine + FEX + ARM64EC). x86_64-linux runs the SAME wine
      # source natively (no FEX); its emulator set is wired arch-aware in lib/default.nix. The x86_64 path
      # is structured + evaluates but is UNBUILT/UNTESTED so far (no x86_64 builder here).
      systems = [
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: lib.genAttrs systems f;

      # The propnix package set for a system — a lib.makeScope where callPackage wires every edge, branching
      # on the host arch for the emulator set. Memoised per system below.
      scopeFor =
        system:
        import ./lib {
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true; # proprietary payloads (allowSubstitutes=false; never public-cached)
          };
        };
      scopes = forAllSystems scopeFor;
    in
    {
      # Whole scope per system, for `nix build .#legacyPackages.<system>.<x>` and downstream reuse.
      legacyPackages = scopes;

      # Final outputs: `with propnix.packages.<system>; …` brings only games into scope.
      # No `default` — a game is chosen explicitly.
      packages = forAllSystems (system: scopes.${system}.games);

      # Components for development, debugging and reuse, separate from the game packages.
      devPackages = forAllSystems (
        system:
        let
          scope = scopes.${system};
          # Export every non-game derivation. Keep functions, registries and metadata in
          # legacyPackages; host-specific packages are already absent/null in the scope.
          direct = lib.filterAttrs (_: lib.isDerivation) (
            builtins.removeAttrs scope (builtins.attrNames scope.games)
          );
          # Keep the component list flat. Give each Windows process target its own discoverable
          # name while retaining the default-target aliases (dxvk, unityMono, etc.) in direct.
          windows = lib.concatMapAttrs (
            target: packages:
            lib.mapAttrs' (name: package: lib.nameValuePair "${name}-${target}" package) (
              lib.filterAttrs (_: lib.isDerivation) packages
            )
          ) scope.winPkgs;
          # Unity players are a version/variant registry rather than a single derivation. Export
          # every packaged player; their existing unfree metadata and cache policy still apply.
          players = lib.concatMapAttrs (
            target: _:
            lib.concatMapAttrs (
              version: variants:
              lib.mapAttrs' (
                variant: package:
                lib.nameValuePair "unityPlayer-${target}-${lib.replaceStrings [ "." ] [ "_" ] version}-${variant}" package
              ) variants
            ) scope.unityPlayer.${target}
          ) scope.unityPlayer.targets;
        in
        direct
        // windows
        // players
        // lib.optionalAttrs (scope ? fexInterpreter) {
          fex-linux = scope.fexInterpreter;
        }
      );

      # `nix run .#hollow-knight` on either host arch — emulation handled transparently below the launcher.
      # One app per auto-discovered game (`nix run .#<name>`), plus `nix run .#propnix -- cred …` / `-- pin …`.
      # No `default` — the flake default is blank.
      apps = forAllSystems (
        system:
        lib.mapAttrs (_: pkg: {
          type = "app";
          program = lib.getExe pkg;
        }) scopes.${system}.games
        // {
          propnix = {
            type = "app";
            program = lib.getExe scopes.${system}.propnix-cli;
          };
        }
      );

      # `nix flake check` gates: the STANDING config-resolution matrix + guard tests (pure eval — pins every
      # game's (fetcher, platform, backend) triple under the default config, the preferredFetchers guards,
      # and that no game silently defines a fetcher quality-exception). See lib/tests/resolution.nix.
      # (NB: `nix flake check` also force-evals packages.*, so the meta.broken titles still fail it there —
      # pre-existing, by design: broken games eval but refuse drvPath.)
      checks = forAllSystems (system: {
        config-resolution = import ./lib/tests/resolution.nix {
          inherit lib;
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };
        };
        # The CLI's own unit tests, which `doCheck` runs as part of its build: NAR serialization against
        # vectors taken from `nix hash path`, the versions.json rewriter (minimal diffs, JSON types
        # preserved, all-or-nothing transactions), the ordered prefetcher, and the Steam manifest /
        # credential decoders. Pure and offline — no network, no credentials.
        cli-tests = scopes.${system}.propnix-cli;
      });

      # CI-ONLY (non-standard output): the exhaustive pinned (game × fetcher × emulatedPlatform) eval
      # matrix, driven one-`nix eval`-process-per-target by ci/eval-matrix.sh (.github/workflows/eval.yml)
      # so an infinite recursion in one combo can't mask the rest. Instantiated with allowBroken — a
      # meta.broken title must still EVALUATE (broken refuses building, never enumeration); that's why
      # this doesn't reuse `scopes` above. It also re-exports `games` from that same allowBroken scope,
      # which is what ci/pin-refresh.sh validates a rewritten versions.json through — forcing a broken
      # package's drvPath via `legacyPackages` throws, and would revert such a game's pin every week.
      # See lib/tests/eval-matrix.nix.
      ci = forAllSystems (
        system:
        import ./lib/tests/eval-matrix.nix {
          inherit lib;
          pkgs = import nixpkgs {
            inherit system;
            config = {
              allowUnfree = true;
              allowBroken = true;
            };
          };
        }
      );

      # Arch-agnostic launcher-contract helpers (pure lib / data), usable without picking a system. The
      # arch-specific builders (mkWineApp, the fetchers, …) live under legacyPackages.<system>.
      lib = {
        inherit (import ./lib/sealing.nix { inherit lib; })
          mkSeal
          flattenTuning
          defaultScrub
          ;
        # Instantiate a CONFIGURED propnix scope, nixpkgs-style — the consumer-facing entry for the
        # instantiation config (legacyPackages above carries the DEFAULT config):
        #   (propnix.lib.mkScope { inherit pkgs; config.preferredFetchers = [ "steam" "gog" ]; }).hollow-knight
        # An existing scope can equivalently be re-based:
        #   scope.overrideScope (final: prev: { propnixConfig.preferredFetchers = [ … ]; })
        mkScope =
          {
            pkgs,
            config ? { },
          }:
          import ./lib { inherit pkgs config; };
      };

      # Host wiring: `services.propnix.enable` binds the credential dir into the build sandbox, loads
      # ntsync, trusts the cachix, and installs the `propnix` CLI. Arch-agnostic; adds no game packages.
      # Takes `self` so the CLI it installs comes from the pinned nixpkgs above. See nixos/propnix.nix.
      nixosModules = rec {
        propnix = import ./nixos/propnix.nix { inherit self; };
        default = propnix;
      };
    };
}
