# ~/.ssh/id_ed25519 is a plain file that exists only on its host; git holds the public half (secrets/hosts/<host>/id_ed25519.pub).
{config, ...}: let
  inherit (config.flake) trustedHosts;
  # A host's SSH public key in git. `just deploy-remote` writes it; a host that only went
  # through `just host-enrol` has none until it is copied in by hand.
  hostKey = host: let
    pub = ../../secrets/hosts + ("/" + host) + "/id_ed25519.pub";
  in
    if builtins.pathExists pub
    then pub
    else throw "ssh: ${host} has no SSH public key in git. Copy that machine's ~/.ssh/id_ed25519.pub to secrets/hosts/${host}/id_ed25519.pub, or its /etc/ssh/ssh_host_ed25519_key.pub if the user has no key yet, and `git add` it.";
  # Break-glass key; private half lives only in Bitwarden, not in this repo.
  backupKey = builtins.readFile ../../secrets/backup-key.pub;
  # The phone (Pixel 8 Pro) has its host card on feat/phone-vm only, but its key is
  # trusted here too: fireproof.trusted is what gates the fleet-wide list, and a
  # hollow card on this branch would make `just switch phone-vm` overwrite the phone.
  phoneKey = builtins.readFile ../../secrets/hosts/phone-vm/id_ed25519.pub;
  # Herdr's mobile client key. Unlike the two above it is not in the fleet-wide list:
  # it only lands on hosts running the desktop, where Herdr's chat host listens.
  mobileKey = builtins.readFile ../../secrets/herdr-mobile.pub;
  # builtins-only so the list is shared across all three module halves without lib at this scope.
  publicKeys = [backupKey phoneKey] ++ map (h: builtins.readFile (hostKey h)) trustedHosts;
  # Each .pub already ends in "\n"; strip it so the joined file is one key per line, no blanks.
  authorizedKeysText = builtins.concatStringsSep "\n" (map (k: builtins.replaceStrings ["\n"] [""] k) publicKeys) + "\n";
  # flake.trustedHosts only sees a literal in the card's `shared`, so catch a flag set any other way.
  trustedHostsAgree = fireproof: {
    assertion = fireproof.trusted == builtins.elem fireproof.hostname trustedHosts;
    message = "fireproof.trusted on ${fireproof.hostname} must be set as a literal in its host card's `shared`.";
  };
  # The user's key is the sshd host key, as it was while a secret placed it. That secret
  # left a symlink into /run/agenix, which dangles after the next boot: turn it into the
  # file it points at. A fresh install has neither and gets a copy of the host key.
  # Runs as root, after the user exists. Drop the symlink arm once every host has switched.
  userKey = {
    home,
    owner,
  }: ''
    key=${home}/.ssh/id_ed25519
    if [ -L "$key" ] || [ ! -e "$key" ]; then
      mkdir -p "${home}/.ssh"
      chown ${owner} "${home}/.ssh"
      chmod 700 "${home}/.ssh"
      if [ -e "$key" ]; then
        (umask 077 && cp -L "$key" "$key.new")
      elif [ -r /etc/ssh/ssh_host_ed25519_key ]; then
        (umask 077 && cp /etc/ssh/ssh_host_ed25519_key "$key.new")
      fi
      if [ -e "$key.new" ]; then
        chown ${owner} "$key.new"
        chmod 600 "$key.new"
        mv -f "$key.new" "$key"
      fi
    fi
  '';
