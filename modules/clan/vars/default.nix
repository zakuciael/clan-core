{ lib, ... }:
let
  inherit (lib) mkIf;
in
{
  options.settings = lib.mkOption {
    default = { };
    type = lib.types.submodule {
      imports = [
        ./settings-opt.nix

        # Settings are coupled
        # i.e. the publicModule is derived from the publicStore setting
        # === Static config ===
        {
          dependenciesType = lib.types.listOf lib.types.str;
        }

        (
          { config, ... }:
          {
            imports = [

              # === in repo ===
              (mkIf (config.publicStore == "in_repo") {
                publicModule = "clan_cli.vars.public_modules.in_repo";
              })

              # === sops ===
              (lib.mkIf (config.secretStore == "sops") {
                secretModule = "clan_cli.vars.secret_modules.sops";
              })

              # === fs ===
              (lib.mkIf (config.secretStore == "fs") {
                secretModule = "clan_cli.vars.secret_modules.fs";
              })

              # === password-store ===
              (lib.mkIf (config.secretStore == "password-store") {
                secretModule = "clan_cli.vars.secret_modules.password_store";
              })
            ];
          }
        )
      ];
    };
    description = ''
      Settings for clan vars generators.
    '';
  };

}
