# Boots the decrypting half of ../default.nix on the fixtures regen.sh makes: the order
# around user creation, owners, custom paths, restartServices and the home-manager unit.
{
  pkgs,
  inputs,
  modules,
}: let
  facts = {
    hostname = "vmtest";
    username = "alice";
  };
in
  pkgs.testers.runNixOSTest {
    name = "age-secrets";

    nodes.machine = {
      config,
      lib,
      ...
    }: {
      imports = [
        inputs.home-manager.nixosModules.home-manager
        modules.nixos.fireproof-options
        modules.nixos.secrets
      ];

      fireproof = facts;
      age.root = ./.;

      # What an installer or `just host-enrol` does on a real host.
      system.activationScripts.testIdentities.text = ''
        install -D -m 0400 ${./identities/system.identity} /etc/age/system.identity
        install -D -m 0400 ${./identities/user.identity} /etc/age/user.identity
      '';
      system.activationScripts.ageSecretsInstall.deps = ["testIdentities"];

      # Immutable users: the password file is then read on every activation, not only at creation.
      users.mutableUsers = false;
      users.groups.vault = {};
      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
        linger = true;
        hashedPasswordFile = config.age.secrets.password.path;
      };

      age.secrets = {
        password.file = ./password.age;
        owned = {
          file = ./owned.age;
          owner = "alice";
          group = "vault";
          mode = "0440";
          restartServices = ["probe"];
        };
        linked = {
          file = ./linked.age;
          path = "/var/lib/probe/secret";
        };
      };
      specialisation.rolled.configuration.age.secrets.owned.file = lib.mkForce ./owned-rolled.age;

      systemd.services.probe = {
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = "echo started >>/var/lib/probe-starts";
      };

      home-manager.useGlobalPkgs = true;
      home-manager.users.alice = {
        imports = [
          modules.homeManager.fireproof-options
          modules.homeManager.secrets
        ];
        fireproof = facts;
        age.root = ./.;
        age.secrets = {
          plain.file = ./plain.age;
          token = {
            file = ./token.age;
            path = "/home/alice/.config/app/token";
            mode = "0600";
          };
        };
        home.stateVersion = "26.11";
      };
    };

    testScript = ''
      def starts():
          return int(machine.succeed("wc -l </var/lib/probe-starts"))

      machine.wait_for_unit("multi-user.target")

      with subtest("decrypted before the users are created"):
          machine.succeed('grep -qF "$(cat /run/secrets/password)" /etc/shadow')

      with subtest("owner, group and mode"):
          assert machine.succeed("stat -c '%U:%G %a' /run/secrets/owned").strip() == "alice:vault 440"
          assert machine.succeed("stat -c '%U:%G %a' /run/secrets/password").strip() == "root:root 400"
          assert machine.succeed("cat /run/secrets/owned").strip() == "owned-v1"
          machine.fail("su nobody -s /bin/sh -c 'cat /run/secrets/owned'")

      with subtest("a custom path is a symlink into the secrets dir"):
          assert machine.succeed("readlink /var/lib/probe/secret").strip() == "/run/secrets/linked"
          assert machine.succeed("cat /var/lib/probe/secret").strip() == "linked-value"

      with subtest("the root half hands the user its identity"):
          assert machine.succeed("stat -c '%U %a' /etc/age/user.identity").strip() == "alice 400"
          assert machine.succeed("stat -c '%U %a' /etc/age/system.identity").strip() == "root 400"

      with subtest("home-manager decrypts as the user"):
          machine.wait_until_succeeds("test -e /run/user/1000/secrets/plain")
          assert machine.succeed("su alice -c 'cat /run/user/1000/secrets/plain'").strip() == "user-plain"
          assert machine.succeed("su alice -c 'cat /home/alice/.config/app/token'").strip() == "user-token"
          assert machine.succeed("stat -c '%U %a' /run/user/1000/secrets/token").strip() == "alice 600"

      with subtest("only a changed file restarts its services"):
          before = starts()
          machine.succeed("/run/current-system/bin/switch-to-configuration test")
          assert starts() == before
          machine.succeed("/run/current-system/specialisation/rolled/bin/switch-to-configuration test")
          assert machine.succeed("cat /run/secrets/owned").strip() == "owned-v2"
          assert starts() == before + 1

      with subtest("one generation is kept"):
          assert machine.succeed("readlink /run/secrets").strip() == "/run/secrets.d/3"
          assert machine.succeed("ls /run/secrets.d").split() == ["3"]
    '';
  }
