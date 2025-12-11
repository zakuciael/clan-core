{ lib, ... }:
{
  options.settings = lib.mkOption {
    default = { };
    type = lib.types.deferredModuleWith {
      staticModules = [
        ./settings-opt.nix
      ];
    };
    description = ''
      Settings for clan vars generators.
    '';
  };
}
