{
  config,
  self,
  lib,
  ...
}:
{
  # Define a minimal test machine for ISO building
  clan.machines = lib.genAttrs' (lib.filter (lib.hasSuffix "linux") config.systems) (system: {
    name = "test-iso-boot-machine-${system}";
    value =
      { lib, modulesPath, ... }:
      {
        nixpkgs.hostPlatform = lib.mkForce system;

        imports = [
          self.clanLib.test.sopsModule
          # Required for the NixOS test driver backdoor (hvc0 shell)
          "${modulesPath}/testing/test-instrumentation.nix"
        ];

        # Fast squashfs compression for test speed
        image.modules.iso.isoImage.squashfsCompression = "zstd -Xcompression-level 1";

        # Enable SSH for boot verification
        services.openssh.enable = true;
        services.openssh.settings.PermitRootLogin = "yes";
        users.users.root.openssh.authorizedKeys.keys = [
          (builtins.readFile ../assets/ssh/pubkey)
        ];

        # Disable vars generators (flake is in /nix/store)
        clan.core.settings.state-version.enable = false;

        system.stateVersion = lib.trivial.release;
      };
  });

  perSystem =
    {
      pkgs,
      lib,
      ...
    }:
    let
      system = pkgs.stdenv.hostPlatform.system;
      machineName = "test-iso-boot-machine-${system}";
      nixosConfig = self.nixosConfigurations.${machineName};

      # The base ISO image (no secrets embedded)
      baseIso = nixosConfig.config.system.build.images.iso;

      # The addFilesScript from clan's ISO module (uses xorriso)
      addFilesScript = nixosConfig.config.clan.core.image.iso.addFilesScript;

      # Relative path to the ISO file within the base ISO output
      # e.g. "iso/nixos-26.05-x86_64-linux.iso"
      filePath = baseIso.passthru.filePath;

      # Static test age key (shared with sopsModule)
      testAgeKey = lib.strings.trim (builtins.readFile ../assets/test-age-key.txt);

      # Build a modified ISO with the age key injected
      isoWithSecrets = pkgs.runCommand "iso-with-secrets" { } ''
        mkdir -p $out/iso

        # Create the secret key file structure matching /var/lib/sops-nix/
        tmpdir=$(mktemp -d)
        mkdir -p "$tmpdir/var/lib/sops-nix"
        printf '%s' "${testAgeKey}" > "$tmpdir/var/lib/sops-nix/key.txt"
        chmod 600 "$tmpdir/var/lib/sops-nix/key.txt"

        # Inject secrets into the ISO using the addFilesScript (xorriso)
        ${addFilesScript}/bin/iso-add-files \
          --source "${baseIso}/${filePath}" \
          --output "$out/iso/test.iso" \
          --extra-path "$tmpdir" /

        rm -rf "$tmpdir"
      '';
    in
    {
      checks = lib.optionalAttrs (pkgs.stdenv.isLinux && system != "aarch64-linux") {
        nixos-test-iso-boot = self.clanLib.test.baseTest {
          name = "iso-boot";

          # No framework-managed nodes; we boot our own QEMU VM
          nodes = { };

          testScript = ''
            iso_path = "${isoWithSecrets}/iso/test.iso"

            # Boot QEMU with the modified ISO
            qemu_cmd = " ".join([
                "${pkgs.qemu_test}/bin/qemu-kvm",
                "-cpu", "max",
                "-m", "2048",
                "-cdrom", iso_path,
                "-nographic",
            ])

            iso_machine = create_machine(start_command=qemu_cmd, name="iso_machine")
            driver.machines.append(iso_machine)

            iso_machine.start()
            iso_machine.wait_for_unit("multi-user.target")
            iso_machine.wait_for_unit("sshd.service")

            # Verify the age key was injected and extracted correctly
            result = iso_machine.succeed("cat /var/lib/sops-nix/key.txt")
            expected = "${testAgeKey}"
            assert result.strip() == expected, f"Key mismatch: got {result.strip()!r}, expected {expected!r}"

            # Verify SSH host keys exist
            iso_machine.succeed("test -f /etc/ssh/ssh_host_ed25519_key")

            print("All ISO boot verifications passed!")
          '';
        } { inherit pkgs self; };
      };
    };
}
