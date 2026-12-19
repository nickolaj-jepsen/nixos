# Build caches under ~/.cache.
{
  flake.modules.homeManager.build-caches = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cache = config.xdg.cacheHome;
    inherit (config.fireproof.dev.rust) kache;
    vars = {
      GRADLE_USER_HOME = "${cache}/gradle";
      npm_config_cache = "${cache}/npm";
    };
  in {
    config = lib.mkIf config.fireproof.dev.enable {
      home.sessionVariables = vars;
      # Apps launched from the desktop (IDEs) don't inherit the shell's variables.
      systemd.user.sessionVariables = lib.mkIf pkgs.stdenv.hostPlatform.isLinux vars;

      # Intermediate artifacts (deps/, incremental/); final binaries stay in target/.
      home.file.".cargo/config.toml".text =
        ''
          [build]
          build-dir = "${cache}/cargo-build/{workspace-path-hash}"
        ''
        + lib.optionalString kache.enable ''
          rustc-wrapper = "${lib.getExe pkgs.kache}"

          # Otherwise a repository's .kache.toml replaces the user config, and can name a remote that gets build output.
          [env]
          KACHE_CONFIG = "${config.xdg.configHome}/kache/config.toml"
        '';

      home.packages = lib.mkIf kache.enable [pkgs.kache];
      xdg.configFile."kache/config.toml" = lib.mkIf kache.enable {
        text = ''
          [cache]
          local_only = true
          # Defaults are 30 days and never: a busy Proofread checkout grew 10 GiB of incremental state in two days.
          auto_clean_unused_units_days = 1
          auto_clean_superseded_executables = 2
          # Whole build directories, by kache's own record of builds: noatime hides unused libraries from the rule above.
          auto_clean_idle_targets_days = 7
        '';
      };

      # Overrides every project's jvmargs. Setting jvmargs at all drops Gradle's default metaspace cap,
      # and an idle Gradle + Kotlin daemon pair holds ~7 GiB for the default 3 h.
      xdg.cacheFile."gradle/gradle.properties".text = ''
        org.gradle.jvmargs=-Xmx2g -XX:MaxMetaspaceSize=1g -XX:+UseParallelGC -Dfile.encoding=UTF-8
        org.gradle.daemon.idletimeout=3600000
        org.gradle.java.installations.auto-download=false
        org.gradle.java.installations.fromEnv=JAVA_HOME
      '';
    };
  };
}
