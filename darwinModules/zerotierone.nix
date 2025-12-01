# Standalone ZeroTierOne module for nix-darwin
# This module is designed to be upstreamed to nix-darwin
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.zerotierone;

  settingsFormat = pkgs.formats.json { };
  localConfFile = settingsFormat.generate "zt-local.conf" cfg.localConf;
  localConfFilePath = "/var/lib/zerotier-one/local.conf";

  # Pre-start script to initialize zerotier state
  preStartScript = pkgs.writeShellScript "zerotierone-prestart" ''
    set -euo pipefail

    # Create state directory
    mkdir -p /var/lib/zerotier-one/networks.d
    chmod 700 /var/lib/zerotier-one

    # Clean up old symlinks if we unset localConf
    if [[ -L "${localConfFilePath}" && "$(readlink "${localConfFilePath}")" =~ ^${builtins.storeDir}.* ]]; then
      rm "${localConfFilePath}"
    fi

    # Touch network config files to join networks
    ${lib.concatMapStrings (netId: ''
      touch "/var/lib/zerotier-one/networks.d/${netId}.conf"
    '') cfg.joinNetworks}

    # Handle local.conf
    ${lib.optionalString (cfg.localConf != { }) ''
      # Backup existing local.conf if it was manually modified
      if [ -f "${localConfFilePath}" ] && [ ! -L "${localConfFilePath}" ]; then
        mv "${localConfFilePath}" "${localConfFilePath}.bak"
      fi
      # Remove old symlink if present
      rm -f "${localConfFilePath}"
      ln -s "${localConfFile}" "${localConfFilePath}"
    ''}
  '';
in
{
  options.services.zerotierone = {
    enable = lib.mkEnableOption "ZeroTierOne";

    joinNetworks = lib.mkOption {
      default = [ ];
      example = [ "a8a2c3c10c1a68de" ];
      type = lib.types.listOf lib.types.str;
      description = ''
        List of ZeroTier Network IDs to join on startup.
        Note that networks are only ever joined, but not automatically left after removing them from the list.
        To remove networks, use the ZeroTier CLI: `zerotier-cli leave <network-id>`
      '';
    };

    port = lib.mkOption {
      default = 9993;
      type = lib.types.port;
      description = ''
        Network port used by ZeroTier.
      '';
    };

    package = lib.mkPackageOption pkgs "zerotierone" { };

    localConf = lib.mkOption {
      default = { };
      description = ''
        Optional configuration to be written to the Zerotier JSON-based local.conf.
        If set, the configuration will be symlinked to `/var/lib/zerotier-one/local.conf` at build time.
        To understand the configuration format, refer to <https://docs.zerotier.com/config/#local-configuration-options>.
      '';
      example = {
        settings.allowTcpFallbackRelay = false;
      };
      type = settingsFormat.type;
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    launchd.daemons.zerotierone = {
      # Run pre-start script before daemon, then exec zerotier-one
      script = ''
        ${preStartScript}
        exec ${cfg.package}/bin/zerotier-one -p${toString cfg.port}
      '';

      serviceConfig = {
        Label = "com.zerotier.one";
        RunAtLoad = true;
        KeepAlive = true;
        WorkingDirectory = "/var/lib/zerotier-one";
        StandardOutPath = "/var/log/zerotier-one.log";
        StandardErrorPath = "/var/log/zerotier-one.log";
      };
    };
  };
}
