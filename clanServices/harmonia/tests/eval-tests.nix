{
  module,
  clanLib,
  ...
}:
let
  testClan = clanLib.clan {
    self = { };
    directory = ./..;

    machines.jon = {
      nixpkgs.hostPlatform = "x86_64-linux";
    };
    machines.sara = {
      nixpkgs.hostPlatform = "x86_64-linux";
    };

    modules.harmonia = module;

    inventory.instances = {
      "nix-cache" = {
        module.name = "harmonia";
        module.input = "self";

        roles.server.machines.jon = {
          settings.priority = 42;
        };
      };
    };
  };
in
{
  test_priority = {
    inherit testClan;
    expr = testClan.config.nixosConfigurations.jon.config.services.harmonia.settings.priority;
    expected = 42;
  };
}
