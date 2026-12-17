{python3Packages}: let
  inherit ((builtins.fromTOML (builtins.readFile ./pyproject.toml))) project;
in
  python3Packages.buildPythonApplication {
    pname = project.name;
    inherit (project) version;
    pyproject = true;
    src = ./.;
    build-system = [python3Packages.setuptools];
    nativeCheckInputs = [python3Packages.pytestCheckHook];
    meta = {
      inherit (project) description;
      mainProgram = "media-integrity";
    };
  }
