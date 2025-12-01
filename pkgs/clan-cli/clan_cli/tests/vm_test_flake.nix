{
  inputs.clan-core.url = "__CLAN_CORE__";

  outputs =
    { self, clan-core }:
    let
      clan = clan-core.lib.clan {
        inherit self;
        meta.name = "test-flake";
        machines = {
          test-vm = {
            imports = [ clan-core.nixosModules.test-vm ];
            nixpkgs.hostPlatform = "__SYSTEM__";
          };
        };
      };
    in
    {
      inherit (clan.config) nixosConfigurations;
      inherit (clan.config) nixosModules;
      inherit (clan.config) clanInternals;
      clan = clan.config;
    };
}
