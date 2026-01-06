{ ... }:
let
  # Hardcoded test public key for testing (must match test-key/test-key.pub)
  publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPkimF3RgKFhqZPMQ1KRDUYWm2xR7nTyUVoXVI505oQm dns-mesher-test";

  # Shared module for hosts and packages
  sharedModule =
    { pkgs, ... }:
    {
      # Add host entries so machines can resolve each other. We assume you can
      # resolve <hostname>.<clan domain>, e.g. by using yggdrasil, /etc/hosts
      # or any other networking module
      networking.hosts = {
        "192.168.1.1" = [ "containerA.test.clan" ];
        "192.168.1.2" = [ "containerB.test.clan" ];
        "192.168.1.3" = [ "containerC.test.clan" ];
      };

      environment.systemPackages = [
        pkgs.dig
        pkgs.curl
        (pkgs.python3.withPackages (ps: [
          ps.cryptography
          ps.requests
        ]))
      ];
    };

in
{
  name = "dns-mesher";

  clan = {
    directory = ./.;

    # We cannot use containers here, because systemd-resolved fails to resolve
    # correctly.
    test.useContainers = false;

    inventory = {
      machines = {

        # Our "admin" machine
        containerA = { };

        # Other machine in the clan
        containerB = { };

        # A machine running a service with exposed endpoint
        containerC = { };
      };

      meta.domain = "test.clan";

      instances.dns-mesher = {
        module.name = "dns-mesher";
        module.input = "self";

        # All machines have the default role with zoneKeys configured
        roles.default.machines = {
          containerA.settings.dataSmasher.zoneKeys = {
            "test.clan" = [ publicKey ];
          };
          containerB.settings.dataSmasher.zoneKeys = {
            "test.clan" = [ publicKey ];
          };
          containerC.settings.dataSmasher.zoneKeys = {
            "test.clan" = [ publicKey ];
          };
        };

        roles.default.extraModules = [ sharedModule ];

        # containerC additionally has the exampleservice role
        roles.exampleservice.machines.containerC = { };
      };
    };
  };

  testScript =
    { ... }:
    let
      sendDataScript = ./send-data.py;
      # Use the hardcoded test key for signing
      privateKeyPath = ./test-key;
    in
    ''
      import time

      start_all()

      machines = [containerA, containerB, containerC]

      for m in machines:
          m.systemctl("start network-online.target")

      for m in machines:
          m.wait_for_unit("network-online.target")

      # Wait for services to be ready
      for m in machines:
          m.wait_for_unit("data-smasher.service")
          m.wait_for_unit("unbound.service")

      # Wait for caddy on containerC (exampleservice)
      containerC.wait_for_unit("caddy.service")

      # Create the zone data content (simulating what dns-mesher would generate)
      zone_content = """local-zone: "test.clan." transparent
      local-data: "exampleservice.test.clan. CNAME containerC.test.clan."
      """

      # Send the zone data to containerA using the hardcoded private key
      containerA.succeed(f"""
        python3 ${sendDataScript} \
          --port 8080 \
          --filename test.clan \
          --data '{zone_content}' \
          --key-file ${privateKeyPath} \
          --host localhost
      """)

      # Give some time for data to propagate
      time.sleep(2)

      # Check that the zone file was received on containerA (files are stored as {filename}_{timestamp}.dat)
      containerA.succeed("ls /var/lib/data-smasher/test.clan_*.dat")

      # Wait for data to propagate to containerB and containerC
      containerB.wait_until_succeeds("ls /var/lib/data-smasher/test.clan_*.dat 2>/dev/null", timeout=30)
      containerC.wait_until_succeeds("ls /var/lib/data-smasher/test.clan_*.dat 2>/dev/null", timeout=30)

      # Wait for unbound to reload (triggered by systemd path unit)
      for m in machines:
          m.wait_until_succeeds("systemctl is-active unbound-reload-zones.path", timeout=10)

      # Give unbound time to reload after file changes
      time.sleep(2)

      # Debug: Check unbound status after reload
      for m in machines:
          status = m.succeed("systemctl status unbound.service || true")
          print(f"{m.name} unbound status: {status}")
          journal = m.succeed("journalctl -u unbound.service --no-pager -n 20 || true")
          print(f"{m.name} unbound journal: {journal}")
          reload_journal = m.succeed("journalctl -u unbound-reload-zones.service --no-pager -n 10 || true")
          print(f"{m.name} reload service journal: {reload_journal}")

      # Make sure unbound is still running
      for m in machines:
          m.wait_for_unit("unbound.service")

      # Test DNS resolution from each container using dig
      for m in machines:
          # Query unbound directly on port 5353
          result = m.succeed("dig @127.0.0.1 -p 5353 exampleservice.test.clan +short")
          print(f"{m.name} dig result: {result.strip()}")
          assert "containerC.test.clan" in result, f"{m.name}: Expected CNAME to containerC.test.clan, got: {result}"

      # Test that we can resolve the A record for containerC (from /etc/hosts via unbound)
      for m in machines:
          result = m.succeed("dig @127.0.0.1 -p 5353 containerC.test.clan +short")
          print(f"{m.name} containerC.test.clan resolves to: {result.strip()}")
          assert "192.168.1.3" in result, f"{m.name}: Expected 192.168.1.3, got: {result}"

      # Test HTTP connectivity to exampleservice via transparent DNS resolution
      for m in machines:
          response = m.succeed("curl -s http://exampleservice.test.clan/")
          print(f"{m.name} curl response: {response.strip()}")
          assert "hello from the exampleservice" in response, f"{m.name}: Unexpected response: {response}"

      print("DNS mesher test completed successfully!")
    '';
}
