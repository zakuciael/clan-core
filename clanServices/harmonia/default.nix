{ lib, ... }:
let
  inherit (lib)
    attrNames
    flip
    ;

  varsForInstance = instanceName: pkgs: {
    clan.core.vars.generators."harmonia-${instanceName}" = {
      share = true;
      files.sign-key.secret = true;
      files.sign-key.deploy = false;
      files.pub-key.secret = false;
      script = ''
        ${pkgs.nix}/bin/nix-store --generate-binary-cache-key ${instanceName}-1 \
          $out/sign-key \
          $out/pub-key
      '';
    };
  };
in
{
  _class = "clan.service";
  manifest.name = "clan-core/harmonia";
  manifest.description = "Serve the nix store between machines in your network";
  manifest.readme = builtins.readFile ./README.md;
  manifest.categories = [ "Utility" ];

  roles.server = {
    description = "A harmonia server that exposes its nix store to clients.";

    interface.options = {
      priority = lib.mkOption {
        type = lib.types.int;
        description = ''
          The priority of the cache. Lower values mean higher priority.
          The default is 50, which is a lower priority than cache.nixos.org which has 40.
        '';
        default = 50;
      };
    };

    perInstance =
      { settings, instanceName, ... }:
      {
        nixosModule =
          { config, pkgs, ... }:
          {
            imports = [
              (varsForInstance instanceName pkgs)
            ];

            clan.core.vars.generators."harmonia-${instanceName}-private" = {
              dependencies = [
                "harmonia-${instanceName}"
              ];
              files.sign-key.secret = true;
              script = ''
                cp $in/harmonia-${instanceName}/sign-key $out/sign-key
              '';
            };

            networking.firewall.allowedTCPPorts = [ 5000 ];

            services.harmonia.enable = true;
            # $ nix-store --generate-binary-cache-key cache.yourdomain.tld-1 harmonia.secret harmonia.pub
            services.harmonia.signKeyPaths = [
              config.clan.core.vars.generators."harmonia-${instanceName}-private".files.sign-key.path
            ];
            services.harmonia.settings.priority = settings.priority;
          };
      };
  };

  roles.client = {
    description = "A client using harmonia server as substituters.";

    interface.options = {
      domain = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        description = ''
          The domain name used to join the server.
        '';
        default = null;
      };
    };

    perInstance =
      {
        settings,
        instanceName,
        roles,
        ...
      }:
      {
        nixosModule =
          { config, pkgs, ... }:
          {
            imports = [
              (varsForInstance instanceName pkgs)
            ];

            # trust and use the cache
            nix.settings.substituters =
              let
                domain = config.clan.core.settings.domain;
                dotDomain = if domain != null then ".${domain}" else "";
              in
              flip map (attrNames roles.server.machines) (machineName: "http://${machineName}${dotDomain}:5000");
            nix.settings.trusted-public-keys = [
              config.clan.core.vars.generators."harmonia-${instanceName}".files.pub-key.value
            ];
          };
      };
  };
}
