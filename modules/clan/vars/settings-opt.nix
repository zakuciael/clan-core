{ lib, config, ... }:
{
  options = {
    secretStore = lib.mkOption {
      type = lib.types.enum [
        "sops"
        "password-store"
        "vm"
        "fs"
        "custom"
      ];
      default = "sops";
      description = ''
        method to store secret vars.
        custom can be used to define a custom secret var store.
      '';
    };

    secretModule = lib.mkOption {
      type = lib.types.str;
      internal = true;
      description = ''
        the python import path to the secret module
      '';
    };

    # TODO: see if this is the right approach. Maybe revert to secretPathFunction
    fileModule = lib.mkOption {
      type = lib.types.deferredModule;
      internal = true;
      description = ''
        A module to be imported in every vars.files.<name> submodule.
        Used by backends to define the `path` attribute.
      '';
      default = { };
    };

    publicStore = lib.mkOption {
      type = lib.types.enum [
        "in_repo"
        "vm"
        "custom"
      ];
      default = "in_repo";
      description = ''
        method to store public vars.
        custom can be used to define a custom public vars store.
      '';
    };

    publicModule = lib.mkOption {
      type = lib.types.str;
      internal = true;
      description = ''
        the python import path to the public module
      '';
    };
  };

  imports = [
    # === in repo ===
    (lib.mkIf (config.publicStore == "in_repo") {
      publicModule = "clan_cli.vars.public_modules.in_repo";
    })

    # === secretModule ===
    {
      secretModule =
        let
          pythonModules = {
            sops = "clan_cli.vars.secret_modules.sops";
            fs = "clan_cli.vars.secret_modules.fs";
            "password-store" = "clan_cli.vars.secret_modules.password_store";
            vm = "clan_cli.vars.secret_modules.vm";
          };
        in
        pythonModules.${config.secretStore} or (throw ''
          secretStore '${config.secretStore}' not known.
          Choose one of: ${lib.concatStringsSep ", " (lib.attrNames pythonModules)}

          To implement a custom one, override 'settings.secretModule'.
        '');
    }
  ];
}
