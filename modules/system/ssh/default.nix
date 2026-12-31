# ~/.ssh/id_ed25519 is a plain file that exists only on its host; git holds the public half (hosts/<host>/keys/ssh.pub).
# keys/ holds the public keys that are no host's: the break-glass key and the phone apps' (Herdr, pocketnix).
{config, ...}: let
  inherit (config.flake) trustedHosts;
  # A host's SSH public key in git. `just deploy-remote` writes it; a host that only went
  # through `just secret enrol` has none until it is copied in by hand.
  hostKey = host: let
    pub = ../../../hosts + ("/" + host) + "/keys/ssh.pub";
  in
    if builtins.pathExists pub
    then pub
    else throw "ssh: ${host} has no SSH public key in git. Copy that machine's ~/.ssh/id_ed25519.pub to hosts/${host}/keys/ssh.pub, or its /etc/ssh/ssh_host_ed25519_key.pub if the user has no key yet, and `git add` it.";
  # Break-glass key; private half lives only in Bitwarden, not in this repo.
  backupKey = builtins.readFile ./keys/backup.pub;
  # Herdr's mobile client key. Unlike the one above it is not in the fleet-wide list:
  # it only lands on hosts with fireproof.herdr-core.mobile.enable.
  mobileKey = builtins.readFile ./keys/herdr-mobile.pub;
  # The pocketnix app's key, for hosts with fireproof.pocketnix.remote.enable. Adding `permitopen`
  # to its options would refuse every unix-socket forward, which is how the app reaches its agent.
  pocketnixKey = builtins.readFile ./keys/pocketnix.pub;
  # builtins-only so the list is shared across all three module halves without lib at this scope.
  publicKeys = [backupKey] ++ map (h: builtins.readFile (hostKey h)) trustedHosts;
  # Each .pub already ends in "\n"; strip it so the joined file is one key per line, no blanks.
  authorizedKeysText = keys: builtins.concatStringsSep "\n" (map (k: builtins.replaceStrings ["\n"] [""] k) keys) + "\n";
  # flake.trustedHosts only sees a literal in the card's `shared`, so catch a flag set any other way.
  trustedHostsAgree = fireproof: {
    assertion = fireproof.trusted == builtins.elem fireproof.hostname trustedHosts;
    message = "fireproof.trusted on ${fireproof.hostname} must be set as a literal in its host card's `shared`.";
  };
  # The user's key is the sshd host key. A fresh install has none and gets a copy
  # of the host key; runs as root, after the user exists.
  userKey = {
    home,
    owner,
  }: ''
    key=${home}/.ssh/id_ed25519
    if [ ! -e "$key" ] && [ -r /etc/ssh/ssh_host_ed25519_key ]; then
      mkdir -p "${home}/.ssh"
      chown ${owner} "${home}/.ssh"
      chmod 700 "${home}/.ssh"
      (umask 077 && cp /etc/ssh/ssh_host_ed25519_key "$key.new")
      chown ${owner} "$key.new"
      chmod 600 "$key.new"
      mv -f "$key.new" "$key"
    fi
  '';
