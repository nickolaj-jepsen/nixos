{
  flake.modules.nixos.responsiveness = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.hardware.physical {
      # Diagnose lag/pressure: journalctl --user -t umbriel
      # cat /proc/pressure/{cpu,memory,io}; systemd-cgtop; journalctl -u earlyoom
      # No sched_ext scheduler (scx_bpfland & co.): they ignore cgroup CPU weights, which is what
      # keeps umbriel in session.slice responsive while app.slice is saturated; under scx_bpfland a
      # single parallel build made input lag. The kernel's EEVDF honours them.
      # Give the session a bigger share than stock: under 32 CPU hogs it halved the compositor's worst wait.
      systemd.user.slices.session = lib.mkIf config.fireproof.desktop.enable {
        overrideStrategy = "asDropin";
        sliceConfig.CPUWeight = 1000;
      };
      # Daemons nobody waits on (llama-swap, devmon) yield to the apps under load.
      systemd.user.slices.background = lib.mkIf config.fireproof.desktop.enable {
        overrideStrategy = "asDropin";
        sliceConfig.CPUWeight = 20;
      };
      # Firefox outranks the rest of app.slice: inside it CPU is otherwise shared per thread, so a
      # dozen busy agent terminals left it ~1 of 16 cores. With this it kept ~90% of what it asked
      # for beside 32 CPU hogs. A weight on any app scope also makes app.slice share per app.
      # Noctalia starts app-firefox@<uuid>.service, whose instances read the template's drop-ins.
      # umbriel's app-umbriel-<pid>-<n>.scope names carry no app, so Firefox launched by a bind misses it.
      systemd.user.units = lib.mkIf config.fireproof.desktop.enable {
        "app-firefox@.service" = {
          overrideStrategy = "asDropin";
          text = ''
            [Service]
            CPUWeight=1000
          '';
        };
      };
      # The portal opens links (xdgOpenUsePortal), and what it launches stays in its cgroup: upstream's
      # session.slice put the whole browser beside umbriel, out of oomd's reach and killed with the portal.
      systemd.user.services.xdg-desktop-portal = lib.mkIf config.fireproof.desktop.enable {
        overrideStrategy = "asDropin";
        # NixOS' default PATH would replace the session's, where the portal finds `firefox`.
        enableDefaultPath = false;
        # A switch stops a changed unit before it loads the new KillMode, and the browser with it.
        restartIfChanged = false;
        serviceConfig = {
          Slice = "app.slice";
          CPUWeight = 1000;
          KillMode = "process";
          OOMPolicy = "continue";
        };
      };

      # Gauges for scheduling delay: runqlat/runqslower (bcc), bpftrace, perf.
      programs.bcc.enable = true;
      environment.systemPackages = [pkgs.bpftrace pkgs.perf];

      # mq-deadline ignores cgroup IOWeight; BFQ makes nix.slice's weight real.
      boot.kernelModules = ["bfq"];
      services.udev.extraRules = ''
        ACTION=="add|change", KERNEL=="sd[a-z]|mmcblk[0-9]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="bfq"
      '';

      boot.kernel.sysctl = {
        # The 20%/10%-of-RAM defaults let GBs of dirty pages pile up, then every fsync() stalls behind the flush.
        "vm.dirty_bytes" = 268435456;
        "vm.dirty_background_bytes" = 67108864;
        # Proactive compaction migrates pages under running apps (stalls in migration_entry_wait).
        "vm.compaction_proactiveness" = 0;
        # Wake kswapd earlier so allocations rarely fall into direct reclaim.
        "vm.watermark_scale_factor" = 125;
      };
    };
  };
}
