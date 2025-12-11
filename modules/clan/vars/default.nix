{ lib, ... }:
{
  options.settings = lib.mkOption {
    default = { };
    type = lib.types.submodule {
      imports = [
        ./settings-opt.nix
      ];
    };
    description = ''
      Settings for clan vars generators.
    '';
  };
}
