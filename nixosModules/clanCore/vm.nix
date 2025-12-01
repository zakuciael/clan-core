{
  lib,
  config,
  pkgs,
  extendModules,
  ...
}:
let
  # We cannot simply merge the munix VM config into the current system config,
  # because the current system is not necessarily a VM.
  # Instead we use extendModules to create a second instance of the current
  # system configuration, and then merge the munix module into that.
  vmConfig = extendModules {
    modules = [
      # Import munix module - this needs to be passed from flake-module.nix
      config.clan.core.vm.munixModule
      # Additional VM-specific settings
      {
        # Ensure secrets directory exists
        systemd.tmpfiles.rules = [
          "d /etc/secrets 0755 root root -"
          "d /var/lib/clan-state 0755 root root -"
        ];
      }
    ];
  };
in
{
  _class = "nixos";

  options.clan.core.vm = {
    munixModule = lib.mkOption {
      type = lib.types.deferredModule;
      description = "The munix NixOS module to use for VM builds";
      internal = true;
    };
  };

  config = {
    # Output the VM toplevel for the CLI to use
    system.clan.vm.create = pkgs.writeText "vm.json" (
      builtins.toJSON {
        toplevel = vmConfig.config.system.build.toplevel;
      }
    );
  };
}
