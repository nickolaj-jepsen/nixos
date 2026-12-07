# Boots ../nixos.nix and ../home-manager.nix on the fixtures regen.sh makes: the order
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
      pkgs,
      ...
    }: {
      imports = [
        inputs.home-manager.nixosModules.home-manager
        modules.nixos.fireproof-options
        modules.nixos.secrets
      ];

      fireproof = facts;
      age.recipientFile = ./hosts/vmtest/system.pub;
      age.manifestFile = ./manifest.json;

      # On PATH for the subtest that hands it a table of its own.
      environment.systemPackages = [((import ../_lib.nix {inherit lib;}).installer pkgs)];

      # What an installer or `just secret enrol` does on a real host.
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
        password = {
          file = ./password.age;
          description = "alice's password hash";
        };
        owned = {
          file = ./owned.age;
          description = "A file with an owner, group and mode";
          owner = "alice";
          group = "vault";
          mode = "0440";
          restartServices = ["probe"];
        };
        linked = {
          file = ./linked.age;
          description = "A file with a path of its own";
          path = "/var/lib/probe/secret";
        };
      };
      specialisation.rolled.configuration.age.secrets.owned.file = lib.mkForce ./rolled/owned.age;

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
        age.recipientFile = ./hosts/vmtest/user.pub;
        age.manifestFile = ./manifest.json;
        age.secrets = {
          plain = {
            file = ./plain.age;
            description = "A user's file";
          };
          token = {
            file = ./token.age;
            description = "A user's file with a path and mode of its own";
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
          hashed = machine.succeed("cat /run/secrets/password").strip()
          assert hashed.startswith("$6$"), hashed
          assert f"alice:{hashed}:" in machine.succeed("cat /etc/shadow")

      with subtest("owner, group and mode"):
          assert machine.succeed("stat -c '%U:%G %a' /run/secrets/owned").strip() == "alice:vault 440"
          assert machine.succeed("stat -c '%U:%G %a' /run/secrets/password").strip() == "root:root 400"
          assert machine.succeed("cat /run/secrets/owned").strip() == "owned-v1"
          machine.fail("su nobody -s /bin/sh -c 'cat /run/secrets/owned'")

      with subtest("a custom path is a symlink into the secrets dir"):
          assert machine.succeed("readlink /var/lib/probe/secret").strip() == "/run/secrets/linked"
          assert machine.succeed("cat /var/lib/probe/secret").strip() == "linked-value"

      with subtest("the root half hands the user its identity"):
          # The test installs both identities as root; only the owner of this one is the module's doing.
          assert machine.succeed("stat -c %U /etc/age/user.identity").strip() == "alice"

      with subtest("home-manager decrypts as the user"):
          machine.wait_until_succeeds("test -e /run/user/1000/secrets/plain")
          assert machine.succeed("readlink /home/alice/.config/age/secrets").strip() == "/run/user/1000/secrets"
          assert machine.succeed("su alice -c 'cat /home/alice/.config/age/secrets/plain'").strip() == "user-plain"
          assert machine.succeed("su alice -c 'cat /home/alice/.config/app/token'").strip() == "user-token"
          assert machine.succeed("stat -c '%U %a' /run/user/1000/secrets/token").strip() == "alice 600"

      with subtest("a secret that fails does not hold up the ones after it"):
          # The first cannot be linked (nothing is created under /proc), the second cannot be decrypted.
          table = "unlinkable|${./owned.age}|/proc/nowhere/secret|0400|-|-\nundecryptable|/etc/hostname|-|0400|-|-\nlast|${./linked.age}|-|0400|-|-\n"
          machine.succeed(f"printf '{table}' >/tmp/table")
          machine.fail("age-secrets-install install /tmp/table /etc/age/system.identity /run/isolated")
          assert machine.succeed("cat /run/isolated/unlinkable").strip() == "owned-v1"
          machine.fail("test -e /run/isolated/undecryptable")
          assert machine.succeed("cat /run/isolated/last").strip() == "linked-value"

      with subtest("only a changed file restarts its services, and what is no longer declared goes"):
          before = starts()
          machine.succeed("touch /run/secrets/retired")
          machine.succeed("/run/current-system/bin/switch-to-configuration test")
          assert starts() == before
          machine.succeed("/run/current-system/specialisation/rolled/bin/switch-to-configuration test")
          assert machine.succeed("cat /run/secrets/owned").strip() == "owned-v2"
          assert starts() == before + 1
          assert machine.succeed("ls /run/secrets").split() == ["linked", "owned", "password"]
    '';
  }