in {
  flake.modules.nixos.ssh = {
    config,
    lib,
    ...
  }: let
    inherit (config.fireproof) username;
  in {
    assertions = [(trustedHostsAgree config.fireproof)];

    system.activationScripts.sshUserKey = {
      deps = ["users" "groups"];
      text = userKey {
        inherit (config.users.users.${username}) home;
        owner = "${username}:${config.users.users.${username}.group}";
      };
    };

    # ssh-agent runs from the home-manager half (services.ssh-agent) so it
    # covers standalone home hosts too; keep gcr from hijacking SSH_AUTH_SOCK.
    services.gnome.gcr-ssh-agent.enable = false;

    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
      settings.KbdInteractiveAuthentication = false;
      # editor-open's reverse forward names this host in EDITOR_OPEN_HOST (modules/scripts);
      # without this the remote login never sees it and falls back to nvim.
      settings.AcceptEnv = ["EDITOR_OPEN_*"];
    };

    users.users.${username}.openssh.authorizedKeys.keys =
      publicKeys
      ++ lib.optional config.fireproof.desktop.enable mobileKey;
  };

  # darwin: harden the native macOS sshd. Remote Login itself is enabled once by hand
  # (`systemsetup -setremotelogin on`) — this only manages its config. macOS Includes
  # sshd_config.d/* at the top of
  # sshd_config and is socket-activated (a fresh sshd per connection), so a 000-
  # drop-in wins first-match and applies to the next connection without a reload.
  flake.modules.darwin.ssh = {config, ...}: let
    inherit (config.fireproof) username;
  in {
    assertions = [(trustedHostsAgree config.fireproof)];

    system.activationScripts.postActivation.text = userKey {
      inherit (config.users.users.${username}) home;
      owner = username;
    };

    environment.etc."ssh/sshd_config.d/000-nix-darwin.conf".text = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
      AcceptEnv EDITOR_OPEN_*
    '';
  };

  flake.modules.homeManager.ssh = {
    config,
    pkgs,
    lib,
    ...
  }: let
    inherit (config.fireproof) hostname;
    workEnabled = config.fireproof.work.enable;
    aoKeyEnabled = config.fireproof.work.sshKey.enable;
    identityFile = "${config.home.homeDirectory}/.ssh/id_ed25519";
    # Without the AO key, *.ao hosts fall through to the "*" IdentityFile.
    aoIdentity = lib.optionalAttrs aoKeyEnabled {IdentityFile = config.age.secrets.ssh-key-ao.path;};
  in {
    # Explicit absolute path: ~/.ssh/config and the systemd ExecStart below don't reliably expand ${XDG_RUNTIME_DIR}.
    age.secrets.ssh-key-ao = lib.mkIf aoKeyEnabled {
      file = ../../secrets/ssh-key-ao.age;
      path = "${config.home.homeDirectory}/.ssh/id_ed25519_ao";
      mode = "0600";
    };

    home.file.".ssh/id_ed25519.pub".source = hostKey hostname;

    # darwin sshd reads authorized_keys with StrictModes on, and a symlink into the
    # group-writable /nix/store would be rejected — so write a real file as the user
    # (mode 600) from the shared trusted-host pubkey list. NixOS does this via
    # users.users.<user>.openssh.authorizedKeys, hence darwin-only here.
    home.activation.darwinAuthorizedKeys = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (
      lib.hm.dag.entryAfter ["writeBoundary"] ''
        run mkdir -p "$HOME/.ssh"
        run chmod 700 "$HOME/.ssh"
        run install -m 600 ${pkgs.writeText "authorized_keys" authorizedKeysText} "$HOME/.ssh/authorized_keys"
      ''
    );

    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings =
        {
          "*" = {
            IdentityFile = identityFile;
            # Load keys into the agent on first use — covers darwin, which has no
            # systemd add-ssh-keys service (below).
            AddKeysToAgent = "yes";
            ServerAliveInterval = 60;
            ServerAliveCountMax = 10;
            ControlMaster = "auto";
            ControlPath = "~/.ssh/control-%C";
            ControlPersist = "10m";
          };
        }
        // lib.optionalAttrs config.fireproof.trusted {
          homelab = {
            HostName = "x.nickolaj.com";
            User = "nickolaj";
          };
          minilab = {
            HostName = "10.0.0.7";
            User = "nickolaj";
            ProxyJump = "homelab";
          };
          desktop = {
            HostName = "10.0.0.20";
            User = "nickolaj";
            ProxyJump = "homelab";
          };
          macbook = {
            HostName = "10.0.2.101";
            User = "nickolaj";
          };
        }
        // lib.optionalAttrs workEnabled {
          "bastion.ao" =
            {
              User = "nij";
              HostName = lib.mkDefault "62.199.221.53";
            }
            // aoIdentity;
          "clickhouse.ao" =
            {
              User = "ubuntu";
              HostName = "51.158.205.48";
            }
            // aoIdentity;
          "flex.ao" =
            {
              User = "nij";
              HostName = "192.168.2.5";
              ProxyJump = "bastion.ao";
            }
            // aoIdentity;
          "scw.ao" =
            {
              User = "nij";
              HostName = "51.15.81.1";
              ProxyJump = lib.mkDefault "dev.ao";
            }
            // aoIdentity;
          "dev.ao" =
            {
              User = "nij";
              HostName = "192.168.2.28";
              ProxyJump = lib.mkDefault "bastion.ao";
            }
            // aoIdentity;
          "staging.ao" =
            {
              User = "staging";
              HostName = "172.16.2.102";
              ProxyJump = lib.mkDefault "bastion.ao";
            }
            // aoIdentity;
          "mac.ao" = {
            User = "it";
            HostName = "b2c-mac-mini";
          };
        };
    };

    # The agent itself, ungated so every
    # host/user gets one, including the standalone home host. Same %t/ssh-agent
    # socket; sets home.sessionVariables.SSH_AUTH_SOCK for shells.
    services.ssh-agent.enable = true;

    # GUI apps (e.g. VS Code under umbriel.service) inherit the user manager's
    # environment, not shell session vars; environment.d expands the variable.
    systemd.user.sessionVariables = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      SSH_AUTH_SOCK = "\${XDG_RUNTIME_DIR}/ssh-agent";
    };

    # Linux-only: darwin has no systemd, and AddKeysToAgent (above) covers it there.
    systemd.user.services."add-ssh-keys" = lib.mkIf (aoKeyEnabled && pkgs.stdenv.hostPlatform.isLinux) {
      Unit = {
        Description = "Add SSH keys to ssh-agent";
        # age-secrets.service decrypts the key this unit loads.
        After = ["network.target" "ssh-agent.service" "age-secrets.service"];
        Requires = ["ssh-agent.service"];
        Wants = ["age-secrets.service"];
      };
      Service = {
        Type = "oneshot";
        # Stay active so switches only re-run this on change; Requires= still re-adds keys on agent restart.
        RemainAfterExit = true;
        # The systemd user manager doesn't inherit home.sessionVariables, so point
        # ssh-add at the agent socket explicitly.
        Environment = ["SSH_AUTH_SOCK=%t/ssh-agent"];
        ExecStart = "${pkgs.openssh}/bin/ssh-add -q ${config.age.secrets.ssh-key-ao.path}";
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
