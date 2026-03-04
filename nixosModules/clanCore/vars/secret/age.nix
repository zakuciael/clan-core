{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  secretLocation = config.clan.core.vars.age.secretLocation;

  # Collect all secret files with their permissions, grouped by phase
  secretFiles = lib.concatLists (
    lib.mapAttrsToList (
      genName: gen:
      lib.concatLists (
        lib.mapAttrsToList (
          fileName: file:
          lib.optional (file.secret && file.deploy) {
            inherit genName fileName;
            inherit (file) owner group mode neededFor;
          }
        ) gen.files
      )
    ) config.clan.core.vars.generators
  );

  # Generate a bash snippet that decrypts and sets permissions for files of a given phase.
  # The phase name maps to the subdirectory in the upload directory (e.g. "secrets", "user-secrets").
  phaseDecryptSnippet =
    phase: phaseDirName: targetDir:
    let
      phaseFiles = lib.filter (f: f.neededFor == phase) secretFiles;
    in
    lib.concatMapStringsSep "\n" (
      f:
      let
        srcFile = "${secretLocation}/${phaseDirName}/${f.genName}/${f.fileName}.age";
        destFile = "${targetDir}/${f.genName}/${f.fileName}";
        destDir = "${targetDir}/${f.genName}";
      in
      ''
        if [ -f "${srcFile}" ]; then
          mkdir -p "${destDir}"
          age --decrypt -i "$key" -o "${destFile}" "${srcFile}"
          chmod ${f.mode} "${destFile}"
          chown ${f.owner}:${f.group} "${destFile}"
        fi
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
      phase="$3"     # phase dir name (e.g. "secrets", "user-secrets")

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

      # Decrypt and set permissions (generated from Nix)
      case "$phase" in
        user-secrets)
          ${phaseDecryptSnippet "users" "user-secrets" "$effective_target"}
          ;;
        secrets)
          ${phaseDecryptSnippet "services" "secrets" "$effective_target"}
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
      target="$2"    # target directory (not a tmpfs mount)

      # Decrypt and set permissions (generated from Nix)
      ${phaseDecryptSnippet "activation" "activation" "$target"}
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
        Location where the age secrets, machine key, and manifest are uploaded to.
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
                "${secretLocation}/activation/${file.config.generatorName}/${file.config.name}"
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
                  user-secrets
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
                  secrets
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
                  "${secretLocation}/activation"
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
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} /run/user-secrets user-secrets"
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
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} /run/secrets secrets"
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
                "${decryptActivationSecrets}/bin/decrypt-activation-secrets ${keyFile} ${secretLocation}/activation"
              ];
              RemainAfterExit = true;
            };
          };
        };
  };
}
