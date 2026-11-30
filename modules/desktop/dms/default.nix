{inputs, ...}: {
  flake.modules.nixos.dms = {
    config,
    lib,
    ...
  }: {
    config = lib.mkIf config.fireproof.desktop.enable {
      systemd.user.services.niri-flake-polkit.enable = false;
    };
  };

  flake.modules.homeManager.dms = {
    config,
    lib,
    pkgs,
    ...
  }: let
    jq = lib.getExe pkgs.jq;
    jsonFormat = pkgs.formats.json {};
    # session.json is DMS's runtime state (wallpaper, night mode, …), so it stays writable instead of
    # using `programs.dank-material-shell.session`: enforced keys win on every switch, defaults only fill gaps.
    sessionEnforced = jsonFormat.generate "dms-session-enforced.json" {
      weatherCoordinates = "56.1496278,10.2134046";
    };
    wallpaper = dir: "${config.xdg.dataHome}/${dir}/dither-moon.png";
    # Odd transforms are 90°/270° (niri-outputs multiplies by 90).
    portraitMonitors = lib.filter (m: m.name != null && m.transform != null && lib.mod m.transform 2 == 1) config.fireproof.monitors;
    sessionDefaults = jsonFormat.generate "dms-session-defaults.json" ({
        wallpaperPath = wallpaper "backgrounds";
      }
      // lib.optionalAttrs (portraitMonitors != []) {
        perMonitorWallpaper = true;
        # Unlisted monitors fall back to wallpaperPath.
        monitorWallpapers = lib.genAttrs (map (m: m.name) portraitMonitors) (_: wallpaper "backgrounds-portrait");
      });

    # DMS's lockWidgetDefaults with the clock pinned, the date shown and a bare password field.
    lockWidget = id: widgetType: enabled: config: {
      inherit id widgetType enabled;
      config =
        {
          displayPreferences = ["all"];
          syncPositionAcrossScreens = true;
        }
        // config;
    };
    tint = {
      colorMode = "default";
      customColor = "#ffffff";
    };
    lockScreenWidgetInstances = [
      (lockWidget "lock_clock" "desktopClock" true ({
          style = "expressive";
          transparency = 0;
          weight = 0;
          twoTone = true;
          showDate = false;
          showDigitalSeconds = false;
          showAnalogNumbers = false;
          showAnalogSeconds = true;
          autoPosition = false;
        }
        // tint)
      // {name = "Clock";})
      (lockWidget "lock_date" "lockDate" true ({format = "short";} // tint))
      (lockWidget "lock_auth" "lockAuth" true {
        style = "minimal";
        profileVisibility = "never";
        passwordVisibility = "typing";
      })
      (lockWidget "lock_notifications" "lockNotifications" true {mode = 2;})
      (lockWidget "lock_status" "lockStatus" true {
        showMediaPlayer = true;
        showWeather = true;
        background = false;
      })
      (lockWidget "lock_power" "lockPower" false {shape = "round";})
    ];
  in {
    imports = [
      inputs.dank-material-shell.homeModules.dank-material-shell
    ];
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.isLinux) {
      programs.dank-material-shell = {
        enable = true;

        # The wallpaper maps in one frame once loaded; fade it in over niri's matching background instead.
        package = inputs.dank-material-shell.packages.${pkgs.stdenv.hostPlatform.system}.dms-shell.overrideAttrs (old: {
          postInstall =
            (old.postInstall or "")
            + ''
              substituteInPlace $out/share/quickshell/dms/Modules/WallpaperBackground.qml \
                --replace-fail "id: root" "id: root
                          opacity: contentReady ? 1 : 0
                          Behavior on opacity { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }"
            '';
        });

        enableDynamicTheming = false;
        # DMS VPN only drives NetworkManager connections.
        enableVPN = config.fireproof.hardware.wifi;
        enableCalendarEvents = false;

        systemd.enable = true;

        settings = {
          # Must match SettingsData.qml schema version, else a per-start migration runs silently; re-pin after `just update`.
          configVersion = 49;

          # Schema 49's default is one enabled dock; DMS fills the rest of this entry from its defaults.
          dockConfigs = [
            {
              id = "dock";
              name = "Dock";
              enabled = false;
            }
          ];

          # Blur only shows through translucency; the default popupTransparency of 1 hides it.
          blurEnabled = true;
          popupTransparency = 0.46;
          # The default outline on blurred surfaces fights the near-black palette.
          blurBorderEnabled = false;

          clockFormat = "24h";
          clockDateFormat = "yyyy-MM-dd";
          firstDayOfWeek = 1; # Monday; -1 means "follow locale"
          showWeekNumber = true;

          lockScreenBlurStrength = 0;
          lockScreenScrimOpacity = 39;
          inherit lockScreenWidgetInstances;
          # The greeter mirrors the lock widgets it can draw, plus its session picker (DMS's greeterWidgetsFromLock).
          greeterWidgetInstances =
            lib.filter (w: w.widgetType != "lockNotifications") lockScreenWidgetInstances
            ++ [(lockWidget "greeter_session" "greeterSession" true {})];
          loginctlLockIntegration = true;
          fadeToLockEnabled = true;
          fadeToLockGracePeriod = 5;

          acMonitorTimeout = 1800;
          acLockTimeout = 600;
          acSuspendTimeout = 0;
          batteryMonitorTimeout = 600;
          batteryLockTimeout = 300;
          batterySuspendTimeout = 1800;

          powerMenuActions = [
            "reboot"
            "logout"
            "poweroff"
            "lock"
            "suspend"
          ];
          powerMenuDefaultAction = "lock";
        };
      };

      # Writable for the settings UI, reset to Nix's on activation (modules/base/writable-configs.nix).
      fireproof.writableConfigs = {
        dms-settings.file = "${config.xdg.configHome}/dms/settings.json";
        dms-plugin-settings.file = "${config.xdg.configHome}/dms/plugin_settings.json";
      };

      # The shell belongs beside niri: app.slice is oomd's kill pool.
      systemd.user.services.dms.Service.Slice = "session.slice";

      # niri's default xray blur only shows the near-black wallpaper; blur the windows behind DMS instead.
      # niri-flake can't express background-effect, and its niri-stable validator predates it.
      xdg.configFile.niri-config.source = lib.mkForce (
        pkgs.runCommand "niri-config.kdl" {
          config =
            config.programs.niri.finalConfig
            + ''

              layer-rule {
                  match namespace="^dms:"
                  background-effect {
                      xray false
                  }
              }
            '';
          passAsFile = ["config"];
          buildInputs = [pkgs.niri-unstable];
        } ''
          niri validate -c $configPath
          cp $configPath $out
        ''
      );

      home.activation.dmsSession = lib.hm.dag.entryAfter ["linkGeneration"] ''
        file=${config.xdg.stateHome}/DankMaterialShell/session.json
        old='{}'
        # A leftover HM store symlink holds Nix values, not user choices.
        if [ -f "$file" ] && [ ! -L "$file" ]; then
          old=$(${jq} -c 'objects' "$file" 2>/dev/null) && [ -n "$old" ] || old='{}'
        fi
        new=$(${jq} -s --argjson old "$old" '.[0] * $old * .[1]' ${sessionDefaults} ${sessionEnforced})
        run mkdir -p "$(dirname "$file")"
        run rm -f "$file"
        run install -m644 /dev/stdin "$file" <<<"$new"
      '';
    };
  };
}
