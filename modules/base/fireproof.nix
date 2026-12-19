# Cross-class fireproof.* options, emitted to both nixos and home-manager so either eval reads them locally (no osConfig bridge).
let
  sharedOptions = {
    config,
    lib,
    ...
  }: let
    # Bool defaulting to another toggle.
    cascade = default: description:
      lib.mkOption {
        type = lib.types.bool;
        inherit default description;
      };
  in {
    options.fireproof = {
      hostname = lib.mkOption {
        type = lib.types.str;
        description = "The hostname of the machine";
      };
      username = lib.mkOption {
        type = lib.types.str;
        default = "nickolaj";
        description = "The primary username for the machine";
      };

      # Must be a literal in the host card's `shared`: flake.trustedHosts reads it before any eval.
      trusted = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether this host's SSH key logs in across the fleet and personal secrets may live here. Leave off where someone or something else could be root.";
      };

      work = {
        enable = lib.mkEnableOption "work-related applications and tools";
        sshKey.enable = cascade (config.fireproof.work.enable && config.fireproof.trusted) "Decrypt the shared AO SSH key and load it into ssh-agent";
      };

      # Enabling a host needs `just secret rekey` — the body is a secret.
      scripts.tunnel-home.enable = lib.mkEnableOption "tunnel-home, an sshuttle wrapper for reaching a remote network over SSH";

      gui.enable = cascade config.fireproof.desktop.enable "graphical apps that need only a Wayland compositor (Firefox, Sublime Merge), with their theming and fonts; pocketnix's GUI runs them without a desktop session";

      desktop = {
        enable = lib.mkEnableOption "desktop environment with umbriel, greetd, and all desktop features";
        autologin.enable = lib.mkEnableOption "signing in without a greeter even when no LUKS passphrase was typed at boot. Only for hosts where every disk unlock needs a human (no TPM-only slot)";
        boot-splash.enable = lib.mkEnableOption "the themed boot chain: a styled Limine, the Plymouth hex dump and a handoff into the greeter or umbriel with no text console in between";
        editor = lib.mkOption {
          type = lib.types.enum ["zed" "vscode"];
          default = "zed";
          description = "Which editor opens code files by default. Both stay installed; this only picks the xdg handler.";
        };
        chromium = {
          enable = cascade config.fireproof.desktop.enable "Enable the Chromium browser";
          work.enable = cascade (config.fireproof.desktop.chromium.enable && config.fireproof.work.enable) "Enable a separate chromium-work instance (own profile, runs alongside the personal one)";
        };
        obsidian-livesync.enable = cascade config.fireproof.desktop.enable "Sync Obsidian vaults with the homelab's CouchDB (needs its per-device secret)";
        bambu-studio.enable = lib.mkEnableOption "Bambu Studio 3D printing slicer";
        jellyfin-media-player.enable = lib.mkEnableOption "Jellyfin Media Player desktop client";
        mullvad.enable = lib.mkEnableOption "Mullvad VPN client (daemon + CLI + desktop UI)";
        vodka.enable = lib.mkEnableOption "VODKA, the Xbox Series compatibility layer (needs an RTX or RX 6000+ GPU)";
      };

      herdr-core.enable = cascade config.fireproof.desktop.enable "herdr-core and its `hc` CLI, so agents run in terminals that outlive the client and Herdr can reach this host as a machine";
      herdr-core.windowsHome = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/mnt/c/Users/me";
        description = "A WSL host's path to the Windows home folder whose Herdr app this host sets up: its mods, theme, keys and machine file.";
      };

      claude-code.work.enable =
        lib.mkEnableOption "claude-work wrapper sharing the personal claude-code config via ~/.claude-work";

      # Registry: leaves register skills next to the feature they document; third-party
      # skills are referenced from their upstream source.
      agents.skills = lib.mkOption {
        type = lib.types.attrsOf (lib.types.nullOr lib.types.path);
        apply = lib.filterAttrs (_: v: v != null);
        default = {};
        description = "Agent skill directories by skill name, installed for every coding agent. Set a skill to `lib.mkForce null` to disable it on a host.";
      };

      agents.workMcpServers = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = {};
        description = ''
          MCP servers only the work profile loads, claude-work.
          Work-owned services stay out of programs.mcp.servers, which every
          agent (pi, copilot, vscode and the personal claude) reads.
        '';
      };

      # Same registry pattern for language servers; each agent leaf maps them to its own schema.
      agents.lspServers = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            command = lib.mkOption {
              type = lib.types.str;
              description = "Store path of the server binary; agents spawn it with whatever PATH the terminal had.";
            };
            args = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
              description = "Arguments passed to the server.";
            };
            extensionToLanguage = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              description = "LSP language id by file extension (with the leading dot).";
            };
          };
        });
        default = {};
        description = "Language servers by name, configured for every coding agent that speaks LSP.";
      };

      dev = {
        enable = lib.mkEnableOption "development tools and applications";
        phoenix.enable = cascade (config.fireproof.dev.enable && config.fireproof.trusted && builtins.elem config.fireproof.hostname ["desktop" "desktop-wsl" "homelab" "laptop" "macbook" "minilab" "work"]) "Send Claude Code and Pi traces from personal and work profiles to the homelab Phoenix server when its client key is enrolled";
        intellij.enable = cascade config.fireproof.dev.enable "Enable IntelliJ-based IDEs";
        clickhouse.enable = cascade config.fireproof.dev.enable "Enable Clickhouse";
        k8s.enable = cascade (config.fireproof.dev.enable && config.fireproof.work.enable) "Enable kubectl and the AO kube configs";
        scaleway.enable = cascade (config.fireproof.dev.enable && config.fireproof.work.enable) "Enable the Scaleway CLI (scw) and its b2c-devenv/b2c-production profiles";
        mcp = {
          enable = cascade config.fireproof.dev.enable "Enable MCP servers";
          homelab.enable = cascade (config.fireproof.dev.mcp.enable && config.fireproof.trusted) "Enable the homelab Grafana MCP server and its token secret";
        };
        pi = {
          enable = cascade (config.fireproof.dev.enable && config.fireproof.trusted) "Enable the pi coding agent with the lazypi extension roster";
          agent-browser.enable = cascade config.fireproof.dev.pi.enable "Give pi agent-browser, browser automation through nixpkgs' Chromium";
        };
        copilot.enable = cascade config.fireproof.dev.enable "Enable the GitHub Copilot CLI";
        codex.enable = cascade config.fireproof.dev.enable "Enable the Codex CLI";
        antigravity.enable = cascade config.fireproof.dev.enable "Enable Google Antigravity: the agy CLI, and the app on a desktop";
        rust = {
          enable = cascade config.fireproof.dev.enable "Rust tooling: rust-analyzer for the agents, and cargo behind wt's build-directory cleanup (rustc and LLVM come with it)";
          kache.enable = cascade config.fireproof.dev.rust.enable "Cache every cargo build's compiler output in kache, shared across projects and worktrees";
        };
        mdfried.enable = cascade config.fireproof.dev.enable "Enable mdfried, the terminal markdown viewer";
        tilt.enable = cascade config.fireproof.dev.enable "Enable tilt";
        ai-usage.enable = cascade config.fireproof.dev.enable "Enable ai-usage, the agent subscription quota CLI";
        llm = {
          enable = lib.mkEnableOption ''
            local LLM serving (llama-swap + CUDA llama.cpp).
            Off by default rather than following dev.enable: it needs a ≥12GB
            NVIDIA GPU
          '';
          vramGiB = lib.mkOption {
            type = lib.types.enum [12 16];
            default = 16;
            description = ''
              VRAM tier of the serving GPU; picks the quant/context set in
              modules/programs/_llm-models.nix, each tuned to fit that card.
            '';
          };
        };
      };

      neovim.full.enable = cascade config.fireproof.dev.enable ''
        Layer the heavy neovim language support (pyrefly/TS/web LSPs + their
        tree-sitter grammars) on top of the always-on lean baseline.
        Defaults to dev.enable; override off to keep the editor lean.
      '';

      networkd.enable = lib.mkEnableOption "systemd-networkd wired networking";
      networkmanager.enable = cascade config.fireproof.desktop.enable "NetworkManager, which Noctalia's Network page reads.";
      wsl.enable = lib.mkEnableOption "WSL configuration";
      docker.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Docker engine and CLI (Colima on darwin, which also needs dev.enable); homelab's oci-containers run on it";
      };
      pocketnix.enable = lib.mkEnableOption "a pocketnix guest: NixOS run by the pocketnix app under Android's AVF";

      tailscale = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Run tailscaled and join the personal tailnet.";
        };
        autoLogin = cascade config.fireproof.tailscale.enable ''
          Enrol declaratively with the OAuth auth key. Off means `tailscale up`
          by hand — for machines that shouldn't silently join the tailnet.
        '';
      };

      homelab = {
        enable = lib.mkEnableOption "homelab server services (arr, jellyfin, nginx, …)";
        domain = lib.mkOption {
          type = lib.types.str;
          default = "nickolaj.com";
          description = "Root domain used for homelab service hostnames.";
        };
        acmeEmail = lib.mkOption {
          type = lib.types.str;
          default = "nickolaj@fireproof.website";
          description = "Contact email registered with the ACME provider.";
        };
        jellyfinPlugins.enable = cascade config.fireproof.homelab.enable "Manage Jellyfin plugins with Nix.";
        phoenix.enable = lib.mkEnableOption "Arize Phoenix LLM tracing and evaluation server";
        plex.enable = lib.mkEnableOption "Plex Media Server. Off by default: kept only until everyone has moved to Jellyfin";
        tangled = {
          enable = lib.mkEnableOption "a Tangled knot: git hosting for repositories on tangled.org";
          spindle.enable = cascade config.fireproof.homelab.tangled.enable "a Tangled spindle: CI for those repositories, in KVM microVMs";
          owner = lib.mkOption {
            type = lib.types.str;
            default = "did:plc:fmio36f4p2yebfvfagq3rmca";
            description = "DID of the tangled.org account (fireproof.tngl.sh) that owns the knot and spindle.";
          };
        };
        pds.enable = lib.mkEnableOption "a Tranquil AT Protocol PDS at pds.fireproof.website, for the owner's own accounts";
        # Checked by modules/homelab/exposure.nix: anything reachable that is not listed here fails the build.
        exposure = {
          ports = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = {};
            example = {"tcp/443" = "nginx";};
            description = "Firewall openings and why: \"<proto>/<port>\", or \"<interface>:<proto>/<port>\" for one interface.";
          };
          publicVhosts = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = {};
            description = "nginx vhosts served without the SSO gate, and why.";
          };
          ungatedLocations = lib.mkOption {
            type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
            default = {};
            example = {"radarr.example.com"."/api" = "API-key clients";};
            description = "Locations that switch the gate off inside an SSO-gated vhost, and why: vhost, then location.";
          };
        };
        dashboard.monitors = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule {
            options = {
              title = lib.mkOption {type = lib.types.str;};
              url = lib.mkOption {
                type = lib.types.str;
                description = "Link opened from the dashboard; also probed unless checkUrl is set.";
              };
              icon = lib.mkOption {
                type = lib.types.str;
                example = "sh:jellyfin";
              };
              group = lib.mkOption {
                type = lib.types.enum ["home" "media" "downloads" "infra"];
                description = "Dashboard section; the renderer orders sections and sorts by title within each.";
              };
              # SSO-gated sites need a loopback check-url; the public URL only reaches the SSO login.
              checkUrl = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "URL Glance probes instead of url.";
              };
              altStatusCodes = lib.mkOption {
                type = lib.types.listOf lib.types.int;
                default = [];
                description = "Extra HTTP status codes that count as up.";
              };
            };
          });
          default = {};
          description = "Glance home-page monitor entries, set by each service leaf.";
        };
      };

      hardware = {
        physical = cascade (!config.fireproof.wsl.enable && !config.fireproof.pocketnix.enable) "Whether this is a physical machine (not WSL/VM). Gates baseline hardware hygiene for physical machines.";
        zram = cascade config.fireproof.hardware.physical "Enable compressed RAM swap (zram) for memory-pressure headroom without writing to disk.";
        nvidia.enable = lib.mkEnableOption "NVIDIA GPU support (open kernel module + VA-API video offload)";
        laptop = lib.mkEnableOption "laptop-specific configurations and tools";
        battery = cascade config.fireproof.hardware.laptop "Enable battery support (the battery widget, suspend on idle).";
      };

      # Cross-class fact read by home-manager halves. See: https://github.com/ChangeCaps/nixos-config
      monitors = lib.mkOption {
        default = [];
        description = "Per-output display configuration.";
        type = lib.types.listOf (lib.types.submodule {
          options = {
            # The connector. Only the kernel's video= and per-output wallpapers need it; the rest use outputName.
            name = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "DP-1";
            };
            # "<make> <model> <serial>" as `umbriel outputs` prints its Config name, so the layout follows the monitor between ports.
            identity = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              example = "GIGA-BYTE TECHNOLOGY CO., LTD. M27Q 23250B002073";
            };
            resolution.width = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            resolution.height = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            refreshRate = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              example = 60.0;
            };
            position.x = lib.mkOption {
              type = lib.types.int;
              default = 0;
            };
            position.y = lib.mkOption {
              type = lib.types.int;
              default = 0;
            };
            scale = lib.mkOption {
              type = lib.types.float;
              default = 1.0;
            };
            transform = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              example = 1;
            };
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            # When unset on every entry, consumers fall back to the first active entry (fpLib.primaryMonitor).
            primary = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
          };
        });
      };
    };
  };
in {
  flake.modules.nixos.fireproof-options = sharedOptions;
  flake.modules.homeManager.fireproof-options = sharedOptions;
  # Emitted to darwin too so shared cards' fireproof.* facts type-check there.
  flake.modules.darwin.fireproof-options = sharedOptions;
}
