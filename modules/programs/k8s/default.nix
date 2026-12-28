# kubectl + the AO kube configs. Home-manager half only: the secrets decrypt
# HM-side (see modules/base/secrets). Selected on dev hosts.
{
  flake.modules.homeManager.k8s = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (config.home) homeDirectory;
  in {
    config = lib.mkIf (config.fireproof.dev.enable && config.fireproof.work.enable) {
      home.packages = [
        pkgs.kubectl
        (pkgs.writeShellApplication {
          name = "kctx";
          runtimeInputs = [pkgs.kubectl pkgs.fzf];
          text = ''
            CONTEXTS=$(kubectl config get-contexts -o name)

            if [ -z "$CONTEXTS" ]; then
                echo "No kubernetes contexts found"
                exit 1
            fi

            SELECTED=$(echo "$CONTEXTS" | fzf --prompt="Kube Context > " --height=20% --layout=reverse)

            if [ -n "$SELECTED" ]; then
                kubectl config use-context "$SELECTED"
                echo "Switched to context: $SELECTED"
            fi
          '';
        })
      ];

      age.secrets.k8s-ao-dev = {
        file = ./k8s-ao-dev.age;
        description = "AO dev kubeconfig";
        issuer = "work";
        flags = ["shared"];
        path = "${homeDirectory}/.kube/config.ao-dev";
        mode = "0600";
      };

      age.secrets.k8s-ao-prod = {
        file = ./k8s-ao-prod.age;
        description = "AO prod kubeconfig";
        issuer = "work";
        flags = ["shared"];
        path = "${homeDirectory}/.kube/config.ao-prod";
        mode = "0600";
      };

      home.sessionVariables.KUBECONFIG = "${config.age.secrets.k8s-ao-dev.path}:${config.age.secrets.k8s-ao-prod.path}:$HOME/.kube/config";
    };
  };
}
