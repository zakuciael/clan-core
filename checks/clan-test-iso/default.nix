{
  pkgs,
  nixosLib,
  clan-core,
  ...
}:
nixosLib.runTest (
  { hostPkgs, config, ... }:
  let
    closureInfo = pkgs.closureInfo {
      rootPaths = [
        pkgs.stdenv.drvPath
        config.clan.test.machinesCross.${pkgs.system}.peer1.config.system.build.images.iso.drvPath
        config.clan.test.machinesCross.${pkgs.system}.peer1.config.clan.core.image.iso.addFilesScript
        config.clan.test.systemsFile
        pkgs.bubblewrap
      ];
    };
  in
  {
    imports = [
      clan-core.modules.nixosTest.clanTest
    ];

    hostPkgs = pkgs;

    # This tests the compatibility of the inventory
    # With the test framework
    # - clan.service modules
    name = "clan-test-iso";

    clan.test.fromFlake = ./.;

    extraPythonPackages = _p: [
      clan-core.legacyPackages.${hostPkgs.stdenv.hostPlatform.system}.nixosTestLib
    ];

    testScript =
      { ... }:
      ''
        import os
        import subprocess
        from nixos_test_lib.nix_setup import setup_nix_in_nix

        setup_nix_in_nix("${closureInfo}")

        os.environ["SOPS_AGE_KEY"] = "${builtins.readFile ../assets/test-age-key.txt}"

        start_all()

        result = subprocess.run(
            ["${
              clan-core.packages.${hostPkgs.stdenv.hostPlatform.system}.clan-cli-full
            }/bin/clan", "machines", "build", "peer1", "--format", "iso", "--flake", "${config.clan.test.flakeForSandbox}", "--debug"],
            check=True
        )
      '';
  }
)
