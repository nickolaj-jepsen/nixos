# GUI apps opened at login on darwin. Each app's leaf adds itself. This only adds:
# an app can still register its own login item, and `open` leaves a running app alone.
{
  flake.modules.darwin.autostart = {
    config,
    lib,
    ...
  }: {
    options.fireproof.desktop.autostart = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["Bitwarden"];
      description = "Apps in /Applications to open in the background at login, by name.";
    };

    config.launchd.user.agents = lib.listToAttrs (map (app:
      lib.nameValuePair "autostart-${lib.toLower app}" {
        serviceConfig = {
          # A switch loads this before Homebrew installs a new app, so give it ten minutes.
          ProgramArguments = [
            "/bin/sh"
            "-c"
            ''i=0; until [ -d "$0" ] || [ $i -ge 120 ]; do sleep 5; i=$((i + 1)); done; exec /usr/bin/open -gj "$0"''
            "/Applications/${app}.app"
          ];
          RunAtLoad = true;
        };
      })
    config.fireproof.desktop.autostart);
  };
}
