{
  module,
  clanLib,
  ...
}:
let
  testClan = clanLib.clan {
    self = { };
    # Point to the folder of the module
    # TODO: make this optional
    directory = ./..;

    # Create some test machines
    machines.jon = {
      nixpkgs.hostPlatform = "x86_64-linux";
    };
    machines.sara = {
      nixpkgs.hostPlatform = "x86_64-linux";
    };

    # Register the module for the test
    modules.installer = module;

    # Use the module in the test
    inventory.instances = {
      "installer" = {
        module.name = "installer";
        module.input = "self";

        roles.iso.machines.jon = { };
      };
    };
  };
in
{
  /**
    We highly advocate the usage of:
    https://github.com/nix-community/nix-unit

    If you use flake-parts you can use the native integration: https://flake.parts/options/nix-unit.html
  */
  test_variant_id = {
    inherit testClan;
    expr = testClan.config.nixosConfigurations.jon.config.system.nixos.variant_id;
    expected = "installer";
  };
}
