{
  description = "McScrobble: Apple Music scrobbler for Last.fm";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      devShells = forEachSystem (pkgs: {
        default =
          if pkgs.stdenv.hostPlatform.isDarwin then
            # The app needs Apple's SDKs (MusicKit, SwiftUI), which only Xcode ships, so on macOS
            # the shell keeps the system toolchain and checks that it is the pinned Xcode.
            pkgs.mkShellNoCC {
              shellHook = ''
                unset DEVELOPER_DIR SDKROOT
                wanted="$(cat ${./.xcode-version})"
                found="$(/usr/bin/xcodebuild -version 2>/dev/null | awk 'NR==1 { print $2 }')"
                if [ "$found" != "$wanted" ]; then
                  echo "warning: Xcode $wanted is pinned in .xcode-version, but xcodebuild is ''${found:-missing}" >&2
                fi
              '';
            }
          else
            pkgs.mkShell {
              packages = [
                pkgs.swift
                pkgs.swiftpm
              ];
            };
      });

      # `nix flake check` runs the ScrobbleCore tests in the Nix sandbox.
      checks = forEachSystem (
        pkgs:
        pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          scrobble-core-tests = pkgs.stdenv.mkDerivation {
            name = "scrobble-core-tests";
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.unions [
                ./Package.swift
                ./Sources
                ./Tests
              ];
            };
            nativeBuildInputs = [
              pkgs.swift
              pkgs.swiftpm
            ];
            buildPhase = ''
              export HOME="$TMPDIR"
              swift test --disable-sandbox
            '';
            installPhase = "touch $out";
          };
        }
      );
    };
}
