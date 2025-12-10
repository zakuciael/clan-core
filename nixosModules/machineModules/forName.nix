{
  name,
  directory,
  meta,
  clanConfig,
}:
# The following is a nixos/darwin module
{
  _class,
  lib,
  ...
}:
{
  imports = builtins.filter builtins.pathExists (
    [
      "${directory}/machines/${name}/configuration.nix"
    ]
    ++ lib.optionals (_class == "nixos") [
      "${directory}/machines/${name}/hardware-configuration.nix"
      "${directory}/machines/${name}/disko.nix"
    ]
  );

  clan.core.vars.imports = [
    (lib.setDefaultModuleLocation "clan.vars.settings" { settings = clanConfig.vars.settings; })
  ];

  clan.core.settings = {
    inherit (meta) name icon domain;
    inherit directory;
    machine = {
      inherit name;
    };
  };
}
