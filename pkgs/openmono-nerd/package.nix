{
  lib,
  stdenvNoCC,
  fetchurl,
  unzip,
  python3,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "openmono-nerd";
  version = "1.001";

  src = fetchurl {
    url = "https://github.com/anomalyco/openmono/releases/download/v${finalAttrs.version}/OpenMonoNerd-${finalAttrs.version}.zip";
    hash = "sha256-HOQfwJ7BgCROzBwV0B2it1X+SRKMR5ZLiiPnYx3A5mc=";
  };
  nativeBuildInputs = [unzip (python3.withPackages (p: [p.fonttools]))];

  # No ligatures in any app, including those with no setting for them.
  buildPhase = ''
    runHook preBuild
    python3 ${./strip-ligatures.py} ttf/*.ttf
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm644 -t "$out/share/fonts/truetype" ttf/*.ttf
    doc="$out/share/doc/${finalAttrs.pname}"
    install -Dm644 -t "$doc" OFL.txt NERD-FONTS.md
    cp -r licenses "$doc/"
    runHook postInstall
  '';

  meta = {
    description = "OpenMono with single-cell Nerd Font icons";
    homepage = "https://openmono.com/";
    license = lib.licenses.ofl;
    platforms = lib.platforms.all;
  };
})
