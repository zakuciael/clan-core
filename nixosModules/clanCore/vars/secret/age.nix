{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  secretLocation = config.clan.core.vars.age.secretLocation;
  clanDir = config.clan.core.settings.directory;
  machineName = config.clan.core.settings.machine.name;

  # Compute the nix store path for an encrypted .age file in the flake repo.
  # Per-machine secrets: secrets/clan-vars/per-machine/{machine}/{generator}/{name}/{name}.age
  # Shared secrets:      secrets/clan-vars/shared/{generator}/{name}/{name}.age
  encryptedSecretSource =
    genName: fileName: isShared:
    let
      relPath =
        if isShared then
          "shared/${genName}/${fileName}"
        else
          "per-machine/${machineName}/${genName}/${fileName}";
      storePath = clanDir + "/secrets/clan-vars/${relPath}/${fileName}.age";
    in
    # Only include if the file exists in the flake; otherwise skip.
    if builtins.pathExists storePath then storePath else null;

  # Collect all secret files with their permissions, grouped by phase
  secretFiles = lib.concatLists (
    lib.mapAttrsToList (
      genName: gen:
      lib.concatLists (
        lib.mapAttrsToList (
          fileName: file:
          let
            src = encryptedSecretSource genName fileName file.share;
          in
          lib.optional (file.secret && file.deploy && src != null) {
            inherit genName fileName src;
            inherit (file)
              owner
              group
              mode
              neededFor
              ;
          }
        ) gen.files
      )
    ) config.clan.core.vars.generators
  );

  # Generate a bash snippet that decrypts and sets permissions for files of a given phase.
  # Source .age files come from the nix store (part of the system closure).
  phaseDecryptSnippet =
    phase: targetDir:
    let
      phaseFiles = lib.filter (f: f.neededFor == phase) secretFiles;
    in
    lib.concatMapStringsSep "\n" (
      f:
      let
        destFile = "${targetDir}/${f.genName}/${f.fileName}";
        destDir = "${targetDir}/${f.genName}";
      in
      ''
        mkdir -p "${destDir}"
        age --decrypt -i "$key" -o "${destFile}" "${f.src}"
        chmod ${f.mode} "${destFile}"
        chown ${f.owner}:${f.group} "${destFile}"
      ''
    ) phaseFiles;

  decryptAgeSecrets = pkgs.writeShellApplication {
    name = "decrypt-age-secrets";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.move-mount-beneath
    ];
    text = ''
      set -efu -o pipefail

      key="$1"       # path to age key file (key.txt)
      target="$2"    # target mount point (e.g. /run/secrets)
      phase="$3"     # phase name (e.g. "services", "users")

      mkdir -p "$target".tmp "$target"
      if mountpoint -q "$target"; then
        # Prepare new mount with secrets
        mount -t tmpfs -o noswap tmpfs "$target".tmp
        chmod 511 "$target".tmp
      else
        mount -t tmpfs -o noswap tmpfs "$target"
        chmod 511 "$target"
        # Point .tmp to the same place since there's no old mount to replace
        ln -sfn "$target" "$target".tmp || true
      fi

      # The effective target for writing files
      if mountpoint -q "$target".tmp && [ "$target".tmp != "$target" ]; then
        effective_target="$target".tmp
      else
        effective_target="$target"
      fi

      # Decrypt and set permissions (generated from Nix, sources from nix store)
      case "$phase" in
        users)
          ${phaseDecryptSnippet "users" "$effective_target"}
          ;;
        services)
          ${phaseDecryptSnippet "services" "$effective_target"}
          ;;
      esac

      # If we used .tmp, atomically move beneath the old mount
      if mountpoint -q "$target".tmp && [ "$(stat -c %d "$target".tmp)" != "$(stat -c %d "$target")" ]; then
        move-mount --detached --beneath "$target".tmp "$target"
        umount --lazy "$target"
        umount -R "$target".tmp
        rmdir "$target".tmp 2>/dev/null || true
      fi
    '';
  };

  decryptActivationSecrets = pkgs.writeShellApplication {
    name = "decrypt-activation-secrets";
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
    ];
    text = ''
      set -efu -o pipefail

      key="$1"       # path to age key file
      target="$2"    # target directory

      # Decrypt and set permissions (generated from Nix, sources from nix store)
      ${phaseDecryptSnippet "activation" "$target"}
    '';
  };

  useSystemdActivation =
    (options.systemd ? sysusers && config.systemd.sysusers.enable)
    || (options.services ? userborn && config.services.userborn.enable);

  normalSecrets = lib.any (
    gen: lib.any (file: file.neededFor == "services") (lib.attrValues gen.files)
  ) (lib.attrValues config.clan.core.vars.generators);
  userSecrets = lib.any (gen: lib.any (file: file.neededFor == "users") (lib.attrValues gen.files)) (
    lib.attrValues config.clan.core.vars.generators
  );
  activationSecrets = lib.any (
    gen: lib.any (file: file.neededFor == "activation") (lib.attrValues gen.files)
  ) (lib.attrValues config.clan.core.vars.generators);

  keyFile = "${secretLocation}/key.txt";
