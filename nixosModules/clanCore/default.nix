{ _class, lib, ... }:
{
  imports = [
    ./backups.nix
    ./defaults.nix
    ./dependencies.nix
    ./facts-deprecation.nix
    ./deprecated.nix
    ./settings.nix
    ./clanPkgs.nix
    ./networking.nix
    ./nix-settings.nix
    ./options.nix
    ./outputs.nix
    ./sops.nix
    ./vars
  ]
  ++ lib.optionals (_class == "nixos") [
    ./nixos-facter.nix
    # Note: vm.nix is imported via flake-module.nix with munix flake reference
    ./postgresql
    ./machine-id
    ./state-version
    ./zerotier
    ./zfs.nix
  ];
}
