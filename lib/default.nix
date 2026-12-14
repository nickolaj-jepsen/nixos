{lib}: let
  activeMonitors = monitors: builtins.filter (m: m.enable) monitors;

  # How umbriel, the greeter and the noctalia bar select a monitor: its identity, else its connector.
  outputName = m:
    if m.identity or null != null
    then m.identity
    else m.name or null;

  # Returns {} when no active monitors; guard with `primaryMonitor monitors != {}`.
  primaryMonitor = monitors: let
    active = activeMonitors monitors;
  in
    if active == []
    then {}
    else lib.findFirst (m: m.primary or false) (builtins.head active) active;

  primaryMonitorName = monitors: let
    name = outputName (primaryMonitor monitors);
  in
    if name == null
    then ""
    else name;

  secondaryMonitors = monitors: let
    primary = primaryMonitor monitors;
  in
    builtins.filter (m: m != primary) (activeMonitors monitors);

  # Shared by the Claude Code underline and the spellfix pickers in Claude Code
  # and pi: hunspell over both languages, one personal word list, one fix log.
  hunspellLanguages = ["en_US" "da_DK"];

  # Byte (0-255) of a 6-digit hex string at nibble offset i (0=R, 2=G, 4=B).
  hexByteAt = hex: i: let
    digit = c:
      {
        "0" = 0;
        "1" = 1;
        "2" = 2;
        "3" = 3;
        "4" = 4;
        "5" = 5;
        "6" = 6;
        "7" = 7;
        "8" = 8;
        "9" = 9;
        "a" = 10;
        "b" = 11;
        "c" = 12;
        "d" = 13;
        "e" = 14;
        "f" = 15;
      }
      .${
        lib.toLower c
      };
  in
    digit (builtins.substring i 1 hex) * 16 + digit (builtins.substring (i + 1) 1 hex);
in {
  inherit outputName primaryMonitor primaryMonitorName secondaryMonitors hunspellLanguages;

  # Rotated 90° or 270°: a transform counts quarter turns.
  isPortrait = m: m.transform != null && lib.mod m.transform 2 == 1;

  # The umbriel include niri-dynamic-workspaces rewrites, one per session. umbriel.service owns
  # the runtime directory; both services get the path as NDW_UMBRIEL_INCLUDE.
  ndwUmbrielInclude = rec {
    runtimeDirectory = "ndw-umbriel";
    path = "%t/${runtimeDirectory}/workspaces.toml";
  };

  # The pointer of the session (GTK, umbriel) and of the greeter.
  mkCursor = pkgs: {
    name = "Adwaita";
    size = 24;
    package = pkgs.adwaita-icon-theme;
  };

  mkHunspell = pkgs: pkgs.hunspell.withDicts (d: map (name: d.${name}) hunspellLanguages);
  hunspellPersonalDictionary = config: "${config.xdg.configHome}/hunspell/personal.dic";

  # The `programs.<app>.package` an HM GUI leaf should install: null on darwin
  # (the binary comes from a homebrew cask, so HM manages config only — nixpkgs
  # .app bundles are second-class there), the nixpkgs build on Linux. Pairs with
  # a `homebrew.casks` entry in the leaf's `flake.modules.darwin.*` half.
  mkDarwinGuiPackage = pkgs: linuxPkg:
    if pkgs.stdenv.hostPlatform.isDarwin
    then null
    else linuxPkg;

  # Where Kanidm lives for a homelab domain. Each OAuth2 client has an issuer of its own,
  # named after it.
  kanidm = domain: rec {
    host = "idm.${domain}";
    origin = "https://${host}";
    issuer = client: "${origin}/oauth2/openid/${client}";
  };

  # An icon of selfh.st's set, the dashboard's `sh:<name>`, as a file: a Kanidm client's
  # imageFile, shown on Kanidm's Apps page.
  selfhstIcon = pkgs: name: hash:
    pkgs.fetchurl {
      url = "https://cdn.jsdelivr.net/gh/selfhst/icons@797625b8ebb238ac5e3945835c53d22eca8205ed/svg/${name}.svg";
      inherit hash;
    };

  # ssoCookie: oauth2-proxy's session cookie is set for the whole homelab domain, so the
  # browser sends it to every site there, and an app that kept it could replay it against
  # the gated ones. Only oauth2-proxy itself is passed it ($sso_stripped_cookie: homelab/nginx.nix).
  mkVirtualHost = {
    port,
    host ? "127.0.0.1",
    websockets ? false,
    extraConfig ? "",
    extraLocations ? {},
    ssoCookie ? false,
  }: let
    cookie = lib.optionalString (!ssoCookie) "proxy_set_header Cookie $sso_stripped_cookie;\n";
  in {
    forceSSL = true;
    enableACME = true;
    locations =
      {
        "/" =
          {
            proxyPass = "http://${host}:${toString port}";
          }
          // lib.optionalAttrs websockets {proxyWebsockets = true;}
          // lib.optionalAttrs (cookie + extraConfig != "") {extraConfig = cookie + extraConfig;};
      }
      // lib.mapAttrs (_: location:
        location
        // lib.optionalAttrs (location ? proxyPass) {extraConfig = cookie + (location.extraConfig or "");})
      extraLocations;
  };

  mkPostgresDB = {
    name,
    login ? false,
    authentication ? null,
  }:
    {
      ensureDatabases = [name];
      ensureUsers = [
        (
          {
            inherit name;
            ensureDBOwnership = true;
          }
          // lib.optionalAttrs login {ensureClauses.login = true;}
        )
      ];
    }
    // lib.optionalAttrs (authentication != null) {inherit authentication;};

  # Hex color -> "R G B" floats in 0..1, the form macOS NSGlobalDomain.AppleHighlightColor expects.
  hexToRgbFloat = hexInput: let
    hex = lib.removePrefix "#" hexInput;
    f = i: toString (hexByteAt hex i / 255.0);
  in "${f 0} ${f 2} ${f 4}";

  # Hex color -> "R, G, B" (0-255), the form CSS `rgb(var(--x-rgb))` channels expect.
  hexToRgb = hexInput: let
    hex = lib.removePrefix "#" hexInput;
  in
    lib.concatMapStringsSep ", " (i: toString (hexByteAt hex i)) [0 2 4];

  # Hex color -> "H S L" string (hue 0-360, sat/light 0-100, rounded) that Glance's theme expects.
  hexToHsl = hexInput: let
    hex = lib.removePrefix "#" hexInput;
    r = hexByteAt hex 0 / 255.0;
    g = hexByteAt hex 2 / 255.0;
    b = hexByteAt hex 4 / 255.0;
    maxc = lib.max r (lib.max g b);
    minc = lib.min r (lib.min g b);
    delta = maxc - minc;
    l = (maxc + minc) / 2;
    s =
      if delta == 0
      then 0
      else if l > 0.5
      then delta / (2 - maxc - minc)
      else delta / (maxc + minc);
    hue =
      if delta == 0
      then 0
      else if maxc == r
      then 60 * ((g - b) / delta)
      else if maxc == g
      then 60 * ((b - r) / delta + 2)
      else 60 * ((r - g) / delta + 4);
    h =
      if hue < 0
      then hue + 360
      else hue;
    round = x: builtins.floor (x + 0.5);
  in "${toString (round h)} ${toString (round (s * 100))} ${toString (round (l * 100))}";
}