in
{
  _class = "nixos";

  options.clan.core.vars.age = {
    secretLocation = lib.mkOption {
      type = lib.types.path;
      default = "/etc/secret-vars";
      description = ''
        Location where the age machine key is uploaded to.
      '';
    };
  };
  config = {
    clan.core.vars.settings.fileModule =
      lib.mkIf (config.clan.core.vars.settings.secretStore == "age")
        (
          file:
          lib.mkIf file.config.secret {
            path =
              if file.config.neededFor == "users" then
                "/run/user-secrets/${file.config.generatorName}/${file.config.name}"
              else if file.config.neededFor == "services" then
                "/run/secrets/${file.config.generatorName}/${file.config.name}"
              else if file.config.neededFor == "activation" then
                "/run/activation-secrets/${file.config.generatorName}/${file.config.name}"
              else if file.config.neededFor == "partitioning" then
                "/run/partitioning-secrets/${file.config.generatorName}/${file.config.name}"
              else
                throw "unknown neededFor ${file.config.neededFor}";
          }
        );

    system.activationScripts =
      lib.mkIf ((config.clan.core.vars.settings.secretStore == "age") && !useSystemdActivation)
        {
          setupUserSecrets = lib.mkIf userSecrets (
            lib.stringAfter
              [
                "specialfs"
              ]
              ''
                [ -e /run/current-system ] || echo setting up age user secrets...
                ${decryptAgeSecrets}/bin/decrypt-age-secrets \
                  "${keyFile}" \
                  /run/user-secrets \
                  users
              ''
            // lib.optionalAttrs (config.system ? dryActivationScript) {
              supportsDryActivation = true;
            }
          );
          users.deps = lib.mkIf userSecrets [ "setupUserSecrets" ];
          setupSecrets = lib.mkIf normalSecrets (
            lib.stringAfter
              [
                "specialfs"
                "users"
                "groups"
              ]
              ''
                [ -e /run/current-system ] || echo setting up age secrets...
                ${decryptAgeSecrets}/bin/decrypt-age-secrets \
                  "${keyFile}" \
                  /run/secrets \
                  services
              ''
            // lib.optionalAttrs (config.system ? dryActivationScript) {
              supportsDryActivation = true;
            }
          );
          setupActivationSecrets = lib.mkIf activationSecrets (
            lib.stringAfter
              [
                "specialfs"
              ]
              ''
                [ -e /run/current-system ] || echo setting up age activation secrets...
                ${decryptActivationSecrets}/bin/decrypt-activation-secrets \
                  "${keyFile}" \
                  /run/activation-secrets
              ''
            // lib.optionalAttrs (config.system ? dryActivationScript) {
              supportsDryActivation = true;
            }
          );
        };

    systemd.services =
      lib.mkIf ((config.clan.core.vars.settings.secretStore == "age") && useSystemdActivation)
        {
          age-decrypt-user-secrets = lib.mkIf userSecrets {
            wantedBy = [ "systemd-sysusers.service" ];
            before = [ "systemd-sysusers.service" ];
            unitConfig.DefaultDependencies = "no";

            serviceConfig = {
              Type = "oneshot";
              ExecStart = [
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} /run/user-secrets users"
              ];
              RemainAfterExit = true;
            };
          };
          age-decrypt-secrets = lib.mkIf normalSecrets {
            wantedBy = [ "sysinit.target" ];
            after = [ "systemd-sysusers.service" ];
            unitConfig.DefaultDependencies = "no";

            serviceConfig = {
              Type = "oneshot";
              ExecStart = [
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} /run/secrets services"
              ];
              RemainAfterExit = true;
            };
          };
          age-decrypt-activation-secrets = lib.mkIf activationSecrets {
            wantedBy = [ "sysinit.target" ];
            unitConfig.DefaultDependencies = "no";

            serviceConfig = {
              Type = "oneshot";
              ExecStart = [
                "${decryptActivationSecrets}/bin/decrypt-activation-secrets ${keyFile} /run/activation-secrets"
              ];
              RemainAfterExit = true;
            };
          };
        };
  };
}
