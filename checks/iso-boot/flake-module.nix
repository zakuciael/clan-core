{
  config,
  self,
  lib,
  ...
}:
{
  # Point to vars directory in this test
  clan.directory = ./.;

  # Add services via inventory
  clan.inventory.instances = {
    tor-test = {
      module.name = "tor";
      roles.server.machines."test-iso-boot-machine-x86_64-linux" = { };
    };

    # Add installer service to get disko, nixos-facter, etc. in the ISO
    installer = {
      module.name = "installer";
      roles.iso.machines."test-iso-boot-machine-x86_64-linux" = { };
    };

    # Add sshd service for SSH access
    admin = {
      module.name = "admin";
      roles.default.machines."test-iso-boot-machine-x86_64-linux" = { };
      roles.default.settings = {
        allowedKeys = {
          "testKey" = builtins.readFile ../assets/ssh/pubkey;
        };
      };
    };
  };

  # Define a minimal test machine for building the iso
  clan.machines = lib.genAttrs' (lib.filter (lib.hasSuffix "linux") config.systems) (system: {
    name = "test-iso-boot-machine-${system}";
    value =
      { lib, ... }:
      {
        nixpkgs.hostPlatform = lib.mkForce system;

        imports = [
          self.clanLib.test.sopsModule # For static age-key
        ];
      };
  });

  perSystem =
    { pkgs, lib, ... }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      machineName = "test-iso-boot-machine-${system}";
      machineConfig = self.clanInternals.machines.${system}.${machineName}.config;
      baseIso = machineConfig.system.clan.iso;
      sshPrivKey = ../assets/ssh/privkey;

      # Static age key used for testing (same as in sopsModule)
      ageSecretKey = "AGE-SECRET-KEY-1PL0M9CWRCG3PZ9DXRTTLMCVD57U6JDFE8K7DNVQ35F4JENZ6G3MQ0RQLRV";

      # Get the secret upload directory path from machine config
      secretUploadDir = machineConfig.clan.core.vars.sops.secretUploadDirectory;

      # Decrypt the SSH host key using sops (same as build.py does)
      decryptedSshKey =
        pkgs.runCommand "decrypted-ssh-key"
          {
            nativeBuildInputs = [
              pkgs.sops
              pkgs.age
            ];
            SOPS_AGE_KEY = ageSecretKey;
          }
          ''
            mkdir -p $out
            sops --decrypt ${./vars/per-machine/test-iso-boot-machine-x86_64-linux/openssh/ssh.id_ed25519/secret} > $out/ssh.id_ed25519
            chmod 600 $out/ssh.id_ed25519
          '';

      # Create the files directory structure for embedding into the ISO
      # This replicates what build.py's populate_dir does
      isoFilesDir = pkgs.runCommand "iso-files-dir" { } ''
        mkdir -p $out/files${secretUploadDir}

        # Write the age key for sops-nix decryption at runtime
        echo "${ageSecretKey}" > $out/files${secretUploadDir}/key.txt
        chmod 600 $out/files${secretUploadDir}/key.txt

        # Write activation-phase secrets (SSH host key)
        mkdir -p $out/files${secretUploadDir}/activation/openssh
        cp ${decryptedSshKey}/ssh.id_ed25519 $out/files${secretUploadDir}/activation/openssh/ssh.id_ed25519
        chmod 600 $out/files${secretUploadDir}/activation/openssh/ssh.id_ed25519

        # Create installer-config.json with file metadata (like build.py does)
        cat > $out/installer-config.json << 'EOF'
        {
          "fileMetadata": {
            "${secretUploadDir}/key.txt": {"owner": "root:root", "permissions": "400"},
            "${secretUploadDir}/activation/openssh/ssh.id_ed25519": {"owner": "root:root", "permissions": "400"}
          }
        }
        EOF
      '';

      # Build the modified ISO with embedded secrets using xorriso
      # This replicates what build.py's _run_xorriso does
      modifiedIso =
        pkgs.runCommand "iso-with-secrets"
          {
            nativeBuildInputs = [ pkgs.xorriso ];
          }
          ''
            mkdir -p $out/iso

            # Find the base ISO file
            base_iso="${baseIso}/iso/${baseIso.isoName}"

            # Run xorriso to embed files (same command as build.py)
            xorriso \
              -indev "$base_iso" \
              -outdev "$out/iso/${baseIso.isoName}" \
              -boot_image any replay \
              -map ${isoFilesDir}/installer-config.json /installer-config.json \
              -map ${isoFilesDir}/files /files \
              -commit_eject all
          '';
    in
    {
      # Expose the modified ISO for manual debugging
      packages = lib.optionalAttrs (pkgs.stdenv.isLinux && !pkgs.stdenv.isAarch64) {
        test-iso-boot-iso = modifiedIso;
        test-iso-boot-base-iso = baseIso;
      };

      checks = lib.optionalAttrs (pkgs.stdenv.isLinux && !pkgs.stdenv.isAarch64) {
        nixos-test-iso-boot = self.clanLib.test.baseTest {
          name = "iso-boot";
          nodes = { };

          testScript = ''
            import subprocess
            import time


            # Use the modified ISO with embedded secrets
            iso_path = "${modifiedIso}/iso/${baseIso.isoName}"

            # SSH command helper
            def ssh_run(cmd, timeout=30):
                """Run a command via SSH on the VM"""
                result = subprocess.run(
                    [
                        "${pkgs.openssh}/bin/ssh",
                        "-o", "StrictHostKeyChecking=no",
                        "-o", "UserKnownHostsFile=/dev/null",
                        "-o", "ConnectTimeout=10",
                        "-i", "${sshPrivKey}",
                        "-p", "2222",
                        "root@127.0.0.1",
                        cmd
                    ],
                    capture_output=True,
                    timeout=timeout
                )
                return result

            def ssh_succeed(cmd, timeout=30):
                """Run a command via SSH, raise on failure"""
                result = ssh_run(cmd, timeout)
                if result.returncode != 0:
                    print(f"Command failed: {cmd}")
                    print(f"stdout: {result.stdout.decode()}")
                    print(f"stderr: {result.stderr.decode()}")
                    raise Exception(f"SSH command failed: {cmd}")
                return result.stdout.decode()

            def wait_for_ssh(timeout=180):
                """Wait for SSH to become available"""
                start = time.time()
                while time.time() - start < timeout:
                    try:
                        result = ssh_run("echo SSH_READY", timeout=5)
                        if result.returncode == 0:
                            print("SSH is ready!")
                            return True
                    except subprocess.TimeoutExpired:
                        pass
                    except Exception:
                        pass
                    print(f"Waiting for SSH... ({int(time.time() - start)}s)")
                    time.sleep(2)
                raise Exception(f"SSH not available after {timeout}s")

            # Start QEMU directly (bypass backdoor mechanism)
            qemu_cmd = [
                "${pkgs.qemu_test}/bin/qemu-kvm",
                "-cpu", "max",
                "-m", "2048",
                "-cdrom", iso_path,
                "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=${pkgs.OVMF.firmware}",
                "-drive", "if=pflash,format=raw,unit=1,readonly=on,file=${pkgs.OVMF.variables}",
                "-netdev", "user,id=net0,hostfwd=tcp::2222-:22",
                "-device", "virtio-net-pci,netdev=net0",
                "-nographic",
                "-serial", "mon:stdio",
            ]

            print("Starting QEMU...")
            print(f"Command: {' '.join(qemu_cmd)}")
            qemu_proc = subprocess.Popen(
                qemu_cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
            )

            try:
                # Wait for SSH to become available
                print("Waiting for VM to boot and SSH to become available...")
                wait_for_ssh(timeout=180)

                # Debug: check authorized_keys and SSH config
                print("\n=== Checking SSH configuration ===")
                print(ssh_succeed("cat /root/.ssh/authorized_keys || echo 'No authorized_keys'"))

                # Basic verification
                print("\n=== Basic verification ===")
                print("whoami:", ssh_succeed("whoami").strip())
                ssh_succeed("test -f /etc/os-release")
                print("OS release check: OK")

                # Verify installer tools
                print("\n=== Verifying installer tools ===")
                print("nixos-install:", ssh_succeed("which nixos-install").strip())
                print("disko:", ssh_succeed("which disko").strip())
                print("nixos-facter:", ssh_succeed("which nixos-facter").strip())

                # Verify secrets are present and have content
                print("\n=== Verifying secrets ===")

                # Check sops-nix key
                print("Checking /var/lib/sops-nix/key.txt...")
                ssh_succeed("test -f /var/lib/sops-nix/key.txt")
                key_content = ssh_succeed("cat /var/lib/sops-nix/key.txt").strip()
                assert key_content.startswith("AGE-SECRET-KEY-"), f"Invalid sops key format: {key_content[:20]}..."
                print("  sops-nix key: OK (valid AGE key)")

                # Check tor secret key (binary file - check size instead of content)
                print("Checking /var/run/secrets/vars/tor_tor-test/hs_ed25519_secret_key...")
                ssh_succeed("test -f /var/run/secrets/vars/tor_tor-test/hs_ed25519_secret_key")
                tor_key_size = ssh_succeed("stat -c %s /var/run/secrets/vars/tor_tor-test/hs_ed25519_secret_key").strip()
                assert int(tor_key_size) > 0, "Tor secret key is empty"
                print(f"  tor secret key: OK ({tor_key_size} bytes)")

                # Check SSH host key
                print("Checking /var/run/secrets/vars/openssh/ssh.id_ed25519...")
                ssh_succeed("test -f /var/run/secrets/vars/openssh/ssh.id_ed25519")
                ssh_key = ssh_succeed("cat /var/run/secrets/vars/openssh/ssh.id_ed25519")
                assert "OPENSSH PRIVATE KEY" in ssh_key, "SSH key doesn't look like a valid private key"
                print("  SSH host key: OK (valid OpenSSH private key)")

                print("\n=== All tests passed! ===")

            finally:
                # Shutdown the VM
                print("\nShutting down VM...")
                qemu_proc.terminate()
                try:
                    qemu_proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    qemu_proc.kill()
                    qemu_proc.wait()
                print("VM shutdown complete.")
          '';
        } { inherit pkgs self; };
      };
    };
}
