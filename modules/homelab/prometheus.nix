{
  # These exporters are scraped + remote_written to Grafana Cloud by Alloy; there is
  # no local Prometheus server.
  flake.modules.nixos.prometheus = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    hasNvidia = lib.elem "nvidia" config.services.xserver.videoDrivers;
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # Drop-dir for node_exporter textfile gauges (restic freshness, cert
      # expiry). World-readable so the exporter reads what root writes.
      systemd.tmpfiles.rules = [
        "d /var/lib/node-exporter-textfile 0755 root root -"
      ];

      # All exporters bind loopback only; Alloy scrapes them from the same host.
      services.prometheus.exporters = {
        node = {
          enable = true;
          listenAddress = "127.0.0.1";
          enabledCollectors = ["systemd"];
          # Nothing reads these; with the rules in ../alloy they were most of 5,400 series.
          disabledCollectors = [
            "arp"
            "conntrack"
            "entropy"
            "netstat"
            "rapl"
            "schedstat"
            "selinux"
            "sockstat"
            "softnet"
            "thermal_zone"
            "timex"
            "udp_queues"
            "watchdog"
          ];
          extraFlags = [
            "--collector.netdev.device-exclude=^(veth.*|br-.*|docker.*|lo)$"
            "--collector.netclass.ignored-devices=^(veth.*|br-.*|docker.*|lo)$"
            # The subvolumes repeat /, and each repeat was one more disk-full alert.
            "--collector.filesystem.mount-points-exclude=^/(dev|proc|sys|run|home|nix|var/lib/docker)($|/)"
            "--web.disable-exporter-metrics"
            "--collector.textfile.directory=/var/lib/node-exporter-textfile"
          ];
        };
        nginx = {
          enable = true;
          listenAddress = "127.0.0.1";
          scrapeUri = "${cfg.internalStatus.baseUrl}/metrics";
        };
        postgres = {
          enable = true;
          listenAddress = "127.0.0.1";
          runAsLocalSuperUser = true;
          extraFlags = [
            "--no-collector.locks"
            "--no-collector.replication"
            "--no-collector.replication_slots"
            "--no-collector.stat_activity"
            "--no-collector.stat_archiver"
            "--no-collector.roles"
            "--no-collector.settings"
            "--no-collector.stat_bgwriter"
            "--no-collector.stat_user_tables"
            "--no-collector.statio_user_tables"
            "--no-collector.wal"
            "--collector.long_running_transactions"
          ];
        };
        smartctl = {
          enable = true;
          listenAddress = "127.0.0.1";
        };
        # Only for the DataPoolUnmounted alert: node_exporter's systemd collector skips
        # mounts. Unfiltered, this is ~11 series per unit, half of Grafana Cloud's free 10k.
        systemd = {
          enable = true;
          listenAddress = "127.0.0.1";
          extraFlags = ["--systemd.collector.unit-include=mnt-data.*[.]mount"];
        };
      };

      # Trickplay lives on the root SSD, not in the mergerfs library. Measure
      # once an hour rather than walking the preview tree on every scrape.
      systemd.services.jellyfin-storage = {
        serviceConfig = {
          Type = "oneshot";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateNetwork = true;
          CapabilityBoundingSet = ["CAP_DAC_READ_SEARCH"];
          ReadWritePaths = ["/var/lib/node-exporter-textfile"];
          Nice = 19;
          IOSchedulingClass = "idle";
        };
        script = ''
          dir=${config.services.jellyfin.dataDir}/data/trickplay
          out=/var/lib/node-exporter-textfile/jellyfin.prom
          size=0
          if [[ -d $dir ]]; then size=$(du -s -B1 -- "$dir"); fi
          # Restic can succeed on yesterday's files. Check each expected DB,
          # not just the newest one or the timestamp of the enclosing folder.
          snapshot() {
            local stamp=0
            if [[ -s /var/backup/jellyfin/$2 ]]; then
              stamp=$(stat -c %Y -- "/var/backup/jellyfin/$2")
            fi
            printf 'homelab_jellyfin_dump_timestamp_seconds{app="%s"} %s\n' "$1" "$stamp"
          }
          {
            printf 'homelab_jellyfin_trickplay_bytes %s\n' "''${size%%[[:space:]]*}"
            snapshot jellyfin jellyfin.db
            ${lib.optionalString config.fireproof.homelab.jellyfinPlugins.enable ''
            snapshot playback_reporting playback_reporting.db
            snapshot intro_skipper introskipper/introskipper-v2.db
          ''}
          } > "$out.tmp"
          mv "$out.tmp" "$out"
        '';
      };
      systemd.timers.jellyfin-storage = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "1h";
        };
      };

      # GPU gauges for the Jellyfin transcoding panels. nvidia-smi as a textfile
      # gauge rather than an nvml exporter: the GeForce card here does report
      # encoder/decoder utilisation, and this needs neither a port nor a
      # /dev/nvidia* grant. `encoder` is the one that moves during a transcode;
      # `gpu` only shows that the copy/graphics engines are busy.
      systemd.services.nvidia-gauge = lib.mkIf hasNvidia {
        description = "Write GPU utilisation gauges for node_exporter";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe (pkgs.writeShellApplication {
            name = "nvidia-gauge";
            runtimeInputs = [config.hardware.nvidia.package.bin pkgs.gawk pkgs.coreutils];
            text = ''
              dir=/var/lib/node-exporter-textfile
              out="$dir/nvidia.prom.tmp"
              # What this card reports: engine, NVENC and NVDEC utilisation, VRAM, temperature.
              # A field it does not report comes back [N/A] and is skipped, never emitted.
              if nvidia-smi \
                  --query-gpu=utilization.gpu,utilization.encoder,utilization.decoder,memory.used,memory.total,temperature.gpu \
                  --format=csv,noheader,nounits 2>/dev/null | awk -F', *' '
                    $1 ~ /^[0-9]/ { print "homelab_gpu_utilization_ratio " $1 / 100 }
                    $2 ~ /^[0-9]/ { print "homelab_gpu_encoder_utilization_ratio " $2 / 100 }
                    $3 ~ /^[0-9]/ { print "homelab_gpu_decoder_utilization_ratio " $3 / 100 }
                    $4 ~ /^[0-9]/ { print "homelab_gpu_memory_used_bytes " $4 * 1048576 }
                    $5 ~ /^[0-9]/ { print "homelab_gpu_memory_total_bytes " $5 * 1048576 }
                    $6 ~ /^[0-9]/ { print "homelab_gpu_temperature_celsius " $6 }
                  ' >"$out"; then
                mv "$out" "$dir/nvidia.prom"
              else
                # Unloaded driver: drop the series rather than serve the last reading.
                rm -f "$out" "$dir/nvidia.prom"
              fi
            '';
          });
        };
      };
      systemd.timers.nvidia-gauge = lib.mkIf hasNvidia {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "30s";
        };
      };
    };
  };
}
