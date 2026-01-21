{
  config,
  extendModules,
  lib,
  modulesPath,
  ...
}:
let
  # Module to prevent nested isoVariant access
  noNestedIsoVariant = {
    options.clan.images.isoVariant = lib.mkOption {
      type = lib.types.unspecified;
      apply = _: throw "clan.images.isoVariant cannot be accessed from within the isoVariant itself";
    };
  };

  # Create ISO variant - only evaluated when accessed
  isoVariant = extendModules {
    modules = [
      (modulesPath + "/installer/cd-dvd/installation-cd-base.nix")
      ./iso/copy-installer-secrets.nix
      noNestedIsoVariant
    ];
  };
in
{
  _class = "nixos";

  options.clan.images.isoVariant = lib.mkOption {
    description = ''
      Configuration variant for building clan ISO images.
      Only evaluated when system.clan.iso is accessed.
    '';
    inherit (isoVariant) type;
    default = { };
    visible = "shallow";
    example = lib.literalExpression ''
      {
        services.openssh.enable = true;
        environment.systemPackages = [ pkgs.vim ];
      }
    '';
  };

  config.system.clan = {
    iso = config.clan.images.isoVariant.system.build.isoImage;
  };

  meta.buildDocsInSandbox = false;
}
