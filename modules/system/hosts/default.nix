{
  flake.modules.nixos.hosts = {
    config,
    lib,
    pkgs,
    ...
  }: {
    config = lib.mkIf config.fireproof.trusted {
      age.secrets.hosts-private = {
        # Contains IP addresses that i have no business sharing
        file = ./hosts-private.age;
        description = "/etc/hosts block of private addresses";
        issuer = "in-house";
        flags = ["disclosure"];
      };

      # Inject the private hosts file, because setting networking.hostFiles doesn't work.
      # Rewrite a marked block rather than append: WSL's /etc/hosts isn't reset on activation.
      system.activationScripts.hosts-private = {
        deps = ["etc" "ageSecrets"];
        text = ''
          if [ ! -r "${config.age.secrets.hosts-private.path}" ]; then
            echo "hosts-private: secret unreadable, keeping existing /etc/hosts" >&2
            exit 0
          fi
          tmp=$(mktemp /etc/hosts.XXXXXX)
          ${pkgs.gnused}/bin/sed '/^# BEGIN hosts-private$/,/^# END hosts-private$/d' /etc/hosts > "$tmp"
          {
            echo '# BEGIN hosts-private'
            ${pkgs.gawk}/bin/awk '1' "${config.age.secrets.hosts-private.path}"
            echo '# END hosts-private'
          } >> "$tmp"
          chmod 644 "$tmp"
          mv "$tmp" /etc/hosts
        '';
      };
    };
  };
}
