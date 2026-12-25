# Grafana's private data source connect agent: an ssh reverse tunnel to Grafana Cloud. Not in nixpkgs.
{
  buildGoModule,
  fetchFromGitHub,
  lib,
  makeWrapper,
  openssh,
}:
buildGoModule (finalAttrs: {
  pname = "grafana-pdc-agent";
  version = "0.0.72";
  src = fetchFromGitHub {
    owner = "grafana";
    repo = "pdc-agent";
    tag = "v${finalAttrs.version}";
    hash = "sha256-PqkMRNIvuMCqQAbE8w2WyERRvr2p8M/PscycE8zjdGw=";
  };
  vendorHash = "sha256-q/FCZXgH4P5Vuk+pqw1cj7V4XMMLRHC7ZtEOfTkJXH8=";
  subPackages = ["cmd/pdc"];
  nativeBuildInputs = [makeWrapper];
  # It runs `ssh` and `ssh-keygen`.
  postInstall = "wrapProgram $out/bin/pdc --prefix PATH : ${lib.makeBinPath [openssh]}";
  meta = {
    description = "Private data source connect agent for Grafana Cloud";
    homepage = "https://github.com/grafana/pdc-agent";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
    mainProgram = "pdc";
  };
})
