# Self-hosted LiveSync connection per vault. The plugin owns its data.json, so it is
# only seeded once from its secrets. Customization Sync is on so the phone (not
# Nix-managed) can pull plugins and settings the Nix hosts publish. The phone
# must use the same E2EE and path-obfuscation settings as the seed.
{
  flake.modules.homeManager.obsidian-livesync = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.fireproof) hostname;
    vaultCfg = config.programs.obsidian.vaults;
    vaults = lib.attrNames vaultCfg;

    # The homelab declares the same file under the same name: modules/homelab/obsidian-sync/default.nix.
    passwordSecret = "obsidian-livesync-${hostname}";
    passwordPath = config.age.secrets.${passwordSecret}.path;
    passphrasePath = config.age.secrets.obsidian-livesync-passphrase.path;
    serverUri = "https://obsidian.${config.fireproof.homelab.domain}";

    settings = ''
      {
        remoteType: "",
        couchDB_URI: $uri,
        couchDB_USER: $user,
        couchDB_PASSWORD: ($password | rtrimstr("\n")),
        couchDB_DBNAME: $db,
        encrypt: true,
        passphrase: ($passphrase | rtrimstr("\n")),
        usePathObfuscation: true,
        deviceAndVaultName: $user,
        syncInternalFiles: false,
        # Customization Sync; on a Nix host what it applies is reset at the next login (writable-configs), so only the phone pulls.
        usePluginSync: true,
        usePluginSyncV2: true,
        # PREFERRED_SETTING_SELF_HOSTED: the wizard applies it to new vaults, but a flat seed is migrated as an old one.
        syncMaxSizeInMB: 50,
        customChunkSize: 60,
        sendChunksBulkMaxSize: 1,
        concurrencyOfReadChunksOnline: 30,
        minimumIntervalOfReadChunksOnline: 25,
        chunkSplitterVersion: "v3-rabin-karp",
        handleFilenameCaseSensitive: false,
        E2EEAlgorithm: "v2",
        # The "LiveSync" sync-mode preset.
        liveSync: true,
        batchSave: false,
        periodicReplication: false,
        syncOnSave: false,
        syncOnEditorSave: false,
        syncOnStart: false,
        syncOnFileOpen: false,
        syncAfterMerge: false
      }
    '';

    # Writes the pre-1.0 flat settings for the plugin to migrate. Only when absent:
    # the plugin owns data.json after that; delete it to reseed after a password change.
    seed = pkgs.writeShellApplication {
      name = "obsidian-livesync-seed";
      runtimeInputs = [pkgs.jq pkgs.coreutils];
      text = ''
        ${lib.concatMapStrings (vault: ''
            vault=${vault}
            file="$HOME/${vaultCfg.${vault}.target}/.obsidian/plugins/obsidian-livesync/data.json"
            if [ ! -e "$file" ]; then
              if [ ! -r "${passwordPath}" ] || [ ! -r "${passphrasePath}" ]; then
                echo "obsidian-livesync-seed: secrets not decrypted yet; rerun obsidian-livesync-seed after login" >&2
                exit 0
              fi
              mkdir -p "$(dirname "$file")"
              jq -n \
                --arg uri ${serverUri} \
                --arg user ${hostname} \
                --arg db "$vault" \
                --rawfile password "${passwordPath}" \
                --rawfile passphrase "${passphrasePath}" \
                ${lib.escapeShellArg settings} >"$file"
              chmod 600 "$file"
              echo "obsidian-livesync-seed: wrote $file"
            fi
          '')
          vaults}
      '';
    };
  in {
    config = lib.mkIf config.fireproof.desktop.obsidian-livesync.enable {
      # Per-device CouchDB login; the homelab provisions the same file as this device's user.
      age.secrets.${passwordSecret} = {
        # The one path into another module: the server owns the list of devices.
        file = ../../homelab/obsidian-sync/devices + "/${passwordSecret}.age";
        description = "LiveSync CouchDB password of ${hostname}";
        issuer = "in-house";
        roll = "auto";
        generate = "{password}";
      };
      # LiveSync's end-to-end encryption passphrase, shared by every device; the server never sees it.
      # No `generate`: `just secret rotate` would change this file and no device's vault.
      age.secrets.obsidian-livesync-passphrase = {
        file = ./obsidian-livesync-passphrase.age;
        description = "LiveSync end-to-end encryption passphrase";
        issuer = "in-house (by hand)";
        roll = "manual";
        flags = ["stateful"];
      };

      # After reloadSystemd so the first switch has age-secrets.service already decrypted.
      home.activation.obsidianLivesyncSeed = lib.hm.dag.entryAfter ["writeBoundary" "reloadSystemd"] ''
        run ${lib.getExe seed}
      '';

      home.packages = [
        seed
        (pkgs.writeShellApplication {
          name = "obsidian-livesync-creds";
          text = ''
            echo "Server URI:  ${serverUri}"
            echo "Username:    ${hostname}"
            echo "Password:    $(tr -d '\n' <"${passwordPath}")"
            echo "Databases:   ${lib.concatStringsSep ", " vaults} (one per vault)"
            echo "Passphrase:  $(tr -d '\n' <"${passphrasePath}")"
          '';
        })
      ];
    };
  };
}
