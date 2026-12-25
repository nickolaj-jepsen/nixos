# Outgoing mail: a send-only Postfix that passes everything on to the owner's mailbox.org
# account. Host services use 127.0.0.1:25 without TLS or a login, scripts use sendmail.
# Containers on a bridge can't reach it.
{
  flake.modules.nixos.homelab-mail = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.fireproof.homelab;
    # Not `static:`: that also gives Postfix's own bounces a sender, and then a refused one bounces for ever.
    envelopeSender = pkgs.writeText "envelope-sender" "/@/ ${cfg.mail.sender}\n";
    # Keeps the display name. Canonical and generic maps would rewrite Reply-To as well.
    fromHeader = pkgs.writeText "from-header" ''
      /^From:(.*)<[^<>]*>/ REPLACE From:''${1}<${cfg.mail.sender}>
      /^From:/ REPLACE From: ${cfg.mail.sender}
    '';
  in {
    options.fireproof.homelab.mail.sender = lib.mkOption {
      type = lib.types.str;
      default = "noreply@fireproof.website";
      description = "Address all homelab mail comes from. mailbox.org refuses one the account does not own.";
    };

    config = lib.mkIf cfg.enable {
      age.secrets.mailbox-org-smtp = {
        file = ./mailbox-org-smtp.age;
        description = "mailbox.org SMTP login, as Postfix's one-line password map: [smtp.mailbox.org]:465 <main address>:<app password>";
        issuer = "mailbox.org";
        roll = "manual";
        restartServices = ["postfix"];
      };

      services.postfix = {
        enable = true;
        rootAlias = cfg.acmeEmail;
        settings.main = {
          inet_interfaces = "loopback-only";
          myhostname = "${config.networking.hostName}.${cfg.domain}";

          relayhost = ["[smtp.mailbox.org]:465"];
          smtp_tls_wrappermode = true;
          smtp_tls_security_level = "secure";
          smtp_sasl_auth_enable = true;
          smtp_sasl_password_maps = ["texthash:${config.age.secrets.mailbox-org-smtp.path}"];
          # The default also forbids PLAIN and LOGIN, which is all there is inside TLS.
          smtp_sasl_tls_security_options = "noanonymous";

          sender_canonical_maps = ["pcre:${envelopeSender}"];
          sender_canonical_classes = ["envelope_sender"];
          smtp_header_checks = ["pcre:${fromHeader}"];

          # mailbox.org does not offer it, so a raw UTF-8 header given to sendmail would bounce.
          smtputf8_enable = false;

          # A runaway app would get the owner's personal mailbox blocked too. Loopback is exempt by
          # default; sendmail is never counted.
          anvil_rate_time_unit = "1h";
          smtpd_client_recipient_rate_limit = 50;
          smtpd_client_event_limit_exceptions = "";
        };
      };
    };
  };
}
