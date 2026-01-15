# VM support module for clan machines
# Uses extendModules to create a VM-capable variant of any machine
# The actual munix base module is imported via importApply in flake-module.nix
{
  munixFlake,
}:
{
  lib,
  config,
  pkgs,
  options,
  extendModules,
  ...
}:
let
  # Import the standalone munix base module with the flake reference
  vmModule = import ./munix.nix { inherit munixFlake; };

  # We cannot simply merge the VM config into the current system config, because
  # it is not necessarily a VM.
  # Instead we use extendModules to create a second instance of the current
  # system configuration, and then merge the VM config into that.
  vmConfig = extendModules { modules = [ vmModule ]; };
in
{
  _class = "nixos";

  options = {
    clan.virtualisation = {
      cores = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1;
        description = ''
          Specify the number of cores the guest is permitted to use.
          Note: munix/libkrun auto-tunes this, so this option may have limited effect.
        '';
      };

      memorySize = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1024;
        description = ''
          The memory size in megabytes of the virtual machine.
          Note: munix/libkrun has a different memory model and auto-tunes this.
        '';
      };

      graphics = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether to enable graphics (GPU acceleration and Wayland) in the VM.
        '';
      };

      munix = {
        defaultCommand = lib.mkOption {
          type = lib.types.str;
          default = "bash";
          description = "Default command to run when starting the VM without arguments.";
        };
        enableGpu = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to enable GPU acceleration in the VM.";
        };
        enableWayland = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to enable Wayland support in the VM.";
        };
        enablePipewire = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to enable PipeWire audio in the VM.";
        };
      };
    };
  };

  config = {
    # for clan vm run - expose the munix runner
    system.clan.vm.munix = vmConfig.config.system.build.munix;

    virtualisation = lib.optionalAttrs (options.virtualisation ? cores) {
      memorySize = lib.mkDefault config.clan.virtualisation.memorySize;
      graphics = lib.mkDefault config.clan.virtualisation.graphics;
      cores = lib.mkDefault config.clan.virtualisation.cores;
    };
  };
}
