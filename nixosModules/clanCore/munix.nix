# Standalone munix base module for clan VMs
# This module configures a NixOS system to run under munix (muvm/libkrun)
# munixFlake is passed via importApply from the flake-module
{
  munixFlake,
}:
{
  lib,
  config,
  ...
}:
let
  # Get state folders from clan.core.state
  stateFolders = lib.flatten (
    lib.mapAttrsToList (_item: attrs: attrs.folders) config.clan.core.state
  );
in
{
  imports = [
    munixFlake.nixosModules.default
    ./serial.nix
  ];

  # Default state includes /home
  clan.core.state.HOME.folders = [ "/home" ];

  # Configure munix defaults for clan
  virtualisation.munix.defaultCommand = lib.mkDefault "bash";

  # Basic VM settings
  services.getty.autologinUser = lib.mkDefault "root";
  users.users.root.initialPassword = lib.mkDefault "";
  users.allowNoPasswordLogin = true;

  # Networking - munix uses passt for userspace networking
  networking.useDHCP = lib.mkDefault false;

  # Secrets: clan vms run bind-mounts the age key to /var/lib/sops-nix/key.txt
  # sops-install-secrets uses this key to decrypt secrets from the nix store at boot
  sops.age.keyFile = lib.mkForce "/var/lib/sops-nix/key.txt";

  # Create bind mount targets for state folders
  # munix uses bind mounts from host for persistence
  systemd.tmpfiles.rules = map (folder: "d ${folder} 0755 root root -") stateFolders;
}
