{
  lib,
  config,
  pkgs,
  ...
}:
let

  cfg = config.clan.core.postgresql;

  createDatabaseState =
    _serviceName: backupCfg:
    let
      dbName = backupCfg.database;
      folder = "/var/backup/postgres/${dbName}";
      current = "${folder}/pg-dump";
      compression = lib.optionalString (lib.versionAtLeast config.services.postgresql.package.version "16") "--compress=zstd";
    in
    {
      folders = [ folder ];
      preBackupScript = ''
        export PATH=${
          lib.makeBinPath [
            config.services.postgresql.package
            config.systemd.package
            pkgs.coreutils
            pkgs.util-linux
            pkgs.zstd
          ]
        }
        while [[ "$(systemctl is-active postgresql)" == activating ]]; do
          sleep 1
        done

        mkdir -p "${folder}"
        runuser -u postgres -- pg_dump ${compression} --dbname=${dbName} -Fc -c > "${current}.tmp"
        mv "${current}.tmp" ${current}
      '';
      postRestoreScript = ''
        export PATH=${
          lib.makeBinPath [
            config.services.postgresql.package
            config.systemd.package
            pkgs.coreutils
            pkgs.util-linux
            pkgs.zstd
            pkgs.gnugrep
          ]
        }
        while [[ "$(systemctl is-active postgresql)" == activating ]]; do
          sleep 1
        done
        echo "Waiting for postgres to be ready..."
        while ! runuser -u postgres -- psql --port=${builtins.toString config.services.postgresql.settings.port} -d postgres -c "" ; do
          if ! systemctl is-active postgresql; then exit 1; fi
          sleep 0.1
        done

        if [[ -e "${current}" ]]; then
          (
            ${lib.optionalString (backupCfg.stopOnRestore != [ ]) ''
              systemctl stop ${lib.concatStringsSep " " backupCfg.stopOnRestore}
              trap "systemctl start ${lib.concatStringsSep " " backupCfg.stopOnRestore}" EXIT
            ''}

            mkdir -p "${folder}"
            if runuser -u postgres -- psql -d postgres -c "SELECT 1 FROM pg_database WHERE datname = '${dbName}'" | grep -q 1; then
              runuser -u postgres -- dropdb "${dbName}"
            fi
            runuser -u postgres -- pg_restore -C -d postgres "${current}"
          )
        else
          echo No database backup found, skipping restore
        fi
      '';
    };
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "clan" "core" "postgresql" "users" ]
      "Use services.postgresql.ensureUsers instead. See https://search.nixos.org/options?show=services.postgresql.ensureUsers"
    )
    (lib.mkRemovedOptionModule [ "clan" "core" "postgresql" "databases" ]
      "Use services.postgresql.ensureDatabases for database provisioning and clan.core.postgresql.backupDatabases for backup configuration."
    )
  ];

  options.clan.core.postgresql = {

    enable = lib.mkEnableOption "Whether to enable PostgreSQL Server";

    backupDatabases = lib.mkOption {
      description = ''
        Databases to backup and restore. The attribute name is used as the service identifier for clan.core.state.

        Databases must also be defined in services.postgresql.ensureDatabases.
        Users must be defined in services.postgresql.ensureUsers.
      '';
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              database = lib.mkOption {
                type = lib.types.str;
                default = name;
                description = "Database name to backup. Must exist in services.postgresql.ensureDatabases.";
              };
              stopOnRestore = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "List of systemd services to stop before restoring the database.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf cfg.enable {

    assertions = [
      {
        assertion = !config.services.postgresqlBackup.enable;
        message = ''
          clan.core.postgresql.backupDatabases conflicts with services.postgresqlBackup.
          Both modules manage PostgreSQL backups. Disable services.postgresqlBackup when using clan.
        '';
      }
    ]
    ++ lib.mapAttrsToList (serviceName: backupCfg: {
      assertion = lib.elem backupCfg.database config.services.postgresql.ensureDatabases;
      message = ''
        Database '${backupCfg.database}' configured for backup in clan.core.postgresql.backupDatabases.${serviceName}
        must also be listed in services.postgresql.ensureDatabases.
      '';
    }) cfg.backupDatabases;

    clan.core.settings.state-version.enable = true;

    services.postgresql.enable = true;

    services.postgresql.settings = {
      wal_level = "replica";
      max_wal_senders = 3;
    };

    clan.core.state = lib.mapAttrs (
      serviceName: backupCfg: createDatabaseState serviceName backupCfg
    ) cfg.backupDatabases;

    environment.systemPackages = lib.mapAttrsToList (
      _serviceName: backupCfg:
      let
        dbName = backupCfg.database;
        folder = "/var/backup/postgres/${dbName}";
        current = "${folder}/pg-dump";
      in
      pkgs.writeShellScriptBin "postgres-db-restore-command-${dbName}" ''
        export PATH=${
          lib.makeBinPath [
            config.services.postgresql.package
            config.systemd.package
            pkgs.coreutils
            pkgs.util-linux
            pkgs.zstd
            pkgs.gnugrep
          ]
        }
        while [[ "$(systemctl is-active postgresql)" == activating ]]; do
          sleep 1
        done
        echo "Waiting for postgres to be ready..."
        while ! runuser -u postgres -- psql --port=${builtins.toString config.services.postgresql.settings.port} -d postgres -c "" ; do
          if ! systemctl is-active postgresql; then exit 1; fi
          sleep 0.1
        done

        if [[ -e "${current}" ]]; then
          (
            ${lib.optionalString (backupCfg.stopOnRestore != [ ]) ''
              systemctl stop ${builtins.toString backupCfg.stopOnRestore}
              trap "systemctl start ${builtins.toString backupCfg.stopOnRestore}" EXIT
            ''}

            mkdir -p "${folder}"
            if runuser -u postgres -- psql -d postgres -c "SELECT 1 FROM pg_database WHERE datname = '${dbName}'" | grep -q 1; then
              runuser -u postgres -- dropdb "${dbName}"
            fi
            runuser -u postgres -- pg_restore -C -d postgres "${current}"
          )
        else
          echo No database backup found, skipping restore
        fi
      ''
    ) cfg.backupDatabases;
  };
}
