{
  directory,
  lib,
  clanLib,
  config,
  ...
}@service:
{
  _class = "clan.service";
  manifest.name = "clan-core/yggdrasil";
  manifest.description = "Yggdrasil encrypted IPv6 routing overlay network";
  manifest.readme = builtins.readFile ./README.md;

  exports = lib.mapAttrs' (instanceName: _: {
    name = clanLib.buildScopeKey {
      inherit instanceName;
      serviceName = config.manifest.name;
    };
    value = {
      networking.priority = 2000;
    };
  }) config.instances;

  roles.default = {
    description = "Placeholder role to apply the yggdrasil service";
    interface =
      { lib, ... }:
      {
        options.multicastInterfaces = lib.mkOption {
          type = lib.types.listOf lib.types.attrs;
          default = [ ];
          description = ''
            Interfaces to use for Yggdrasil multicast peer discovery.
            By default, multicast is enabled on all interfaces (empty list).
            To restrict multicast to specific interfaces, add them to this list.
            See https://yggdrasil-network.github.io/configurationref.html#multicastinterfaces
          '';
          example = [
            {
              # Restrict to only VPN interfaces
              Regex = "(wg|zt|tailscale|mycelium|tinc|tun|tap).*";
              Beacon = true;
              Listen = true;
              Port = 5400;
              Priority = 0;
            }
            {
              # Or restrict to ethernet interfaces
              Regex = "(eth|en).*";
              Beacon = true;
              Listen = true;
              Port = 5400;
              Priority = 1024;
            }
            {
              # Or restrict to wifi interfaces
              Regex = "(wl).*";
              Beacon = true;
              Listen = true;
              Port = 5400;
              Priority = 1025;
            }
          ];
        };

        # Ports
        options.ports = lib.mkOption {
          description = "Port configuration for Yggdrasil listeners.";
          default = { };
          type = lib.types.submodule {
            options = {
              tcp = lib.mkOption {
                description = "TCP port, used for the tcp:// yggdrasil listener";
                default = 6443;
                type = lib.types.port;
              };

              quic = lib.mkOption {
                description = "QUIC port, used for the quic:// yggdrasil listener";
                default = 6444;
                type = lib.types.port;
              };

              ws = lib.mkOption {
                description = "Websocket port, used for the ws:// yggdrasil listener";
                default = 6445;
                type = lib.types.port;
              };

              tls = lib.mkOption {
                description = "TLS port, used for the tls:// yggdrasil listener";
                default = 6446;
                type = lib.types.port;
              };
            };
          };
        };

        options.extraPeers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            Additional static peers to configure for this host. If you use a
            VPN clan service, it will automatically be added as peers to other hosts.
            Local peers are also auto-discovered and don't need to be added.
          '';
          example = [
            "tcp://192.168.1.1:6443"
            "quic://192.168.1.1:6444"
            "tls://192.168.1.1:6445"
            "ws://192.168.1.1:6446"
          ];
        };
      };
    perInstance =
      {
        settings,
        roles,
        mkExports,
        exports,
        machine,
        ...
      }:
      {

        exports = mkExports {
          peer.hosts = [
            {
              plain = clanLib.getPublicValue {
                machine = machine.name;
                generator = "yggdrasil";
                file = "address";
                flake = directory;
              };
            }
          ];
        };

        nixosModule =
          {
            config,
            pkgs,
            lib,
            ...
          }:
          with lib;
          let
            # Filter out exports from the local machine and yggdrasil
            # exports to avoid self-connections
            nonLocalExports = clanLib.selectExports (
              scope: scope.serviceName != service.config.manifest.name && scope.machineName != machine.name
            ) exports;

            exportedPeerIPs = concatLists (
              forEach (attrValues nonLocalExports) (
                export:

                # Extract host list from the export
                pipe (export.peer.hosts or [ ]) [

                  # Extract actual IP values from tagged unions
                  (map (
                    hostItem:
                    if hostItem ? plain then
                      hostItem.plain
                    else if hostItem ? var then
                      clanLib.getPublicValue (hostItem.var // { default = ""; })
                    else
                      throw "Unknown host type in export"
                  ))

                  # Get list of IP addresses and strip whitespace (newlines, etc.)
                  (map (ip: trim ip))

                  # Filter out empty IPs
                  (filter (ip: ip != ""))

                  # Create peer URLs for a given IP
                  (concatMap (
                    ip:
                    if (hasSuffix ".onion" ip) then
                      # Tor onion peers use SOCKS proxy
                      # socks:// = TCP (port 6443)
                      # sockstls:// = TLS (port 6446)
                      [
                        "socks://127.0.0.1:9050/${ip}:${toString settings.ports.tcp}"
                        "sockstls://127.0.0.1:9050/${ip}:${toString settings.ports.tls}"
                      ]
                    else if (hasInfix ":" ip) then
                      # We need to add [ ] for IPv6 addresses
                      mapAttrsToList (protocol: port: "${protocol}://[${ip}]:${toString port}") settings.ports
                    else
                      # No [ ] for IPv4 addresses
                      mapAttrsToList (protocol: port: "${protocol}://${ip}:${toString port}") settings.ports
                  ))
                ]
              )
            );

            exportedPeers = exportedPeerIPs;

            # Collect public keys from all machines in the role
            allowedPublicKeys = pipe (attrNames roles.default.machines) [
              (map (
                machine:
                trim (
                  clanLib.getPublicValue {
                    flake = config.clan.core.settings.directory;
                    inherit machine;
                    generator = "yggdrasil";
                    file = "publicKey";
                    default = "";
                  }
                )
              ))
              (filter (key: key != ""))
            ];

            # Collect Yggdrasil IPv6 addresses from all machines in the role
            allowedYggdrasilIPs = pipe (attrNames roles.default.machines) [
              (map (
                machine:
                trim (
                  clanLib.getPublicValue {
                    flake = config.clan.core.settings.directory;
                    inherit machine;
                    generator = "yggdrasil";
                    file = "address";
                    default = "";
                  }
                )
              ))
              (filter (ip: ip != ""))
            ];

          in
          {

            # Set <yggdrasil ip> <hostname>.<domain> for all hosts.
            # Networking modules will then add themselves as peers, so we can
            # always use this to resolve a host via the best possible route,
            # doing fail-over if needed.
            networking.extraHosts = concatStringsSep "\n" (
              filter (n: n != "") (
                map (
                  name:
                  let
                    ip = clanLib.getPublicValue {
                      flake = config.clan.core.settings.directory;
                      machine = name;
                      generator = "yggdrasil";
                      file = "address";
                      default = "";
                    };
                  in
                  "${ip} ${name}.${config.clan.core.settings.domain}"
                ) (attrNames roles.default.machines)
              )
            );

            clan.core.vars.generators.yggdrasil = {

              files.privateKey = { };
              files.publicKey.secret = false;
              files.address.secret = false;

              runtimeInputs = with pkgs; [
                yggdrasil
                jq
                openssl
                xxd
              ];

              script = ''
                # Generate private key
                openssl genpkey -algorithm Ed25519 -out $out/privateKey

                # Extract raw 32-byte public key and convert to hex.
                # The DER format has a 12-byte header, skip it to get the raw
                # key bytes
                openssl pkey -in $out/privateKey -pubout -outform DER | \
                  tail -c +13 | xxd -p -c 64 | tr -d '\n' > $out/publicKey

                # Derive IPv6 address from key
                echo "{\"PrivateKeyPath\": \"$out/privateKey\"}" | \
                  yggdrasil -useconf -address | tr -d '\n' > $out/address
              '';
            };

            # TODO remove this on next nixpkgs bump and use the secret key file directly
            # Set up credential loading ourselves to work with both old and new nixpkgs modules
            # Use mkForce to override any nixpkgs-set LoadCredential (new module adds its own)
            systemd.services.yggdrasil.serviceConfig.LoadCredential =
              mkForce "private-key:${config.clan.core.vars.generators.yggdrasil.files.privateKey.path}";
            systemd.services.yggdrasil.serviceConfig.BindReadOnlyPaths = mkForce [
              "%d/private-key:/private-key"
            ];

            services.yggdrasil = {
              enable = true;
              openMulticastPort = true;
              # We persist our keys with vars.
              persistentKeys = false;
              settings = {
                Listen = mapAttrsToList (protocol: port: "${protocol}://[::]:${toString port}") settings.ports;
                # Point to the credential-mounted path (works with both old and new modules)
                PrivateKeyPath = "/private-key";
                IfName = "ygg";
                Peers = uniqueStrings (exportedPeers ++ settings.extraPeers);
                AllowedEncryptionPublicKeys = allowedPublicKeys;
                NodeInfoPrivacy = true;
                MulticastInterfaces = settings.multicastInterfaces;
              };
            };
            networking.firewall = with settings.ports; {
              allowedUDPPorts = [
                5400 # Multicast
                quic # QUIC
              ];
              allowedTCPPorts = [
                tcp
                ws # WebSocket
                tls # TLS
              ];

              # Restrict ygg interface to only allow traffic from clan members
              # (iptables)
              extraCommands = mkIf (!config.networking.nftables.enable) ''
                # Create chain for yggdrasil input filtering
                ip6tables -N ygg-input 2>/dev/null || true
                ip6tables -F ygg-input

                # Allow traffic from clan member IPs to continue to port-based firewall rules
                ${concatMapStringsSep "\n    " (
                  ip: "ip6tables -A ygg-input -s ${escapeShellArg ip} -i ygg -j RETURN"
                ) allowedYggdrasilIPs}

                # Drop all other traffic on ygg interface
                ip6tables -A ygg-input -i ygg -j DROP

                # Insert rule at beginning of INPUT chain
                ip6tables -I INPUT -i ygg -j ygg-input
              '';

              extraStopCommands = mkIf (!config.networking.nftables.enable) ''
                # Remove yggdrasil chain on firewall stop
                ip6tables -D INPUT -i ygg -j ygg-input 2>/dev/null || true
                ip6tables -F ygg-input 2>/dev/null || true
                ip6tables -X ygg-input 2>/dev/null || true
              '';
            };

            # Restrict ygg interface to only allow traffic from clan members
            # (nftables)
            networking.nftables.tables.yggdrasil-filter = mkIf config.networking.nftables.enable {
              family = "ip6";
              content = ''
                chain input {
                  type filter hook input priority -10; policy accept;

                  # Only apply to ygg interface
                  iifname "ygg" ip6 saddr {
                    ${concatMapStringsSep ",\n        " (ip: "${ip}") allowedYggdrasilIPs}
                  } counter return comment "allow clan yggdrasil IPs to continue to port-based firewall"

                  # Drop all other traffic on ygg interface
                  iifname "ygg" counter drop comment "block non-clan yggdrasil traffic"
                }
              '';
            };
          };
      };
  };
}
