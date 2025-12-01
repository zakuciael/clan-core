{ inputs, self, ... }:
let
  clanCore =
    {
      _class,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        ./clanCore
        inputs.sops-nix."${_class}Modules".sops
      ]
      ++ lib.optionals (_class == "nixos") [
        inputs.disko.nixosModules.default
        inputs.data-mesher.nixosModules.data-mesher
      ]
      ++ lib.optionals (_class == "darwin") [
        ../darwinModules/hosts.nix
      ];
      config = {
        clan.core.clanPkgs = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system};
        # Pass the munix module for VM builds via extendModules
        clan.core.vm.munixModule = lib.mkIf (_class == "nixos") inputs.munix.nixosModules.default;
      };
    };
in
{
  flake.nixosModules.hidden-ssh-announce = ./hidden-ssh-announce.nix;
  flake.nixosModules.bcachefs = ./bcachefs.nix;
  flake.nixosModules.user-firewall = ./user-firewall;
  flake.nixosModules.installer.imports = [
    ./installer
    self.nixosModules.hidden-ssh-announce
    self.nixosModules.bcachefs
  ];

  flake.nixosModules.clanCore = clanCore;
  flake.darwinModules.clanCore = clanCore;

  # Munix VM module - import this for systems that will run as munix VMs directly
  flake.nixosModules.munix = inputs.munix.nixosModules.default;
}
