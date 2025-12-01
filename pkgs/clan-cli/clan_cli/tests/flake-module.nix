{ self, ... }:
{
  # Test machine configurations for clan vms run CLI tests
  # These are minimal NixOS configurations for testing the munix-based VM runner
  clan.machines = {
    test-vm-x86_64-linux = {
      imports = [ self.nixosModules.test-vm ];
      nixpkgs.hostPlatform = "x86_64-linux";
    };
    test-vm-aarch64-linux = {
      imports = [ self.nixosModules.test-vm ];
      nixpkgs.hostPlatform = "aarch64-linux";
    };
  };

  flake.nixosModules = {
    # Minimal NixOS module for testing clan vms run
    test-vm =
      { config, lib, ... }:
      {
        system.stateVersion = config.system.nixos.release;

        # Disable services that might cause issues in tests
        systemd.services.logrotate-checkconf.enable = false;
        services.getty.autologinUser = "root";

        # Basic networking setup
        networking.useDHCP = false;
        networking.firewall.enable = false;

        clan.core.networking.targetHost = "client";

        # Initialize users for tests
        users.users = {
          root = {
            initialPassword = "root";
          };
        };

        # Hack to make sure sops doesn't fail
        sops.validateSopsFiles = false;
        sops.secrets."vars/test_generator/test_secret" = lib.mkDefault {
          sopsFile = builtins.toFile "fake" "";
        };

        # Vars generators configuration for testing
        clan.core.vars.generators = {
          test_generator = {
            files.test_secret = {
              secret = true;
              path = "/run/secrets/vars/test_generator/test_secret";
            };
            script = ''
              echo test-secret-value > "$out"/test_secret
            '';
          };
        };
      };
  };
}
