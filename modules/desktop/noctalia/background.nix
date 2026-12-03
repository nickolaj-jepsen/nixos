{inputs, ...}: {
  flake.modules.homeManager.noctalia-background = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (inputs.walldye.packages.${pkgs.stdenv.hostPlatform.system}.default) mkWallpaper;
    slugs = lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir "${inputs.walldye}/wallpapers"));
    mkBackgrounds = width: height:
      pkgs.linkFarm "walldye-${toString width}x${toString height}" (map (slug: {
          name = "${slug}.png";
          path = mkWallpaper {inherit slug width height;};
        })
        slugs);
    backgrounds = {
      backgrounds = mkBackgrounds 3840 2160;
      # walldye lays each design out for the aspect, so rotated monitors get a real portrait composition.
      backgrounds-portrait = mkBackgrounds 2160 3840;
    };
    wallpaper = dir: "${config.xdg.dataHome}/${dir}/dither-moon.png";
    # Odd transforms are 90°/270° (outputs multiply by 90).
    portraitMonitors = lib.filter (m: m.name != null && m.transform != null && lib.mod m.transform 2 == 1) config.fireproof.monitors;
  in {
    config = lib.mkIf (config.fireproof.desktop.enable && pkgs.stdenv.hostPlatform.isLinux) {
      # Copied, not linked: a wallpaper picked in the GUI is saved by path, which must survive
      # rebuilds and GC.
      home.activation.walldyeBackgrounds = lib.hm.dag.entryAfter ["linkGeneration"] (lib.concatStrings (lib.mapAttrsToList (dir: src: ''
          run ${lib.getExe pkgs.rsync} -rLt --delete --chmod=u+w ${src}/ ${config.xdg.dataHome}/${dir}/
        '')
        backgrounds));

      programs.noctalia.settings.wallpaper = {
        directory = "${config.xdg.dataHome}/backgrounds";
        default.path = wallpaper "backgrounds";
        # App state, not a setting: config validate lets these keys through unchecked.
        monitors = lib.genAttrs (map (m: m.name) portraitMonitors) (_: {path = wallpaper "backgrounds-portrait";});
      };
    };
  };
}
