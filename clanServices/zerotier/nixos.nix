# NixOS-specific configuration for zerotier service instances
{
  clanLib,
  roles,
  instanceName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  ztLib = import ./lib.nix { inherit clanLib roles; } { inherit config lib pkgs; };
in
{
  config = lib.mkMerge [
    {
      clan.core.networking.zerotier.networkId = ztLib.networkId;
      clan.core.networking.zerotier.name = instanceName;
    }

    (lib.mkIf (ztLib.moonIps != [ ]) {
      systemd.services.zerotierone.serviceConfig.ExecStartPost = lib.mkAfter [
        "+${ztLib.orbitMoonsScript}"
      ];
    })
  ];
}
