{
  flake.modules.nixos.alloy = {
    config,
    lib,
    pkgs,
    ...
  }: let
    alloyConfig = ''
      // ── Metrics: scrape the local Prometheus exporters, remote_write to Grafana Cloud ──
      prometheus.scrape "node" {
        targets         = [{ __address__ = "127.0.0.1:9100" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.node.receiver]
      }

      prometheus.scrape "nginx" {
        targets         = [{ __address__ = "127.0.0.1:9113" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.nginx.receiver]
      }

      prometheus.scrape "postgres" {
        targets         = [{ __address__ = "127.0.0.1:9187" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.postgres.receiver]
      }

      prometheus.scrape "smartctl" {
        targets         = [{ __address__ = "127.0.0.1:9633" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.smartctl.receiver]
      }

      prometheus.scrape "systemd" {
        targets         = [{ __address__ = "127.0.0.1:9558" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.systemd.receiver]
      }

      prometheus.scrape "jellyfin" {
        targets         = [{ __address__ = "127.0.0.1:8096" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.jellyfin.receiver]
      }

      // Alloy's own health, and the counters that loki.process "journal" keeps.
      prometheus.scrape "alloy" {
        targets         = [{ __address__ = "127.0.0.1:12345" }]
        scrape_interval = "1m"
        forward_to      = [prometheus.relabel.alloy.receiver]
      }

      prometheus.relabel "alloy" {
        rule {
          source_labels = ["__name__"]
          regex         = "up|homelab_.*|alloy_resources_process_(cpu_seconds_total|resident_memory_bytes)|prometheus_remote_storage_(samples_failed_total|samples_pending)|prometheus_remote_write_wal_storage_active_series|loki_write_(sent_bytes_total|dropped_entries_total)"
          action        = "keep"
        }
        rule {
          regex  = "component_(id|path)|cluster_.*|host|service_name|url|endpoint|remote_name|tenant"
          action = "labeldrop"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      // The regex engine has no "all except", so wanted series are marked and the rest dropped.
      // What a new panel or alert reads must be let through here first.
      prometheus.relabel "node" {
        rule {
          source_labels = ["__name__"]
          regex         = "up|homelab_.*|node_(boot_time_seconds|btrfs_.*|filesystem_(avail|size|free)_bytes|filesystem_(device_error|readonly)|hwmon_temp_(celsius|crit_celsius)|load1|md_.*|network_(receive|transmit)_bytes_total|network_speed_bytes|pressure_.*|systemd_service_restart_total|systemd_timer_last_trigger_seconds|textfile_.*|uname_info|vmstat_(oom_kill|pswpin|pswpout))"
          target_label  = "__tmp_keep"
          replacement   = "1"
        }
        rule {
          source_labels = ["__name__"]
          regex         = "node_(cpu_seconds_total|cpu_core_throttles_total|disk_(info|read_bytes_total|written_bytes_total|reads_completed_total|writes_completed_total|read_time_seconds_total|write_time_seconds_total|io_time_seconds_total)|memory_(MemTotal|MemAvailable|MemFree|Cached|Buffers|Shmem|SwapTotal|SwapFree|Dirty)_bytes)"
          target_label  = "__tmp_keep"
          replacement   = "1"
        }
        rule {
          source_labels = ["__name__", "state"]
          regex         = "node_systemd_unit_state;failed"
          target_label  = "__tmp_keep"
          replacement   = "1"
        }
        // Oneshot jobs are "activating" while they run, the two simple ones "active".
        rule {
          source_labels = ["__name__", "state", "name"]
          regex         = "node_systemd_unit_state;(activating;(restic-backups-homelab|postgresqlBackup|media-integrity|media-restore-verify|nh-clean|fstrim)[.]service|active;(arr-health[.]timer|nix-optimise[.]service|btrfs-scrub@-[.]service))"
          target_label  = "__tmp_keep"
          replacement   = "1"
        }
        rule {
          source_labels = ["__name__", "name"]
          regex         = "node_systemd_timer_last_trigger_seconds;acme-.*"
          target_label  = "__tmp_keep"
          replacement   = ""
        }
        rule {
          source_labels = ["__tmp_keep"]
          regex         = "1"
          action        = "keep"
        }
        rule {
          regex  = "__tmp_keep"
          action = "labeldrop"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      prometheus.relabel "nginx" {
        rule {
          source_labels = ["__name__"]
          regex         = "up|nginx_(up|connections_active|http_requests_total)"
          action        = "keep"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      prometheus.relabel "postgres" {
        rule {
          source_labels = ["__name__"]
          regex         = "up|pg_(up|database_size_bytes|long_running_transactions.*|stat_database_(numbackends|xact_commit|deadlocks|temp_bytes))"
          action        = "keep"
        }
        rule {
          source_labels = ["datname"]
          regex         = "template[01]"
          action        = "drop"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      prometheus.relabel "smartctl" {
        rule {
          source_labels = ["__name__", "attribute_value_type", "attribute_name"]
          regex         = "(up|smartctl_device|smartctl_device_smart_status);;|smartctl_device_temperature;.*|smartctl_device_attribute;raw;(Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable|Reported_Uncorrect|UDMA_CRC_Error_Count|Media_Wearout_Indicator|Host_Writes_GiB|Power_On_Hours)"
          action        = "keep"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      prometheus.relabel "systemd" {
        rule {
          source_labels = ["__name__", "state"]
          regex         = "up;|systemd_unit_state;active"
          action        = "keep"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      // Drop the per-route HTTP histograms and runtime internals before remote_write.
      prometheus.relabel "jellyfin" {
        rule {
          source_labels = ["__name__"]
          regex         = "up|homelab_jellyfin_(streams|transcode_reasons)"
          action        = "keep"
        }
        forward_to = [prometheus.relabel.homelab.receiver]
      }

      prometheus.relabel "homelab" {
        rule {
          target_label = "instance"
          replacement  = "homelab"
        }
        forward_to = [prometheus.remote_write.grafana_cloud.receiver]
      }

      prometheus.remote_write "grafana_cloud" {
        endpoint {
          url = sys.env("PROM_URL")
          basic_auth {
            username = sys.env("PROM_USER")
            password = sys.env("PROM_TOKEN")
          }
        }
      }

      // ── Logs: ship the system journal to Grafana Cloud Loki ──
      loki.source.journal "system" {
        max_age       = "12h"
        labels        = { host = "homelab" }
        relabel_rules = loki.relabel.journal.rules
        forward_to    = [loki.process.journal.receiver]
      }

      // Log reads are limited to 100 times what is written, so what can be counted here is.
      loki.process "journal" {
        // The GPU timer runs twice a minute and was most of what systemd itself logs.
        stage.match {
          selector = "{unit=\"init.scope\"} |~ \"nvidia-gauge|Write GPU\""
          action   = "drop"
        }
        // A label for "this unit ended", so the job table reads those lines and not all of systemd's.
        stage.match {
          selector = "{unit=\"init.scope\"} !~ \"^(arr-health|nextcloud-cron|storage-status|zigbee2mqtt-watchdog)[.]service\""
          stage.regex { expression = "^[^ ]+[.]service: (?P<event>Consumed|Failed with result)" }
          stage.template {
            source   = "event"
            template = "{{ if .Value }}ended{{ end }}"
          }
          stage.labels { values = { event = "" } }
        }
        // Both sides of the ssh jail: attempts without a single Found means fail2ban is blind.
        stage.match {
          selector = "{unit=\"sshd.service\"} |= \"Invalid user\""
          stage.metrics {
            metric.counter {
              name              = "ssh_invalid_users_total"
              description       = "Login attempts for a user that does not exist"
              prefix            = "homelab_"
              match_all         = true
              action            = "inc"
              max_idle_duration = "720h"
            }
          }
        }
        stage.match {
          selector = "{unit=\"fail2ban.service\"} |~ \"[]] (Found|Ban) \""
          stage.regex { expression = "[[](?P<jail>[^]]+)[]] (?P<action>Found|Ban) " }
          stage.labels { values = { jail = "", action = "" } }
          stage.metrics {
            metric.counter {
              name              = "fail2ban_events_total"
              description       = "Addresses fail2ban saw (Found) and banned (Ban)"
              prefix            = "homelab_"
              match_all         = true
              action            = "inc"
              max_idle_duration = "720h"
            }
          }
          stage.label_drop { values = ["jail", "action"] }
        }
        forward_to = [loki.write.grafana_cloud.receiver]
      }

      // Rules only: __journal_* labels are visible to the source's relabel_rules, gone downstream.
      loki.relabel "journal" {
        forward_to = []
        // oci-containers run attached, so each container line arrives twice: via the journald log driver
        // (unit docker.service) and as the docker-<name> unit's stdout. Keep the unit copy; it also has docker CLI errors.
        rule {
          source_labels = ["__journal__systemd_unit", "__journal_container_name"]
          regex         = "docker\\.service;.+"
          action        = "drop"
        }
        rule {
          source_labels = ["__journal__systemd_unit"]
          target_label  = "unit"
        }
        rule {
          source_labels = ["__journal__systemd_unit"]
          regex         = "docker-(.+)\\.service"
          target_label  = "container"
          replacement   = "$1"
        }
      }

      // The nginx log of ../web-log.nix. Counters answer what they can; lines are for detail.
      loki.source.file "nginx" {
        targets    = [{ __path__ = "/var/log/nginx-shared/access.json" }]
        forward_to = [loki.process.nginx.receiver]
      }

      loki.process "nginx" {
        stage.json { expressions = { vhost = "", class = "", from = "", bytes = "", app_seconds = "" } }
        stage.label_drop { values = ["filename"] }
        stage.labels { values = { vhost = "" } }
        stage.metrics {
          metric.counter {
            name              = "sent_bytes_total"
            description       = "Body bytes sent by nginx"
            prefix            = "homelab_nginx_"
            source            = "bytes"
            action            = "add"
            max_idle_duration = "720h"
          }
          // Until the app answered. The full request time has the client's download in it.
          metric.histogram {
            name              = "app_seconds"
            description       = "Time until the app behind nginx answered"
            prefix            = "homelab_nginx_"
            source            = "app_seconds"
            buckets           = [0.1, 0.5, 2]
            max_idle_duration = "720h"
          }
        }
        stage.labels { values = { class = "", from = "" } }
        stage.metrics {
          metric.counter {
            name              = "requests_total"
            description       = "Requests to nginx"
            prefix            = "homelab_nginx_"
            match_all         = true
            action            = "inc"
            max_idle_duration = "720h"
          }
        }
        stage.label_drop { values = ["from"] }
        stage.match {
          selector = "{vhost=~\"attic[.].*\"} |= \"\\\"path\\\":\\\"narinfo\\\"\""
          stage.metrics {
            metric.counter {
              name              = "nix_cache_lookups_total"
              description       = "Nix cache lookups: 2xx is a hit, 4xx a miss"
              prefix            = "homelab_"
              match_all         = true
              action            = "inc"
              max_idle_duration = "720h"
            }
          }
        }
        // Two thirds of all lines, and already counted.
        stage.match {
          selector = "{vhost=~\"attic[.].*\", class=~\"[23]xx\"}"
          action   = "drop"
        }
        stage.static_labels { values = { job = "nginx", host = "homelab" } }
        forward_to = [loki.write.grafana_cloud.receiver]
      }

      loki.write "grafana_cloud" {
        endpoint {
          url = sys.env("LOKI_URL")
          basic_auth {
            username = sys.env("LOKI_USER")
            password = sys.env("LOKI_TOKEN")
          }
        }
      }
    '';
  in {
    config = lib.mkIf config.fireproof.homelab.enable {
      # One env-file holds both Grafana Cloud push credentials (PROM_* + LOKI_*).
      # Alloy runs as a DynamicUser, so it can't read a chown'd secret directly;
      # systemd reads this EnvironmentFile as root and the config references the
      # values via sys.env("…").
      age.secrets.grafana-cloud-env = {
        file = ./grafana-cloud-env.age;
        description = "Grafana Cloud push URLs, users and tokens";
        issuer = "Grafana Cloud";
        roll = "scriptable";
        restartServices = ["alloy"];
      };

      services.alloy = {
        enable = true;
        environmentFile = config.age.secrets.grafana-cloud-env.path;
      };

      # Alloy refuses a bad file only when it starts, after the switch.
      environment.etc."alloy/config.alloy".source = pkgs.runCommand "config.alloy" {config = alloyConfig;} ''
        printf '%s' "$config" >config.alloy
        ${lib.getExe config.services.alloy.package} validate config.alloy
        cp config.alloy $out
      '';
    };
  };
}
