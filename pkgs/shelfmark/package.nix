# Ahead of nixpkgs for the security fixes in 1.9.0; drop once unstable has 1.9.1.
# The frontend is a separate npm build that nixpkgs links in by store path, so
# overriding the source alone would keep serving the old UI.
{unstable}: let
  version = "1.9.1";
  src = unstable.fetchFromGitHub {
    owner = "calibrain";
    repo = "shelfmark";
    tag = "v${version}";
    hash = "sha256-igIsOlDLcJ5jlfgDFIYYGjg2z7xMJ0erxW9T3P+W1/M=";
  };
  frontend = unstable.shelfmark.frontend.overrideAttrs {
    inherit version src;
    npmDeps = unstable.fetchNpmDeps {
      name = "shelfmark-frontend-${version}-npm-deps";
      inherit src;
      sourceRoot = "${src.name}/src/frontend";
      hash = "sha256-fnb/mIhhlS5ZGMQC9etE6jiNEOSIIy5RPXiroLR+4dw=";
    };
    # 1.9.1 drops source_url from the direct-download payload, so OceanofPDF
    # downloads fail with "has no book page URL". Fixed upstream in #1949; drop
    # this once a release includes it.
    postPatch = ''
      sed -i '/source_id: book.id,/a\    source_url: book.source_url,' src/utils/requestPayload.ts
      sed -i '/^  source_id: string;$/a\  source_url?: string;' src/services/api.ts
    '';
  };
in
  unstable.shelfmark.overrideAttrs (old: {
    inherit version src;
    postInstall = "ln -sfn ${frontend} $out/libexec/frontend-dist";
    passthru = old.passthru // {inherit frontend;};
  })
