{ ... }:
{
  perSystem =
    { ... }:
    {
      clan.nixosTests.postgresql = {

        name = "service-postgresql";

        clan = {
          directory = ./.;

          machines.machine = {
            clan.core.postgresql.enable = true;
            clan.core.postgresql.backupDatabases.test = {};

            services.postgresql.ensureDatabases = [ "test" ];
            services.postgresql.ensureUsers = [
              {
                name = "test";
                ensureDBOwnership = true;
              }
            ];

            clan.core.settings.directory = ./.;
          };
        };

        testScript =
          let
            runpg = "runuser -u postgres -- /run/current-system/sw/bin/psql";
          in
          ''
            start_all()
            machine.wait_for_unit("postgresql")

            # Create a test table
            machine.succeed("${runpg} -c 'CREATE TABLE test (id serial PRIMARY KEY);' test")

            # Insert values
            machine.succeed("${runpg} -d test -c 'INSERT INTO test DEFAULT VALUES;'")

            # Check that we can read them back
            machine.succeed("${runpg} -d test -c 'SELECT * FROM test;'")
          '';
      };
    };
}
