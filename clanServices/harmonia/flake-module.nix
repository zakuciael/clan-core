{
  self,
  inputs,
  lib,
  ...
}:
let
  module = ./default.nix;
in
{
  clan.modules = {
    harmonia = module;
  };
  perSystem =
    { ... }:
    let
      unit-test-module = (
        self.clanLib.test.flakeModules.makeEvalChecks {
          inherit module;
          inherit inputs;
          fileset = lib.fileset.unions [
            ../../clanServices/harmonia
            ../../nixosModules/clanCore
            ../../nixosModules/machineModules
          ];
          testName = "harmonia";
          tests = ./tests/eval-tests.nix;
        }
      );
    in
    {
      imports = [ unit-test-module ];
      clan.nixosTests.harmonia = {
        imports = [ ./tests/vm/default.nix ];

        clan.modules."@clan/harmonia" = module;
      };
    };
}
