{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  secretLocation = config.clan.core.vars.age.secretLocation;

  decryptAgeSecrets = pkgs.writeShellApplication {
    name = "decrypt-age-secrets";
    runtimeInputs = [
      pkgs.age
      pkgs.jq
      pkgs.coreutils
      pkgs.move-mount-beneath
    ];
    text = ''
      set -efu -o pipefail

      key="$1"       # path to age key file (key.txt)
      src_dir="$2"   # directory containing .age files
      target="$3"    # target mount point (e.g. /run/secrets)
      manifest="$4"  # path to manifest.json
      phase="$5"     # phase name for manifest lookup prefix (e.g. "secrets", "user-secrets")

      if [ ! -d "$src_dir" ]; then
        echo "decrypt-age-secrets: source directory $src_dir does not exist, skipping" >&2
        exit 0
      fi

      # Count .age files
      age_file_count=$(find "$src_dir" -name '*.age' | wc -l)
      if [ "$age_file_count" -eq 0 ]; then
        echo "decrypt-age-secrets: no .age files in $src_dir, skipping" >&2
        exit 0
      fi

      echo "decrypt-age-secrets: decrypting $age_file_count secrets from $src_dir to $target" >&2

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

      find "$src_dir" -name '*.age' | while read -r encrypted_file; do
        # Compute relative path: strip src_dir prefix and .age suffix
        rel="''${encrypted_file#"$src_dir"/}"
        name="''${rel%.age}"

        dest="$effective_target/$name"
        mkdir -p "$(dirname "$dest")"

        age --decrypt -i "$key" -o "$dest" "$encrypted_file"

        # Apply permissions from manifest
        manifest_key="$phase/$name"
        mode=$(jq -r --arg k "$manifest_key" '.[$k].mode // empty' "$manifest" 2>/dev/null || true)
        owner=$(jq -r --arg k "$manifest_key" '.[$k].owner // empty' "$manifest" 2>/dev/null || true)
        group=$(jq -r --arg k "$manifest_key" '.[$k].group // empty' "$manifest" 2>/dev/null || true)

        if [ -n "$mode" ]; then
          # mode is stored as decimal integer in JSON, convert to octal for chmod
          octal_mode=$(printf '%o' "$mode")
          chmod "$octal_mode" "$dest"
        else
          chmod 0400 "$dest"
        fi

        if [ -n "$owner" ] || [ -n "$group" ]; then
          chown "''${owner:-root}:''${group:-root}" "$dest"
        fi
      done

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
      pkgs.jq
      pkgs.coreutils
    ];
    text = ''
      set -efu -o pipefail

      key="$1"       # path to age key file
      src_dir="$2"   # directory containing .age files
      target="$3"    # target directory (not a tmpfs mount)
      manifest="$4"  # path to manifest.json
      phase="$5"     # phase name for manifest lookup prefix

      if [ ! -d "$src_dir" ]; then
        exit 0
      fi

      find "$src_dir" -name '*.age' | while read -r encrypted_file; do
        rel="''${encrypted_file#"$src_dir"/}"
        name="''${rel%.age}"
        dest="$target/$name"
        mkdir -p "$(dirname "$dest")"

        age --decrypt -i "$key" -o "$dest" "$encrypted_file"

        manifest_key="$phase/$name"
        mode=$(jq -r --arg k "$manifest_key" '.[$k].mode // empty' "$manifest" 2>/dev/null || true)
        owner=$(jq -r --arg k "$manifest_key" '.[$k].owner // empty' "$manifest" 2>/dev/null || true)
        group=$(jq -r --arg k "$manifest_key" '.[$k].group // empty' "$manifest" 2>/dev/null || true)

        if [ -n "$mode" ]; then
          octal_mode=$(printf '%o' "$mode")
          chmod "$octal_mode" "$dest"
        else
          chmod 0400 "$dest"
        fi

        if [ -n "$owner" ] || [ -n "$group" ]; then
          chown "''${owner:-root}:''${group:-root}" "$dest"
        fi
      done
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
  manifestFile = "${secretLocation}/manifest.json";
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
                  "${secretLocation}/user-secrets" \
                  /run/user-secrets \
                  "${manifestFile}" \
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
                  "${secretLocation}/secrets" \
                  /run/secrets \
                  "${manifestFile}" \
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
                  "${secretLocation}/activation" \
                  "${secretLocation}/activation" \
                  "${manifestFile}" \
                  activation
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
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} ${secretLocation}/user-secrets /run/user-secrets ${manifestFile} user-secrets"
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
                "${decryptAgeSecrets}/bin/decrypt-age-secrets ${keyFile} ${secretLocation}/secrets /run/secrets ${manifestFile} secrets"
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
                "${decryptActivationSecrets}/bin/decrypt-activation-secrets ${keyFile} ${secretLocation}/activation ${secretLocation}/activation ${manifestFile} activation"
              ];
              RemainAfterExit = true;
            };
          };
        };
  };
}
