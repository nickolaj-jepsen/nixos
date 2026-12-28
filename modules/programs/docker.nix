{
  flake.modules.nixos.docker = {
    config,
    pkgs,
    lib,
    ...
  }: let
    inherit (config.fireproof) username;
  in {
    config = lib.mkIf config.fireproof.docker.enable {
      environment.systemPackages = [
        pkgs.docker
        pkgs.docker-compose
      ];

      virtualisation.docker = {
        enable = true;
        enableOnBoot = lib.mkDefault false;
        # No storageDriver: Docker's btrfs driver is slower and hits early ENOSPC; it picks
        # overlayfs on a fresh /var/lib/docker and keeps an existing driver's data.

        # Published ports bypass the NixOS firewall, so they bind to loopback unless a container asks
        # for 0.0.0.0. `ip` covers the default bridge, the other key compose's networks. Not on the
        # homelab, whose containers modules/homelab/exposure.nix checks one by one.
        daemon.settings = lib.mkIf (!config.fireproof.homelab.enable) {
          ip = "127.0.0.1";
          default-network-opts.bridge."com.docker.network.bridge.host_binding_ipv4" = "127.0.0.1";
        };
      };
      virtualisation.oci-containers = {
        backend = "docker";
      };

      users.extraGroups.docker.members = [username];
    };
  };

  # macOS has no native Docker engine: Colima runs it in a Lima VM on Apple's
  # Virtualization.framework, and the host gets the docker CLI client only (the
  # daemon lives in the VM). Gated on dev — a Mac without dev tooling shouldn't
  # spin up a Linux VM.
  flake.modules.darwin.docker = {
    config,
    pkgs,
    lib,
    ...
  }: let
    inherit (config.fireproof) username;
    cfg = config.fireproof.docker.colima;
  in {
    options.fireproof.docker.colima = {
      autoStart = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Start the Colima VM automatically at login on darwin.";
      };
      cpus = lib.mkOption {
        type = lib.types.int;
        default = 8;
        description = "Number of CPUs allocated to the Colima VM on darwin.";
      };
      memory = lib.mkOption {
        type = lib.types.int;
        default = 8;
        description = "Memory in GiB allocated to the Colima VM on darwin.";
      };
      rosetta = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable Rosetta 2 x86_64 emulation inside the Colima vz VM on darwin.";
      };
    };

    config = lib.mkIf (config.fireproof.dev.enable && config.fireproof.docker.enable) {
      environment.systemPackages = [
        pkgs.colima
        pkgs.docker-client
        pkgs.docker-compose
      ];

      # `--foreground` keeps colima attached so launchd's KeepAlive owns the VM
      # lifecycle; `colima start` registers and activates the `colima` docker
      # context, so the plain docker CLI finds the socket with no DOCKER_HOST.
      launchd.user.agents.colima = lib.mkIf cfg.autoStart {
        # Flags win over the VM's saved colima.yaml on every start, so these are the source of truth.
        command = "${pkgs.colima}/bin/colima start --foreground --cpus ${toString cfg.cpus} --memory ${toString cfg.memory} --vm-type vz${lib.optionalString cfg.rosetta " --vz-rosetta"} --mount-inotify";
        # colima shells out to the docker CLI (context setup) and to base macOS
        # tools; lima/qemu are already baked into the colima wrapper's own PATH.
        path = [pkgs.colima pkgs.docker-client "/usr/bin" "/bin" "/usr/sbin" "/sbin"];
        serviceConfig = {
          RunAtLoad = true;
          KeepAlive = true;
          StandardOutPath = "/Users/${username}/Library/Logs/colima.out.log";
          StandardErrorPath = "/Users/${username}/Library/Logs/colima.err.log";
        };
      };
    };
  };
}
