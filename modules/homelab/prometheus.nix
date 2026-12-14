{
  # These exporters are scraped + remote_written to Grafana Cloud by Alloy; there is
  # no local Prometheus server.
  flake.modules.nixos.prometheus = {
    config,
    lib,
    pkgs,
    ...
  }: let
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
          extraFlags = [
            "--web.disable-exporter-metrics"
            "--collector.textfile.directory=/var/lib/node-exporter-textfile"
          ];
        };
        nginx = {
          enable = true;
          listenAddress = "127.0.0.1";
          scrapeUri = "http://127.0.0.1:8070/metrics";
        };
        postgres = {
          enable = true;
          listenAddress = "127.0.0.1";
          runAsLocalSuperUser = true;
        };
        smartctl = {
          enable = true;
          listenAddress = "127.0.0.1";
        };
        # Per-unit cgroup CPU/memory (node_exporter's systemd collector gives unit
        # *state* only). Feeds the Services dashboard's "top services by resource".
        systemd = {
          enable = true;
          listenAddress = "127.0.0.1";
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
