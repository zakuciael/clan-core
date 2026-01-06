{
  lib,
  clanLib,
  ...
}:
{
  _class = "clan.service";
  manifest.name = "clan-core/dns-mesher";
  manifest.description = "Collects endpoint exports from all services and generates a lookup table";

  roles.default = {
    description = "Collects all endpoint exports and writes them to a shared file";

    interface = {
      options.dataSmasher = {
        listenPort = lib.mkOption {
          type = lib.types.str;
          default = "8080";
          description = "Port for data-smasher to listen on";
        };
        dataDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/data-smasher";
          description = "Directory for data-smasher to store data";
        };
        zoneKeys = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          default = { };
          description = "Map of domain names to list of allowed SSH ed25519 public keys";
          example = {
            "clan.local" = [ "ssh-ed25519 AAAAC3... user@host" ];
          };
        };
      };
    };

    perInstance =
      {
        roles,
        exports,
        settings,
        ...
      }:
      {

        nixosModule =
          {
            pkgs,
            config,
            ...
          }:

          let
            # Package data-smasher
            data-smasher = pkgs.buildGoModule {
              pname = "data-smasher";
              version = "unstable";
              src = pkgs.fetchFromGitea {
                domain = "git.clan.lol";
                owner = "pinpox";
                repo = "data-smasher";
                rev = "e4c11228786a4df9185af1d30b22daf891581a16";
                hash = "sha256-31FZClkePBNRL6u2obw7pM7w2EYQaafGgxWc7LzHVEY=";
              };
              vendorHash = null;
            };

            # The clan domain TLD
            domain = config.clan.core.settings.domain;

            # Collect all exports from the entire clan (for CNAME entries)
            allExports = clanLib.selectExports (_scope: true) exports;

            # Get all machines with the default role (excluding self) for peer URLs
            allPeerHostnames = lib.filter (h: h != config.networking.hostName) (
              lib.attrNames roles.default.machines
            );

            # Format peers as URLs
            peers = map (
              hostname: "http://${hostname}.${domain}:${settings.dataSmasher.listenPort}"
            ) allPeerHostnames;

            # Domains from zoneKeys
            zoneKeyDomains = lib.attrNames settings.dataSmasher.zoneKeys;

            # Generate data-smasher config from settings.
            # {
            #   "listen_port": "8081",
            #   "data_dir": "./data-node1",
            #   "peers": ["http://localhost:8082"],
            #   "files": {
            #     "testfile": ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKIJjNL69vnxEnWMZxeunap9ou+eV+47WrBH03OadLyt test@data-smasher"]
            #   }
            # }
            dataSmasherConfig = builtins.toJSON {
              listen_port = settings.dataSmasher.listenPort;
              data_dir = settings.dataSmasher.dataDir;
              inherit peers;
              files = settings.dataSmasher.zoneKeys;
            };

            dataSmasherConfigFile = pkgs.writeText "data-smasher-config.json" dataSmasherConfig;

            # Extract endpoints.name from any export that has it, generate CNAME entries
            # Format: local-data: "myservice.foo.tld. CNAME myhost.foo.tld."
            allEndpoints = lib.concatLists (
              lib.mapAttrsToList (
                scopeKey: exportValue:
                let
                  parsed = clanLib.parseScope scopeKey;
                  hostname = parsed.machineName;
                  endpoints = exportValue.endpoints.name or [ ];
                in
                map (endpoint: ''local-data: "${endpoint}.${domain}. CNAME ${hostname}.${domain}."'') endpoints
              ) allExports
            );

            # Create file content with each endpoint on its own line
            entriesContent = lib.concatStringsSep "\n" allEndpoints;

            # Generate local-data entries from networking.hosts
            localDataFromHosts = lib.flatten (
              lib.mapAttrsToList (
                ip: hostnames:
                map (
                  hostname:
                  if lib.hasInfix ":" ip then
                    ''"${hostname}. AAAA ${ip}"'' # IPv6
                  else
                    ''"${hostname}. A ${ip}"'' # IPv4
                ) (lib.filter (h: h != "localhost") hostnames)
              ) config.networking.hosts
            );
          in
          {
            # Create dns-mesher group shared by data-smasher and unbound
            users.groups.dns-mesher = { };

            # Create data-smasher user
            users.users.data-smasher = {
              isSystemUser = true;
              group = "dns-mesher";
              home = settings.dataSmasher.dataDir;
            };

            # Add unbound to dns-mesher group so it can read zone files
            users.users.unbound.extraGroups = [ "dns-mesher" ];

            clan.core.vars.generators.dns-mesher = {

              files."zone.conf".secret = false;
              share = true;

              # Regenerate when exports change
              validation.endpoints = entriesContent;

              runtimeInputs = [ pkgs.coreutils ];

              script = ''
                cat > "$out/zone.conf" << 'EOF'
                local-zone: "${domain}." transparent
                ${entriesContent}
                EOF
              '';
            };

            # Configure nameservers to use unbound for our domains
            networking.nameservers = map (d: "127.0.0.1:5353#${d}") zoneKeyDomains;

            # Tell systemd-resolved to use unbound for our domains
            services.resolved.domains = map (d: "~${d}") zoneKeyDomains;

            # Configure unbound to use our entries
            services.unbound = {
              enable = true;
              # Enable local unbound-control for reloading zones
              localControlSocketPath = "/run/unbound/unbound.ctl";
              settings = {
                server = {
                  port = 5353;
                  # Read zone files from data-smasher's data directory (files are stored as {domain}_{timestamp}.dat)
                  include = "\"${settings.dataSmasher.dataDir}/*.dat\"";
                  interface = [ "127.0.0.1" ];
                  access-control = [ "127.0.0.0/8 allow" ];
                  # Allow forwarding to localhost (systemd-resolved)
                  do-not-query-localhost = "no";
                  # Don't require DNSSEC for our internal domains
                  domain-insecure = map (d: "${d}.") zoneKeyDomains;
                  local-data = localDataFromHosts;
                };
                # Forward everything else to systemd-resolved (handles DHCP-provided DNS)
                forward-zone = [
                  {
                    name = ".";
                    forward-addr = "127.0.0.53@53";
                  }
                ];
              };
            };

            # Allow unbound to access data-smasher's directory through systemd sandbox
            systemd.services.unbound.serviceConfig.BindReadOnlyPaths = [ settings.dataSmasher.dataDir ];

            # Open firewall for data-smasher
            networking.firewall.allowedTCPPorts = [ (lib.toInt settings.dataSmasher.listenPort) ];

            # Create data-smasher directory with group read access for unbound
            systemd.tmpfiles.rules = [
              "d ${settings.dataSmasher.dataDir} 0750 data-smasher dns-mesher -"
            ];

            # Watch for zone file changes and reload unbound
            systemd.paths.unbound-reload-zones = {
              description = "Watch for zone file changes";
              wantedBy = [ "multi-user.target" ];
              pathConfig = {
                PathChanged = settings.dataSmasher.dataDir;
                Unit = "unbound-reload-zones.service";
              };
            };

            systemd.services.unbound-reload-zones = {
              description = "Reload unbound zone configuration";
              after = [ "unbound.service" ];
              serviceConfig = {
                Type = "oneshot";
                ExecStart = "${config.services.unbound.package}/bin/unbound-control -s /run/unbound/unbound.ctl reload";
              };
            };

            systemd.services.data-smasher = {
              description = "Data Smasher - distributed data propagation";
              wantedBy = [ "multi-user.target" ];
              after = [ "network.target" ];

              serviceConfig = {
                ExecStart = "${data-smasher}/bin/data-smasher -config ${dataSmasherConfigFile}";
                Restart = "on-failure";
                RestartSec = "5s";

                # Run as data-smasher user with dns-mesher group
                User = "data-smasher";
                Group = "dns-mesher";
                # Files created group-readable so unbound can read them (rw-r-----)
                UMask = "0027";

                # Hardening
                ProtectSystem = "strict";
                ProtectHome = true;
                PrivateTmp = true;
                NoNewPrivileges = true;
                ReadWritePaths = [ settings.dataSmasher.dataDir ];
              };
            };

          };
      };
  };

  roles.exampleservice = {
    description = "Example role that exports an endpoint";
    interface = {
      options.host = lib.mkOption {
        type = lib.types.str;
        default = "exampleservice";
        description = "The hostname, where the service should run on";
      };
    };

    perInstance =
      {
        settings,
        mkExports,
        ...
      }:
      {

        # Here we create an export
        exports = mkExports {
          endpoints.name = [
            settings.host
          ];
        };

        nixosModule =
          { config, ... }:
          {
            # The service which offers endpoint http://exampleservice.<clan domain>
            services.caddy = {
              enable = true;
              # Use http:// prefix to disable automatic HTTPS
              virtualHosts."http://${settings.host}.${config.clan.core.settings.domain}".extraConfig = ''
                respond * "hello from the exampleservice"
              '';
            };

            # Open firewall for HTTP
            networking.firewall.allowedTCPPorts = [ 80 ];
          };
      };
  };
}
