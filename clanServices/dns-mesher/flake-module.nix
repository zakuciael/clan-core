{ ... }:
let
  module = ./default.nix;
in
{
  clan.modules = {
    dns-mesher = module;
  };
  perSystem =
    { ... }:
    {
      clan.nixosTests.dns-mesher = {
        imports = [ ./tests/vm/default.nix ];

        clan.modules."dns-mesher" = module;
      };
    };
}
