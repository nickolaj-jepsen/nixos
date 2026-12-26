# Cross-class fireproof.* options, emitted to nixos, home-manager and darwin so
# either eval reads them locally (no osConfig bridge). NixOS-only options live in
# `nixosOnlyOptions` below and are emitted only to nixos.
let
  # Bool defaulting to another toggle.
  cascade = lib: default: description:
    lib.mkOption {
      type = lib.types.bool;
      inherit default description;
    };

  sharedOptions = {
    config,
    lib,
    ...
  }: let
    c = cascade lib;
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
        sshKey.enable = c (config.fireproof.work.enable && config.fireproof.trusted) "Decrypt the shared AO SSH key and load it into ssh-agent";
      };

      # Enabling a host needs `just secret rekey` — the body is a secret.
      scripts.tunnel-home.enable = lib.mkEnableOption "tunnel-home, an sshuttle wrapper for reaching a remote network over SSH";

      gui.enable = c config.fireproof.desktop.enable "graphical apps that need only a Wayland compositor (Firefox, Sublime Merge), with their theming and fonts; pocketnix's GUI runs them without a desktop session";

      desktop = {
        enable = lib.mkEnableOption "desktop environment with umbriel, greetd, and all desktop features";
        editor = lib.mkOption {
          type = lib.types.enum ["zed" "vscode"];
          default = "zed";
          description = "Which editor opens code files by default. Both stay installed; this only picks the xdg handler.";
        };
        chromium = {
          enable = c config.fireproof.desktop.enable "Enable the Chromium browser";
          work.enable = c (config.fireproof.desktop.chromium.enable && config.fireproof.work.enable) "Enable a separate chromium-work instance (own profile, runs alongside the personal one)";
        };
        obsidian-livesync.enable = c config.fireproof.desktop.enable "Sync Obsidian vaults with the homelab's CouchDB (needs its per-device secret)";
      };

      herdr-core.enable = c config.fireproof.desktop.enable "herdr-core and its `hc` CLI, so agents run in terminals that outlive the client and Herdr can reach this host as a machine";
      herdr-core.mobile.enable = c config.fireproof.desktop.enable "SSH logins with the key of Herdr's phone app, which reaches this host as a machine";
      herdr-core.windowsHome = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/mnt/c/Users/me";
        description = "A WSL host's path to the Windows home folder whose Herdr app this host sets up: its mods, theme, keys and machine file.";
      };

      claude-code.work.enable =
        lib.mkEnableOption "claude-work wrapper sharing the personal claude-code config via ~/.claude-work";
      claude-code.usage-report.enable =
        lib.mkEnableOption "sending the token totals of this machine's Claude Code transcripts to the homelab every hour. For one machine: a second one's hours would replace the first's";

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
          agent (pi, vscode and the personal claude) reads.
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
        phoenix.enable = c (config.fireproof.dev.enable && config.fireproof.trusted) "Send Claude Code and Pi traces from personal and work profiles to the homelab Phoenix server when its client key is enrolled";
        profile = lib.mkOption {
          type = lib.types.enum ["full" "lean"];
          default = "full";
          description = "full includes heavy/desktop dev tools (Rust/kache, tilt, mdfried, Antigravity, pi agent-browser); lean keeps core CLI and agents for constrained hosts.";
        };
        clickhouse.enable = lib.mkEnableOption "ClickHouse client and envsubst";
        k8s.enable = c (config.fireproof.dev.enable && config.fireproof.work.enable) "Enable kubectl and the AO kube configs";
        scaleway.enable = c (config.fireproof.dev.enable && config.fireproof.work.enable) "Enable the Scaleway CLI (scw) and its b2c-devenv/b2c-production profiles";
        mcp = {
          enable = c config.fireproof.dev.enable "Enable MCP servers";
          homelab.enable = c (config.fireproof.dev.mcp.enable && config.fireproof.trusted) "Enable the homelab Grafana MCP server and its token secret";
        };
        pi.enable = c (config.fireproof.dev.enable && config.fireproof.trusted) "Enable the pi coding agent with the lazypi extension roster";
        pi.roam.enable = lib.mkEnableOption "Pi Roam, a Pi server for this user that is reached from a browser. On a homelab host it gets a vhost behind the SSO gate";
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

      neovim.full.enable = c config.fireproof.dev.enable ''
        Layer the heavy neovim language support (pyrefly/TS/web LSPs + their
        tree-sitter grammars) on top of the always-on lean baseline.
        Defaults to dev.enable; override off to keep the editor lean.
      '';

      docker = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Docker engine and CLI (Colima on darwin, which also needs dev.enable); homelab's oci-containers run on it";
        };
        colima = {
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
      };
      wsl.enable = lib.mkEnableOption "WSL configuration";

      tailscale = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Run tailscaled and join the personal tailnet.";
        };
        autoLogin = c config.fireproof.tailscale.enable ''
          Enrol declaratively with the OAuth auth key. Off means `tailscale up`
          by hand — for machines that shouldn't silently join the tailnet.
        '';
      };

      # Shared across classes: nix.nix (darwin) and phoenix-client read it too.
      homelab.domain = lib.mkOption {
        type = lib.types.str;
        default = "nickolaj.com";
        description = "Root domain used for homelab service hostnames.";
      };

      hardware = {
        nvidia.enable = lib.mkEnableOption "NVIDIA GPU support (open kernel module + VA-API video offload)";
        laptop = lib.mkEnableOption "laptop-specific configurations and tools";
        battery = c config.fireproof.hardware.laptop "Enable battery support (the battery widget, suspend on idle).";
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

  nixosOnlyOptions = {
    config,
    lib,
    ...
  }: let
    c = cascade lib;
  in {
    options.fireproof = {
      desktop = {
        autologin.enable = lib.mkEnableOption "signing in without a greeter even when no LUKS passphrase was typed at boot. Only for hosts where every disk unlock needs a human (no TPM-only slot)";
        boot-splash.enable = c config.fireproof.desktop.enable "the themed boot chain: the Plymouth hex dump and a handoff into the greeter or umbriel with no text console in between";
        sunshine.enable = lib.mkEnableOption "Sunshine, which streams this desktop and its games to Moonlight clients on the tailnet";
      };

      networkd.enable = lib.mkEnableOption "systemd-networkd wired networking";
      networkmanager.enable = c config.fireproof.desktop.enable "NetworkManager, which Noctalia's Network page reads.";
      pocketnix.enable = lib.mkEnableOption "a pocketnix guest: NixOS run by the pocketnix app under Android's AVF";
      pocketnix.remote.enable = c config.fireproof.desktop.enable "the pocketnix app's remote agent and SSH logins with the app's key, so it reaches this host as a remote machine";

      hardware = {
        physical = c (!config.fireproof.wsl.enable && !config.fireproof.pocketnix.enable) "Whether this is a physical machine (not WSL/VM). Gates baseline hardware hygiene for physical machines.";
        zram = c config.fireproof.hardware.physical "Enable compressed RAM swap (zram) for memory-pressure headroom without writing to disk.";
      };

      homelab = {
        enable = lib.mkEnableOption "homelab server services (arr, jellyfin, nginx, …)";
        acmeEmail = lib.mkOption {
          type = lib.types.str;
          default = "nickolaj@fireproof.website";
          description = "Contact email registered with the ACME provider.";
        };
        jellyfinPlugins.enable = c config.fireproof.homelab.enable "Manage Jellyfin plugins with Nix.";
        phoenix.enable = lib.mkEnableOption "Arize Phoenix LLM tracing and evaluation server";
        grafana-pdc.enable = lib.mkEnableOption "the outbound tunnel through which Grafana Cloud queries the metrics database. Its secret needs a token from Grafana Cloud first";
        tangled = {
          enable = lib.mkEnableOption "a Tangled knot: git hosting for repositories on tangled.org";
          spindle.enable = c config.fireproof.homelab.tangled.enable "a Tangled spindle: CI for those repositories, in KVM microVMs";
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
          tunnels = lib.mkOption {
            type = lib.types.attrsOf (lib.types.submodule {
              options = {
                target = lib.mkOption {
                  type = lib.types.str;
                  example = "127.0.0.1:5432";
                  description = "The one address the other end can reach.";
                };
                reason = lib.mkOption {type = lib.types.str;};
              };
            });
            default = {};
            description = "Services that connect out and let the other end in, past the firewall: systemd service, then what it reaches and why.";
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
    };
  };
in {
  flake.modules.nixos.fireproof-options = {
    imports = [sharedOptions nixosOnlyOptions];
  };
  flake.modules.homeManager.fireproof-options = sharedOptions;
  # Emitted to darwin too so shared cards' fireproof.* facts type-check there.
  flake.modules.darwin.fireproof-options = sharedOptions;
}
