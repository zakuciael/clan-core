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
        # Import the VM module with munix flake reference (NixOS only)
        (lib.modules.importApply ./clanCore/vm.nix { munixFlake = inputs.munix; })
      ]
      ++ lib.optionals (_class == "darwin") [
        ../darwinModules/hosts.nix
      ];
      config = {
        clan.core.clanPkgs = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system};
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

  # Standalone munix VM base module that can be imported for VM testing
  flake.nixosModules.clan-vm-base = inputs.nixpkgs.lib.modules.importApply ./clanCore/munix.nix {
    munixFlake = inputs.munix;
  };
}
