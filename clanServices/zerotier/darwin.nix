# Darwin-specific configuration for zerotier service instances
{
  clanLib,
  roles,
  instanceName,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.clan.core.networking.zerotier;
  ztLib = import ./lib.nix { inherit clanLib roles; } { inherit config lib pkgs; };

  initScript = pkgs.writeShellScript "zerotier-clan-init-${instanceName}" ''
    set -euo pipefail

    mkdir -p /var/lib/zerotier-one

    if [[ -f /var/lib/zerotier-one/identity.secret ]]; then
      hash1=$(shasum -a 256 /var/lib/zerotier-one/identity.secret | cut -d ' ' -f 1)
      hash2=$(shasum -a 256 ${config.clan.core.vars.generators.zerotier.files.zerotier-identity-secret.path} | cut -d ' ' -f 1)
      if [[ "$hash1" != "$hash2" ]]; then
        echo "Identity secret has changed, backing up old identity"
        cp /var/lib/zerotier-one/identity.secret /var/lib/zerotier-one/identity.secret.bac
        cp /var/lib/zerotier-one/identity.public /var/lib/zerotier-one/identity.public.bac || true
        cp ${config.clan.core.vars.generators.zerotier.files.zerotier-identity-secret.path} /var/lib/zerotier-one/identity.secret
        ${config.services.zerotierone.package}/bin/zerotier-idtool getpublic /var/lib/zerotier-one/identity.secret > /var/lib/zerotier-one/identity.public
      fi
    else
      cp ${config.clan.core.vars.generators.zerotier.files.zerotier-identity-secret.path} /var/lib/zerotier-one/identity.secret
      ${config.services.zerotierone.package}/bin/zerotier-idtool getpublic /var/lib/zerotier-one/identity.secret > /var/lib/zerotier-one/identity.public
    fi

    ${lib.optionalString cfg.controller.enable ''
      mkdir -p /var/lib/zerotier-one/controller.d/network
      ln -sfT ${pkgs.writeText "net.json" (builtins.toJSON cfg.settings)} /var/lib/zerotier-one/controller.d/network/${cfg.networkId}.json
    ''}

    ${lib.optionalString (cfg.moon.stableEndpoints != [ ]) ''
      if [[ ! -f /var/lib/zerotier-one/moon.json ]]; then
        ${config.services.zerotierone.package}/bin/zerotier-idtool initmoon /var/lib/zerotier-one/identity.public > /var/lib/zerotier-one/moon.json
      fi
      ${
        pkgs.runCommand "genmoon" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          install -Dm755 ${../../nixosModules/clanCore/zerotier/genmoon.py} $out/bin/genmoon
          patchShebangs $out/bin/genmoon
        ''
      }/bin/genmoon /var/lib/zerotier-one/moon.json ${builtins.toFile "moon.json" (builtins.toJSON cfg.moon.stableEndpoints)} /var/lib/zerotier-one/moons.d
    ''}

    if [[ -d /var/lib/zerotier-one/networks.d ]]; then
      find /var/lib/zerotier-one/networks.d \
        -type f \
        -name "*.conf" \
        -not \( ${
          lib.concatMapStringsSep " -o " (
            netId: ''-name "${netId}.conf"''
          ) config.services.zerotierone.joinNetworks
        } \) \
        -delete || true
    fi
  '';
in
{
  imports = [ ./options.nix ];

  config = lib.mkMerge [
    {
      clan.core.networking.zerotier.networkId = ztLib.networkId;
      clan.core.networking.zerotier.name = instanceName;
    }

    (lib.mkIf (ztLib.networkId != null) {
      services.zerotierone.package = lib.mkDefault (
        pkgs.callPackage ../../pkgs/zerotierone {
          includeController = cfg.controller.enable;
        }
      );

      services.zerotierone = {
        enable = true;
        joinNetworks = [ ztLib.networkId ];
      };

      services.zerotierone.localConf.settings.tcpFallbackRelay = "65.21.12.51/4443";

      environment.etc."zerotier/ip".text =
        config.clan.core.vars.generators.zerotier.files.zerotier-ip.value;

      launchd.daemons."zerotier-clan-init-${instanceName}" = {
        script = toString initScript;
        serviceConfig = {
          Label = "io.clan.zerotier-init.${instanceName}";
          RunAtLoad = true;
          StandardOutPath = "/var/log/zerotier-clan-init-${instanceName}.log";
          StandardErrorPath = "/var/log/zerotier-clan-init-${instanceName}.log";
        };
      };
    })

    (lib.mkIf (ztLib.moonIps != [ ]) {
      launchd.daemons."zerotier-orbit-moons-${instanceName}" = {
        script = ''
          for i in $(seq 1 60); do
            if ${config.services.zerotierone.package}/bin/zerotier-cli status >/dev/null 2>&1; then
              break
            fi
            sleep 0.5
          done
          ${ztLib.orbitMoonsScript}
        '';
        serviceConfig = {
          Label = "io.clan.zerotier-orbit-moons.${instanceName}";
          RunAtLoad = true;
          StandardOutPath = "/var/log/zerotier-orbit-moons-${instanceName}.log";
          StandardErrorPath = "/var/log/zerotier-orbit-moons-${instanceName}.log";
        };
      };
    })

    (lib.mkIf (!cfg.controller.enable && ztLib.networkId != null) {
      clan.core.vars.generators.zerotier = {
        migrateFact = "zerotier";
        files.zerotier-ip.secret = false;
        files.zerotier-identity-secret = { };
        runtimeInputs = [
          config.services.zerotierone.package
          pkgs.python3
        ];
        script = ''
          python3 ${../../nixosModules/clanCore/zerotier/generate.py} --mode identity \
            --ip "$out/zerotier-ip" \
            --identity-secret "$out/zerotier-identity-secret" \
            --network-id ${ztLib.networkId}
        '';
      };
    })

    (lib.mkIf cfg.controller.enable {
      clan.core.vars.generators.zerotier = {
        migrateFact = "zerotier";
        files.zerotier-ip.secret = false;
        files.zerotier-network-id.secret = false;
        files.zerotier-identity-secret = { };
        runtimeInputs = [
          config.services.zerotierone.package
          pkgs.python3
        ];
        script = ''
          source ${(pkgs.callPackage ../../pkgs/minifakeroot { })}/share/minifakeroot/rc
          python3 ${../../nixosModules/clanCore/zerotier/generate.py} --mode network \
            --ip "$out/zerotier-ip" \
            --identity-secret "$out/zerotier-identity-secret" \
            --network-id "$out/zerotier-network-id"
        '';
      };

      clan.core.state.zerotier.folders = [ "/var/lib/zerotier-one" ];
      environment.systemPackages = [ config.clan.core.clanPkgs.zerotier-members ];

      environment.etc."zerotier/network-id".text =
        config.clan.core.vars.generators.zerotier.files.zerotier-network-id.value;
    })

    (lib.mkIf (cfg.controller.enable && config.clan.core.vars.generators ? zerotier) {
      clan.core.networking.zerotier.networkId =
        config.clan.core.vars.generators.zerotier.files.zerotier-network-id.value;
      clan.core.networking.zerotier.settings = ztLib.controllerSettings;
    })

    (lib.mkIf
      (!cfg.controller.enable && ztLib.networkId != null && config.clan.core.vars.generators ? zerotier)
      {
        clan.core.networking.targetHost = lib.mkDefault "root@[${config.clan.core.vars.generators.zerotier.files.zerotier-ip.value}]";
      }
    )
  ];
}
