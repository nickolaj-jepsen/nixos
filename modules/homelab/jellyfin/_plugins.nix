# Versions and checksums from:
# https://repo.jellyfin.org/files/plugin/manifest.json
# https://raw.githubusercontent.com/intro-skipper/manifest/main/12/manifest.json
{
  pkgs,
  lib,
  jellyfin,
}: let
  # Jellyfin compares four-part .NET versions; nixpkgs calls 12.4.0.0 "12.4".
  serverAbi = lib.concatStringsSep "." (lib.take 4 (lib.splitString "." jellyfin.version ++ ["0" "0" "0"]));
  mkPlugin = pin: let
    inherit (pin) name version guid targetAbi manifestMd5;
    zip = pkgs.fetchurl {inherit (pin) url hash;};
    meta =
      builtins.removeAttrs pin ["url" "hash" "manifestMd5"]
      // {
        status = "Active";
        autoUpdate = false;
      };
  in
    assert lib.assertMsg (lib.versionAtLeast serverAbi targetAbi) "${name} ${version} requires Jellyfin ${targetAbi}";
      pkgs.runCommandLocal "jellyfin-plugin-${lib.replaceStrings [" "] ["-"] name}-${version}" {
        nativeBuildInputs = [pkgs.jq pkgs.unzip];
      } ''
        echo "${manifestMd5}  ${zip}" | md5sum --check --strict --quiet
        unzip -q ${zip} -d "$out"

        # Only the official plugins bundle a manifest. Check it before replacing it.
        if [[ -e $out/meta.json ]]; then
          jq -e '[.guid, .version, .targetAbi] == ["${guid}", "${version}", "${targetAbi}"]' "$out/meta.json"
        fi
        install -m 0644 ${pkgs.writeText "meta.json" (builtins.toJSON meta)} "$out/meta.json"
      '';
in
  assert lib.assertMsg (lib.versionAtLeast pkgs.jellyfin-ffmpeg.version "7.1.3") "Intro Skipper needs jellyfin-ffmpeg >= 7.1.3 with chromaprint"; [
    (mkPlugin {
      name = "Intro Skipper";
      guid = "c83d86bb-a1e0-4c35-a113-e2101cf4ee6b";
      owner = "AbandonedCart, rlauuzo, jumoog (forked from ConfusedPolarBear)";
      category = "MoviesAndShows";
      version = "12.0.8.0";
      targetAbi = "12.4.0.0";
      timestamp = "2026-11-22T20:25:31Z";
      description = "Analyzes the audio of television episodes and detects introduction sequences.";
      url = "https://github.com/intro-skipper/intro-skipper/releases/download/12.0/v12.0.8.0/intro-skipper-v12.0.8.0.zip";
      hash = "sha256-qJjy5FGlQh4C0J77nBHX/jIm6hImBSYKPFeBHOAZY/8=";
      manifestMd5 = "50d6b8545de89fd48bdfc855d604cb2d";
    })

    (mkPlugin {
      name = "Playback Reporting";
      guid = "5c534381-91a3-43cb-907a-35aa02eb9d2c";
      owner = "jellyfin";
      category = "Administration";
      version = "19.0.0.0";
      targetAbi = "12.0.0.0";
      timestamp = "2026-09-08T02:38:36Z";
      description = "Collect and show user play statistics";
      url = "https://repo.jellyfin.org/files/plugin/playback-reporting/playback-reporting_19.0.0.0.zip";
      hash = "sha256-ZZn22EQG4XChdtUXfd6gSvaC3bLzT+lCQ5LyqBpREYA=";
      manifestMd5 = "d7b71b4e82c0cfa61c52eb333e19f179";
    })

    (mkPlugin {
      name = "TMDb Box Sets";
      guid = "bc4aad2e-d3d0-4725-a5e2-fd07949e5b42";
      owner = "jellyfin";
      category = "MoviesAndShows";
      version = "15.0.0.0";
      targetAbi = "12.1.0.0";
      timestamp = "2026-09-15T22:42:27Z";
      description = "Automatically create movie box sets based on TMDb collections";
      url = "https://repo.jellyfin.org/files/plugin/tmdb-box-sets/tmdb-box-sets_15.0.0.0.zip";
      hash = "sha256-oKhH86YvZ7dFU5qm4ml637sM++apAqMMuvdGKjnuopc=";
      manifestMd5 = "a09e829c3fd2cf088b323c807e8b4403";
    })

    (mkPlugin {
      name = "TheTVDB";
      guid = "a677c0da-fac5-4cde-941a-7134223f14c8";
      owner = "jellyfin";
      category = "MoviesAndShows";
      version = "24.0.0.0";
      targetAbi = "12.0.0.0";
      timestamp = "2026-09-09T22:18:22Z";
      description = "Get TV metadata from TheTvdb";
      url = "https://repo.jellyfin.org/files/plugin/thetvdb/thetvdb_24.0.0.0.zip";
      hash = "sha256-YwL7o4V73ejRht0Jn6wJykMkcEH1MaUooseIrdcKUxk=";
      manifestMd5 = "4ed207018366e6711ce6b5f440bcb18f";
    })

    (import ./_metrics.nix {inherit pkgs jellyfin serverAbi;})
  ]
