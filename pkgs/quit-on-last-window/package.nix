# `quit-on-last-window`: quits macOS Dock apps when their last window closes.
# `quit-on-last-window --status` shows what it makes of each running app.
{
  lib,
  stdenv,
}:
stdenv.mkDerivation {
  name = "quit-on-last-window";
  src = ./main.m;
  dontUnpack = true;
  buildPhase = ''
    runHook preBuild
    $CC -fobjc-arc -O2 -Wall -Werror -framework AppKit "$src" -o quit-on-last-window
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 -t "$out/bin" quit-on-last-window
    runHook postInstall
  '';
  meta = {
    description = "Quit macOS apps when their last window closes";
    mainProgram = "quit-on-last-window";
    platforms = lib.platforms.darwin;
  };
}
