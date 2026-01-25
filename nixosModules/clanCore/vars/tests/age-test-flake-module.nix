{ ... }:
{
  perSystem =
    { ... }:
    {
      clan.nixosTests.nixos-test-age-backend = {

        name = "nixos-test-age-backend";

        clan = {
          directory = ./.;
          test.useContainers = false;

          machines.machine =
            { lib, ... }:
            let
              # Pre-generated fixtures: machine keypair + age-encrypted secrets.
              # Encryption correctness is tested by the Python unit tests;
              # this VM test verifies the NixOS module wires up correctly.
              fixtures = ./age-fixtures;
            in
            {
              clan.core.vars.settings.secretStore = "age";
              clan.core.vars.enableConsistencyCheck = false;
              clan.core.vars.age.secretLocation = lib.mkForce "/etc/secret-vars";
              clan.core.settings.directory = ./.;

              # ── Generator declarations ──────────────────────────
              # These tell age.nix what activation scripts to create
              # and where decrypted secrets should appear.
              clan.core.vars.generators.test-generator = {
                files.service-secret = {
                  secret = true;
                  neededFor = "services";
                };
                files.user-secret = {
                  secret = true;
                  neededFor = "users";
                };
                files.activation-secret = {
                  secret = true;
                  neededFor = "activation";
                };
                script = ''
                  echo -n placeholder > "$out"/service-secret
                  echo -n placeholder > "$out"/user-secret
                  echo -n placeholder > "$out"/activation-secret
                '';
              };
              clan.core.vars.generators.shared-generator = {
                share = true;
                files.shared-secret = {
                  secret = true;
                  neededFor = "services";
                };
                script = ''
                  echo -n placeholder > "$out"/shared-secret
                '';
              };
              clan.core.vars.generators.perm-generator = {
                files.perm-secret = {
                  secret = true;
                  neededFor = "services";
                  owner = "nobody";
                  group = "nogroup";
                  mode = "0440";
                };
                script = ''
                  echo -n placeholder > "$out"/perm-secret
                '';
              };

              # ── Simulate upload: place encrypted secrets before activation ──
              # In production, `clan machines update` uploads these via SSH.
              # Here we copy from the nix store so they're present when
              # the age.nix activation scripts run on first boot.
              # This must run before setupSecrets/setupUserSecrets/setupActivationSecrets.
              system.activationScripts.mockAgeUpload = {
                text = ''
                  mkdir -p /etc/secret-vars
                  cp ${fixtures}/key.txt /etc/secret-vars/key.txt
                  chmod 600 /etc/secret-vars/key.txt
                  cp ${fixtures}/manifest.json /etc/secret-vars/manifest.json

                  for dir in secrets user-secrets activation; do
                    if [ -d ${fixtures}/$dir ]; then
                      cp -r ${fixtures}/$dir /etc/secret-vars/
                    fi
                  done

                  # nix store files are read-only; activation scripts need write access
                  chmod -R u+w /etc/secret-vars/
                '';
                deps = [ "specialfs" ];
              };

              # Ensure age.nix activation scripts run after our mock upload
              system.activationScripts.setupSecrets.deps = [ "mockAgeUpload" ];
              system.activationScripts.setupUserSecrets.deps = [ "mockAgeUpload" ];
              system.activationScripts.setupActivationSecrets.deps = [ "mockAgeUpload" ];
            };
        };

        testScript = ''
          start_all()
          machine.wait_for_unit("multi-user.target")

          # ── Test 1: Activation scripts ran and created tmpfs mounts ──
          machine.succeed("mountpoint -q /run/secrets")
          print("✓ /run/secrets is a mountpoint")

          machine.succeed("mountpoint -q /run/user-secrets")
          print("✓ /run/user-secrets is a mountpoint")

          mount_type = machine.succeed("findmnt -n -o FSTYPE /run/secrets").strip()
          assert mount_type == "tmpfs", f"Expected tmpfs, got '{mount_type}'"
          print("✓ /run/secrets is tmpfs")

          mount_type = machine.succeed("findmnt -n -o FSTYPE /run/user-secrets").strip()
          assert mount_type == "tmpfs", f"Expected tmpfs, got '{mount_type}'"
          print("✓ /run/user-secrets is tmpfs")

          # ── Test 2: Service secrets decrypted at boot ───────────────
          result = machine.succeed("cat /run/secrets/test-generator/service-secret").strip()
          assert result == "per-machine-service-secret", f"Got '{result}'"
          print("✓ Service secret decrypted on boot")

          result = machine.succeed("cat /run/secrets/shared-generator/shared-secret").strip()
          assert result == "shared-secret-content", f"Got '{result}'"
          print("✓ Shared service secret decrypted on boot")

          # ── Test 3: User secrets decrypted before user creation ─────
          result = machine.succeed("cat /run/user-secrets/test-generator/user-secret").strip()
          assert result == "per-machine-user-secret", f"Got '{result}'"
          print("✓ User secret decrypted on boot")

          # ── Test 4: Activation secrets decrypted in-place ───────────
          result = machine.succeed("cat /etc/secret-vars/activation/test-generator/activation-secret").strip()
          assert result == "activation-secret-content", f"Got '{result}'"
          print("✓ Activation secret decrypted on boot")

          # ── Test 5: Permissions applied from manifest ───────────────
          stat_result = machine.succeed("stat -c '%U:%G' /run/secrets/perm-generator/perm-secret").strip()
          assert stat_result == "nobody:nogroup", f"Got '{stat_result}'"
          print("✓ Custom owner/group applied")

          mode_result = machine.succeed("stat -c '%a' /run/secrets/perm-generator/perm-secret").strip()
          assert mode_result == "440", f"Got '{mode_result}'"
          print("✓ Custom mode 0440 applied")

          default_mode = machine.succeed("stat -c '%a' /run/secrets/test-generator/service-secret").strip()
          assert default_mode == "400", f"Got '{default_mode}'"
          print("✓ Default mode 0400 applied")

          # ── Test 6: Encrypted source files still encrypted on disk ──
          machine.succeed(
              "grep -q 'BEGIN AGE ENCRYPTED FILE' /etc/secret-vars/secrets/test-generator/service-secret.age"
          )
          print("✓ Source .age files remain encrypted on disk")

          # ── Test 7: Machine key exists but is protected ─────────────
          mode = machine.succeed("stat -c '%a' /etc/secret-vars/key.txt").strip()
          assert mode == "600", f"Expected 600, got '{mode}'"
          print("✓ Machine key has mode 0600")

          print("")
          print("═══════════════════════════════════════════════════")
          print("  NixOS age backend integration tests passed!")
          print("  Tested: activation scripts, boot ordering,")
          print("  tmpfs, permissions, all secret phases")
          print("═══════════════════════════════════════════════════")
        '';
      };
    };
}
