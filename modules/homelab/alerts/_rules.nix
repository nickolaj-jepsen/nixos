# The homelab's Grafana Cloud alert rules. `just alerts` compares them with
# what is live, `just alerts push` makes Grafana match. The uid ties a rule to its history: keep it.
# `panel` is the dashboard and panel id that explains the rule; the alert links to it.
# A rule fires when `expr` is `above` (0 when neither is given) or `below` a value for as long as `for`.
{thresholds}: let
  inherit (thresholds) backupStaleHours diskWarnPercent diskFullPercent;
  hour = 3600;
  day = 24 * hour;

  # Units whose failure has a rule of its own below; ServiceDown takes all the others.
  ownRule = {
    dump = "postgresqlBackup.service|mysql-backup.service|hass-db-backup.service";
    scrub = "btrfs-scrub.*";
    restic = "restic-backups-homelab.service";
    recyclarr = "recyclarr.service";
    arrDump = "arr-db-dump.service";
    restoreTest = "media-restore-verify.service";
    mediaScan = "(media-integrity|subtitle-coverage|jellyfin-storage)[.]service";
  };
in {
  HostRaidFailure = {
    uid = "aejsz37qycoaoc";
    severity = "urgent";
    panel = "hl-storage/3";
    expr = "max by (device, instance) ({__name__=~\"node_md_degraded|node_md_disks\", instance=\"homelab\", state=~\"failed|\"})";
    for = "1m";
    window = 3600;
    summary = "Host software RAID degraded or disk failed (instance {{ $labels.instance }})";
    description = ''
      MD RAID array {{ $labels.device }} on {{ $labels.instance }} is degraded or has a failed member. After a reboot a dead member is simply missing (active=1, failed=0), so node_md_degraded is what catches it.
        VALUE = {{ $value }}
        LABELS = {{ $labels }}'';
  };

  HostDownHomelab = {
    uid = "fejt006gn8ni8e";
    severity = "urgent";
    panel = "hl-home/2";
    expr = "absent(up{instance=\"homelab\"}) or vector(0)";
    for = "10m";
    noData = "Alerting";
    summary = "Homelab server is down";
  };

  # HostDownHomelab needs ten minutes of silence, and a reset is over in two.
  HostRebooted = {
    uid = "homelab-host-rebooted";
    severity = "info";
    panel = "hl-home/2";
    expr = "time() - max(node_boot_time_seconds{instance=\"homelab\"})";
    below = 1800;
    for = "1m";
    summary = "The homelab has rebooted";
    description = "If nobody asked for it, journalctl -b -1 -e on homelab shows what ran last. A power cut or hardware reset leaves no message there.";
  };

  # The only check from outside: metrics are pushed out, so HostDownHomelab stays green without inbound traffic.
  # Compatible while only Nextcloud exists; once Kanidm and PDS probes are added, fires only when all core probes fail.
  SitesUnreachable = {
    uid = "homelab-sites-unreachable";
    severity = "urgent";
    panel = "hl-sites/1";
    # Two runs of the five-minute probe, so a single failed one does not count.
    expr = "max(max_over_time(probe_success{job=~\"Nextcloud|Kanidm|PDS\"}[11m]))";
    below = 1;
    for = "5m";
    window = 900;
    summary = "The homelab cannot be reached from the internet";
    description = "No core external probe (Nextcloud, Kanidm, PDS) answers from outside. Check the router's port forward, DNS and nginx.";
  };

  ExternalSiteDown = {
    uid = "homelab-external-site-down";
    severity = "info";
    panel = "hl-sites/1";
    expr = "min by (job) (max_over_time(probe_success[11m]))";
    below = 1;
    for = "5m";
    window = 900;
    summary = "{{ $labels.job }} cannot be reached from outside";
    description = "The Grafana Cloud synthetic probe for {{ $labels.job }} failed for two consecutive runs. If SitesUnreachable is not firing, check this service and its nginx vhost.";
  };

  SiteFailing = {
    uid = "homelab-site-failing";
    severity = "info";
    panel = "hl-sites/3";
    expr = "sum by (vhost) (increase(homelab_nginx_requests_total{instance=\"homelab\",class=\"5xx\"}[15m])) / sum by (vhost) (increase(homelab_nginx_requests_total{instance=\"homelab\"}[15m]))";
    above = 0.5;
    for = "15m";
    window = 900;
    summary = "{{ $labels.vhost }} answers mostly with errors";
    description = "More than half of its requests got a 5xx. A 502 means the app behind nginx is not listening; its unit can still be active.";
  };

  # The rules treat missing data as fine, so a dead exporter would keep its own ones green.
  MetricsTargetDown = {
    uid = "homelab-metrics-target-down";
    severity = "info";
    panel = "hl-home/8";
    expr = "up{instance=\"homelab\"}";
    below = 1;
    for = "10m";
    summary = "No metrics from {{ $labels.job }}";
    description = "Alloy cannot scrape this target, so alerts that read its metrics cannot fire. Check the exporter's unit on homelab.";
  };

  GrafanaSeriesNearLimit = {
    uid = "grafana-series-near-limit";
    severity = "info";
    panel = "hl-home/6";
    source = "usage";
    expr = "max(grafanacloud_instance_active_series)";
    # Our own ceiling: about three times what is sent, and time to react before 10,000.
    above = 7500;
    for = "1h";
    summary = "More metric series than expected (10,000 are free)";
    description = ''
      Find what grew with: topk(20, count by (__name__, job) ({__name__!=""}))
        active series = {{ $value }}'';
  };

  HostFilesystemDeviceError = {
    uid = "dejt0clz9up6of";
    severity = "info";
    panel = "hl-storage/3";
    expr = "node_filesystem_device_error{fstype!~\"^(fuse.*|tmpfs|cifs|nfs)\"}";
    for = "1m";
    summary = "Host filesystem device error (instance {{ $labels.instance }})";
    description = ''
      Error stat-ing the {{ $labels.mountpoint }} filesystem
        VALUE = {{ $value }}
        LABELS = {{ $labels }}'';
  };

  HostOomKillDetected = {
    uid = "cejt0m7nhi3nkb";
    severity = "info";
    panel = "hl-machine/10";
    expr = "increase(node_vmstat_oom_kill[15m])";
    for = "1m";
    window = 900;
    summary = "Host OOM kill detected (instance {{ $labels.instance }})";
    description = ''
      OOM kill detected
        VALUE = {{ $value }}
        LABELS = {{ $labels }}'';
  };

  HostOutOfDiskSpace = {
    uid = "eejt26pi3cem8a";
    severity = "urgent";
    panel = "hl-storage/10";
    expr = "node_filesystem_avail_bytes{fstype!~\"^(fuse.*|tmpfs|cifs|nfs)\"} / node_filesystem_size_bytes < 1 and on (instance, device, mountpoint) node_filesystem_readonly == 0";
    below = (100 - diskFullPercent) / 100.0;
    for = "1m";
    summary = "Host out of disk space (instance {{ $labels.instance }})";
    description = ''
      Disk is almost full (< ${toString (100 - diskFullPercent)}% left)
        VALUE = {{ $value }}
        LABELS = {{ $labels }}'';
  };

  HostBtrfsDeviceErrors = {
    uid = "afppf4li0w9hcd";
    severity = "urgent";
    panel = "hl-storage/3";
    expr = "increase(node_btrfs_device_errors_total[1h])";
    for = "5m";
    window = 3600;
    summary = "Btrfs device errors (instance {{ $labels.instance }})";
    description = ''
      btrfs device {{ $labels.device }} reported {{ $labels.type }} errors in the last hour
        VALUE = {{ $value }}'';
  };

  HostDiskFilling = {
    uid = "ffppf4yck3egwe";
    severity = "info";
    panel = "hl-storage/10";
    expr = "node_filesystem_avail_bytes{fstype!~\"^(fuse.*|tmpfs|cifs|nfs)\"} / node_filesystem_size_bytes < 1 and on (instance, device, mountpoint) node_filesystem_readonly == 0";
    below = (100 - diskWarnPercent) / 100.0;
    for = "15m";
    summary = "Host disk filling (instance {{ $labels.instance }})";
    description = ''
      Disk usage above ${toString diskWarnPercent}% (< ${toString (100 - diskWarnPercent)}% free) on {{ $labels.mountpoint }}
        VALUE = {{ $value }}
        LABELS = {{ $labels }}'';
  };

  CertExpiringSoon = {
    uid = "bfppf5axq68sgd";
    severity = "info";
    panel = "hl-home/2";
    # The gauge reads every configured cert on disk; the probe sees the one Nextcloud really serves.
    expr = "(homelab_cert_expiry_timestamp_seconds or label_replace(probe_ssl_earliest_cert_expiry, \"domain\", \"$1\", \"instance\", \"https?://([^/]+).*\")) - time()";
    below = 14 * day;
    for = "1h";
    summary = "TLS cert expiring within 14d ({{ $labels.domain }})";
    description = ''
      Certificate for {{ $labels.domain }} (job {{ $labels.job }}) expires in less than 14 days. Check its acme-*.service journal on homelab.
        VALUE (seconds left) = {{ $value }}'';
  };

  DumpBackupFailed = {
    uid = "bfppf5mlvlekge";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "node_systemd_unit_state{name=~\"${ownRule.dump}\",state=\"failed\"}";
    for = "5m";
    summary = "Pre-backup dump failed ({{ $labels.name }})";
    description = ''
      {{ $labels.name }} on {{ $labels.instance }} is in failed state. restic only Wants= the dumps, so the snapshot still ran with the previous dump.
        VALUE = {{ $value }}'';
  };

  BtrfsScrubFailed = {
    uid = "afppf5xk0kmpsf";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "node_systemd_unit_state{name=~\"${ownRule.scrub}\",state=\"failed\"}";
    for = "5m";
    summary = "Btrfs scrub failed ({{ $labels.name }})";
    description = ''
      {{ $labels.name }} on {{ $labels.instance }} is in failed state
        VALUE = {{ $value }}'';
  };

  ServiceDown = {
    uid = "cfppfcp0ct2wwd";
    severity = "info";
    panel = "hl-home/3";
    expr = "node_systemd_unit_state{state=\"failed\",name!~\"${builtins.concatStringsSep "|" (builtins.attrValues ownRule)}\"} == 1";
    for = "5m";
    summary = "Unit failed: {{ $labels.name }}";
    description = ''
      {{ $labels.name }} on {{ $labels.instance }} is in failed state
        VALUE = {{ $value }}'';
  };

  # Most units wait longer between restarts than the start limit counts, so a crash loop never reaches "failed".
  ServiceRestartLoop = {
    uid = "homelab-service-restart-loop";
    severity = "info";
    panel = "hl-home/3";
    expr = "increase(node_systemd_service_restart_total{instance=\"homelab\"}[1h])";
    above = 5;
    for = "5m";
    window = 3600;
    summary = "{{ $labels.name }} keeps restarting";
    description = "systemd restarted it more than five times in an hour. Check its journal on homelab.";
  };

  MailNotDelivered = {
    uid = "fg7fqswcbgs5hx";
    severity = "info";
    panel = "hl-home/3";
    source = "loki";
    expr = "sum(count_over_time({host=\"homelab\",unit=\"postfix.service\"} |~ \"status=(bounced|expired|deferred)|NOQUEUE: reject|rate limit exceeded\" [15m]))";
    window = 900;
    execErr = "OK";
    summary = "Homelab mail was not delivered";
    description = ''
      Postfix could not deliver a message, or refused one from an app. See journalctl -u postfix on homelab; mailq lists what still waits and is retried.
        matching lines = {{ $value }}'';
  };

  SmartFailing = {
    uid = "cfppfd12inqiod";
    severity = "urgent";
    panel = "hl-storage/3";
    expr = "smartctl_device_smart_status";
    below = 1;
    for = "5m";
    summary = "SMART health failing on {{ $labels.device }}";
    description = ''
      smartctl reports FAILED overall-health for {{ $labels.device }} on {{ $labels.instance }}
        VALUE = {{ $value }}'';
  };

  BackupStale = {
    uid = "dfppfe5fvkx6of";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "time() - homelab_restic_last_success_timestamp_seconds";
    above = backupStaleHours * hour;
    for = "5m";
    execErr = "OK";
    summary = "Restic backup stale (>${toString backupStaleHours}h)";
    description = ''
      Last successful restic backup was more than ${toString backupStaleHours}h ago (or the freshness gauge stopped updating)
        seconds since last success = {{ $value }}'';
  };

  FilesystemReadOnly = {
    uid = "dfppfecchh43ka";
    severity = "urgent";
    panel = "hl-storage/3";
    source = "loki";
    expr = "sum(count_over_time({host=\"homelab\"} |~ \"(?i)remounting filesystem read-only|BTRFS error|EXT4-fs error\" [5m]))";
    execErr = "OK";
    summary = "Filesystem read-only / corruption on homelab";
    description = ''
      Kernel logged a read-only remount or filesystem corruption (BTRFS/EXT4 error) in the last 5m
        matching lines = {{ $value }}'';
  };

  ResticBackupFailed = {
    uid = "afppfr8n31blsb";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "node_systemd_unit_state{name=\"${ownRule.restic}\",state=\"failed\"}";
    for = "5m";
    summary = "Restic backup run failed";
    description = ''
      restic-backups-homelab.service on {{ $labels.instance }} is in failed state — the backup run errored (complements BackupStale, which only catches a missing/stale gauge)
        VALUE = {{ $value }}'';
  };

  DataPoolUnmounted = {
    uid = "efz27ekmdl7uoc";
    severity = "urgent";
    panel = "hl-storage/1";
    expr = "systemd_unit_state{instance=\"homelab\",name=~\"mnt-data.*\\\\.mount\",state=\"active\"}";
    below = 1;
    for = "10m";
    summary = "Data mount not active: {{ $labels.name }}";
    description = ''
      {{ $labels.name }} on {{ $labels.instance }} has not been active for 10m. Boot continues past a missing data disk (no emergency mode), so the arr/media services just sit inactive with a dependency result and nothing else alerts.
        VALUE = {{ $value }}'';
  };

  SmartSectorsGrowing = {
    uid = "bfz27ekuk98n4b";
    severity = "info";
    panel = "hl-storage/3";
    expr = "max by (serial_number, attribute_name) (delta((max by (serial_number, attribute_name) (smartctl_device_attribute{instance=\"homelab\",attribute_value_type=\"raw\",attribute_name=~\"Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable|Reported_Uncorrect\"} + on (instance, device) group_left (serial_number) (0 * topk by (instance, device) (1, timestamp(smartctl_device{instance=\"homelab\"})))))[1d:5m]))";
    window = 86400;
    summary = "SMART {{ $labels.attribute_name }} grew on disk {{ $labels.serial_number }}";
    description = ''
      {{ $labels.attribute_name }} on disk serial {{ $labels.serial_number }} increased by {{ $value }} in the last 24h. Keyed by serial because sdX letters move between boots. SmartFailing only trips on the overall PASSED/FAILED verdict, which usually flips late.
        VALUE = {{ $value }}'';
  };

  HomeAssistantBannedIP = {
    uid = "ffz27f4agt0jkd";
    severity = "info";
    panel = "hl-sites/6";
    source = "loki";
    # Without the unit this read every log line each minute: most of the free log reads.
    expr = "sum(count_over_time({host=\"homelab\", unit=\"home-assistant.service\"} |= \"Banned IP\" [15m]))";
    window = 900;
    execErr = "OK";
    summary = "Home Assistant banned an IP";
    description = ''
      HA's login-attempt ban fired. Once banned, requests from that IP get a silent 403 until the entry is removed from /var/lib/hass/ip_bans.yaml and HA restarts. The Claude MCP connector's expired-token 401s count as strikes.
        matching lines = {{ $value }}'';
  };

  MediaDatabaseCorruption = {
    uid = "ag79zhwjc2l8ga";
    severity = "urgent";
    panel = "hl-storage/9";
    source = "loki";
    expr = "sum by (unit) (count_over_time({host=\"homelab\",unit=~\"(prowlarr|sonarr|radarr|lidarr|bazarr|sabnzbd|jellyfin|arr-db-dump|home-assistant|hass-db-backup)[.]service\"} |~ \"(?i)database disk image is malformed|SQLITE_CORRUPT|SQLite integrity check failed\" [5m]))";
    summary = "SQLite corruption detected in {{ $labels.unit }}";
    description = "Check the homelab journal and verify an offline database copy before restoring a backup.";
  };

  ArrImportBlocked = {
    uid = "ag79zqyr0p4owd";
    severity = "info";
    panel = "hl-media/7";
    expr = "homelab_arr_blocked_seconds{instance=\"homelab\"}";
    above = 2 * hour;
    for = "2m";
    summary = "{{ $labels.app }} import blocked for over 2 hours";
    description = "Review the queue before importing or discarding a download.";
  };

  ArrDownloadStalled = {
    uid = "fg79zqz5slibka";
    severity = "info";
    panel = "hl-media/7";
    expr = "homelab_arr_stalled_seconds{instance=\"homelab\"}";
    above = 6 * hour;
    for = "2m";
    summary = "{{ $labels.app }} download stalled for over 6 hours";
    description = "A downloading item has made no progress. Check the SABnzbd queue and servers.";
  };

  ArrIndexersUnavailable = {
    uid = "ag79zqzelqm80c";
    severity = "info";
    panel = "hl-media/7";
    expr = "homelab_arr_available_indexers{instance=\"homelab\"}";
    below = 1;
    for = "30m";
    summary = "No available Prowlarr indexers for 30 minutes";
    description = "Check enabled indexers and temporary failures in Prowlarr.";
  };

  ArrDatabaseBackupStale = {
    uid = "cg79zqzmuwjcwb";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "time() - homelab_arr_dump_timestamp_seconds{instance=\"homelab\"}";
    above = 26 * hour;
    for = "2m";
    summary = "{{ $labels.app }} SQL backup older than 26 hours";
    description = "Check arr-db-dump on homelab. Restic can still run when one dump fails.";
  };

  RecyclarrSyncFailed = {
    uid = "ag79zqzv42ghsf";
    severity = "info";
    panel = "hl-home/3";
    expr = "(time() - homelab_arr_sync_timestamp_seconds{instance=\"homelab\"} > bool 93600) or node_systemd_unit_state{instance=\"homelab\",name=\"${ownRule.recyclarr}\",state=\"failed\"}";
    for = "2m";
    summary = "Recyclarr failed or last sync older than 26 hours";
    description = "Check the recyclarr.service journal and the daily timer.";
  };

  ArrHealthCollectionFailed = {
    uid = "dg79zr053nu9sf";
    severity = "info";
    panel = "hl-home/8";
    expr = "homelab_arr_scrape_failed{instance=\"homelab\"} or (node_systemd_unit_state{instance=\"homelab\",name=\"arr-health.timer\",state=\"active\"} unless on(instance) (time() - homelab_arr_collection_timestamp_seconds{instance=\"homelab\"} < 900))";
    for = "10m";
    summary = "Arr health collector error on homelab";
    description = "Check arr-health.service and the configured API connections.";
  };

  ArrDatabaseDumpFailed = {
    uid = "cg79zr0g27sw0e";
    severity = "urgent";
    panel = "hl-storage/9";
    expr = "node_systemd_unit_state{instance=\"homelab\",name=\"${ownRule.arrDump}\",state=\"failed\"}";
    for = "2m";
    summary = "Arr database dump failed";
    description = "At least one database could not be verified and exported. Check arr-db-dump.service.";
  };

  JellyfinSnapshotStale = {
    uid = "fg7a9n1ennmdcf";
    severity = "info";
    panel = "hl-storage/9";
    expr = "time() - homelab_jellyfin_dump_timestamp_seconds{instance=\"homelab\"}";
    above = 26 * hour;
    for = "10m";
    summary = "{{ $labels.app }} database snapshot is missing or over 26 hours old";
    description = "Check jellyfin-db-backup and the corresponding database. Restic can succeed on an older snapshot.";
  };

  ArrIndexerOffline = {
    uid = "bg7a9n1rcn1moe";
    severity = "info";
    panel = "hl-media/7";
    expr = "homelab_arr_unavailable_seconds{instance=\"homelab\"}";
    above = 1 * day;
    for = "5m";
    summary = "A Prowlarr indexer has been unavailable for a day";
    description = "Review indexer health in Prowlarr. This tracks the same enabled indexer across checks.";
  };

  MediaPoolFillingSoon = {
    uid = "bg7a9n1z1ts00a";
    severity = "info";
    panel = "hl-storage/1";
    expr = "predict_linear(node_filesystem_avail_bytes{instance=\"homelab\",mountpoint=\"/mnt/data\"}[7d], 30 * 86400)";
    below = 0;
    for = "6h";
    summary = "Media storage projected to fill in 30 days";
    description = "The seven-day trend predicts the mergerfs pool will run out of space. Check recent imports and recycle bins before adding storage.";
  };

  JellyfinPreviewSpace = {
    uid = "fg7a9n26c14aod";
    severity = "info";
    panel = "hl-storage/10";
    expr = "homelab_jellyfin_trickplay_bytes{instance=\"homelab\"}";
    above = 40 * 1024 * 1024 * 1024;
    for = "15m";
    summary = "Jellyfin Trickplay previews exceed 40 GiB";
    description = "Check SSD free space and Trickplay generation settings before expanding the backfill.";
  };

  MediaRestoreOverdue = {
    uid = "eg7a9n2dh8nwge";
    severity = "info";
    panel = "hl-storage/9";
    expr = "time() - homelab_media_restore_last_success_timestamp_seconds{instance=\"homelab\"}";
    above = 9 * day;
    for = "15m";
    summary = "No successful database restore drill for nine days";
    description = "Inspect media-restore-verify.timer and the most recent isolated Restic verification.";
  };

  MediaRestoreFailed = {
    uid = "bg7a9n2k2h0qof";
    severity = "info";
    panel = "hl-storage/9";
    expr = "node_systemd_unit_state{instance=\"homelab\",name=\"${ownRule.restoreTest}\",state=\"failed\"}";
    for = "3m";
    summary = "Database restore test failed";
    description = "Look at journalctl -u media-restore-verify; it names each database that failed. A failed verification does not modify live databases.";
  };

  MediaScanFailed = {
    uid = "dg7aat34oi7swd";
    severity = "info";
    panel = "hl-home/8";
    expr = "node_systemd_unit_state{instance=\"homelab\",name=~\"${ownRule.mediaScan}\",state=\"failed\"}";
    for = "5m";
    summary = "{{ $labels.name }} failed";
    description = "Check the unit journal on homelab. Last published data may be stale.";
  };

  MediaProbeFailure = {
    uid = "cg7aat3kpcrnka";
    severity = "info";
    panel = "hl-media/6";
    expr = "sum(homelab_media_integrity_issues{instance=\"homelab\",reason=~\"corrupt|no_audio|no_video\"})";
    for = "15m";
    summary = "Some videos failed media checks";
    description = "Review the private report /var/lib/media-integrity/report.json. These are sample or stream checks; verify before replacing a file.";
  };

  HostGaugesStale = {
    uid = "homelab-host-gauges-stale";
    severity = "info";
    panel = "hl-home/8";
    expr = "time() - max by (file) (node_textfile_mtime_seconds{instance=\"homelab\",file=~\".*/(services|host-state)[.]prom\"})";
    above = 900;
    for = "5m";
    summary = "{{ $labels.file }} is no longer written";
    description = "Check host-gauges.service on homelab. Until it writes again, the dashboards cannot say which service used what.";
  };

  RebootPending = {
    uid = "homelab-reboot-pending";
    severity = "info";
    panel = "hl-home/2";
    expr = "(time() - max(node_boot_time_seconds{instance=\"homelab\"})) and on () homelab_nixos_reboot_pending{instance=\"homelab\"} == 1";
    above = 14 * day;
    for = "1h";
    summary = "Homelab runs an old kernel until it reboots";
    description = "A switch installed a newer kernel or initrd, but the running one is more than two weeks old. Security fixes in it are not active.";
  };

  CpuThrottling = {
    uid = "homelab-cpu-throttling";
    severity = "info";
    panel = "hl-machine/4";
    # A normal burst is a few hundred an hour; the hot day of 2026-12-15 was above 10,000.
    expr = "sum(increase(node_cpu_core_throttles_total{instance=\"homelab\"}[1h]))";
    above = 5000;
    for = "30m";
    summary = "The homelab CPU keeps slowing down because of heat";
    description = "Look for what is busy on the Machine dashboard, then at the cooler: a single core that does nearly all of it points at the paste.";
  };

  NewestPhotoOld = {
    uid = "homelab-newest-photo-old";
    severity = "info";
    panel = "hl-home/2";
    expr = "time() - homelab_newest_photo_timestamp_seconds{instance=\"homelab\"}";
    above = 14 * day;
    for = "6h";
    summary = "No new photos in Immich for two weeks";
    description = "The app can report that it syncs while no new photo arrives. Open it on the phone and check which albums are backed up.";
  };

  SshJailBlind = {
    uid = "homelab-ssh-jail-blind";
    severity = "info";
    panel = "hl-sites/6";
    expr = "sum(increase(homelab_ssh_invalid_users_total{instance=\"homelab\"}[6h])) > 20 unless on () sum(increase(homelab_fail2ban_events_total{instance=\"homelab\",jail=\"sshd\"}[6h])) > 0";
    for = "1h";
    summary = "fail2ban sees none of the ssh login attempts";
    description = "Its sshd jail loses the journal after a rotation. systemctl restart fail2ban brings it back.";
  };
}