in {
  flake.sshPublicKeys = publicKeys;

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
      ++ lib.optional config.fireproof.herdr-core.mobile.enable mobileKey
      ++ lib.optional config.fireproof.pocketnix.remote.enable pocketnixKey;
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
    age.secrets.ssh-key-ao = lib.mkIf aoKeyEnabled {
      file = ./ssh-key-ao.age;
      description = "Shared AO SSH private key";
      issuer = "work";
      roll = "manual";
      flags = ["shared"];
      mode = "0600";
    };

    home.file.".ssh/id_ed25519.pub".source = hostKey hostname;

    # darwin sshd reads authorized_keys with StrictModes on, and a symlink into the
    # group-writable /nix/store would be rejected — so write a real file as the user
    # (mode 600) from the same keys as a NixOS host. NixOS does this via
    # users.users.<user>.openssh.authorizedKeys, hence darwin-only here.
    home.activation.darwinAuthorizedKeys = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (
      lib.hm.dag.entryAfter ["writeBoundary"] ''
        run mkdir -p "$HOME/.ssh"
        run chmod 700 "$HOME/.ssh"
        run install -m 600 ${pkgs.writeText "authorized_keys" (authorizedKeysText (publicKeys ++ lib.optional config.fireproof.herdr-core.mobile.enable mobileKey))} "$HOME/.ssh/authorized_keys"
      ''
    );

    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;
      settings =
        {
          "*" =
            {
              IdentityFile = identityFile;
              # Load keys into the agent on first use — covers darwin, which has no
              # systemd add-ssh-keys service (below).
              AddKeysToAgent = "yes";
              # A dead shared connection blocks every new ssh, git and scp to its host until ssh gives
              # up, after interval x (count + 1).
              ServerAliveInterval = 15;
              ServerAliveCountMax = 3;
              # Also covers the ProxyJump chain, up to two hops.
              ConnectTimeout = 15;
              ControlMaster = "auto";
              ControlPath = "~/.ssh/control-%C";
              ControlPersist = "10m";
            }
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
              # IgnoreUnknown keeps upstream pkgs.openssh (used by git/scripts) from
              # rejecting Apple's UseKeychain directive.
              IgnoreUnknown = "UseKeychain";
              UseKeychain = "yes";
            };
        }
        // lib.optionalAttrs config.fireproof.trusted (let
          # Tailscale resolves the tailnet name even with MagicDNS off (macOS uses the CLI shim from ../tailscale).
          tailnetProxy.ProxyCommand = "tailscale nc %h %p";
          # Over the tailnet these work without the homelab. A host that logs in by hand may be
          # on another tailnet, so it keeps the LAN route.
          peer = lan:
            {User = "nickolaj";}
            // (
              if config.fireproof.tailscale.autoLogin
              # The alias keeps the known_hosts entries made under the LAN address.
              then tailnetProxy // {HostKeyAlias = lan.HostName;}
              else lan
            );
        in {
          homelab = {
            HostName = "x.nickolaj.com";
            User = "nickolaj";
          };
          minilab = peer {
            HostName = "10.0.0.7";
            ProxyJump = "homelab";
          };
          desktop = peer {
            HostName = "10.0.0.20";
            ProxyJump = "homelab";
          };
          macbook = peer {HostName = "10.0.2.101";};
          phone-vm = tailnetProxy // {User = "nickolaj";};
        })
        // lib.optionalAttrs workEnabled (let
          route = config.fireproof.work.sshRoute;
          viaTailnet = device: alias: {
            HostName = "${device}.tailb0b287.ts.net";
            HostKeyAlias = alias;
          };
        in {
          "bastion.ao" =
            {
              User = "nij";
              HostName =
                if lib.elem route ["office" "on-dev-ao"]
                then "192.168.2.6"
                else "62.199.221.53";
            }
            // lib.optionalAttrs (route == "homelab-jump") {ProxyJump = "homelab";}
            // aoIdentity;
          "clickhouse.ao" =
            {
              User = "ubuntu";
              HostName = "51.158.205.48";
            }
            // lib.optionalAttrs (route == "office") {ProxyJump = "bastion.ao";}
            // lib.optionalAttrs (route == "tailnet") {ProxyJump = "scw.ao";}
            // aoIdentity;
          "flex.ao" =
            {
              User = "nij";
            }
            // (
              if route == "tailnet"
              then viaTailnet "flex-app-v01" "192.168.2.5"
              else
                {HostName = "192.168.2.5";}
                // lib.optionalAttrs (route == "on-dev-ao") {ProxyJump = "none";}
                // lib.optionalAttrs (lib.elem route ["bastion" "homelab-jump"]) {ProxyJump = "bastion.ao";}
            )
            // aoIdentity;
          "scw.ao" =
            {
              User = "nij";
            }
            // (
              if route == "tailnet"
              # The tailnet device named "bastion" is scw.ao, not bastion.ao.
              then viaTailnet "bastion" "51.15.81.1"
              else
                {HostName = "51.15.81.1";}
                // lib.optionalAttrs (route == "on-dev-ao") {ProxyJump = "none";}
                // lib.optionalAttrs (route != "on-dev-ao") {ProxyJump = "dev.ao";}
            )
            // aoIdentity;
          "dev.ao" =
            {
              User = "nij";
            }
            // (
              if route == "tailnet"
              then viaTailnet "dev-01" "192.168.2.28"
              else
                {HostName = "192.168.2.28";}
                // lib.optionalAttrs (route != "office") {ProxyJump = "bastion.ao";}
            )
            // aoIdentity;
          "staging.ao" =
            {
              User = "staging";
            }
            // (
              if route == "tailnet"
              then viaTailnet "staging-v01" "172.16.2.102"
              else {
                HostName = "172.16.2.102";
                ProxyJump = "bastion.ao";
              }
            )
            // aoIdentity;
          "mac.ao" = {
            User = "it";
            HostName = "b2c-mac-mini";
          };
        });
    };

    # Linux gets a home-manager ssh-agent on %t/ssh-agent (sets SSH_AUTH_SOCK for
    # shells). macOS keeps its native com.openssh.ssh-agent so shells and GUI apps
    # share one agent instead of splitting across two sockets.
    services.ssh-agent.enable = pkgs.stdenv.hostPlatform.isLinux;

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
