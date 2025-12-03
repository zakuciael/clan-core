{
  pkgs,
  ...
}:
{
  name = "harmonia";

  clan = {
    directory = ./.;
    inventory = {
      machines.jon = { };
      machines.sara = { };

      instances = {
        harmonia-test = {
          module.name = "@clan/harmonia";
          module.input = "self";

          roles.server = {
            machines."jon" = { };
          };
          roles.client = {
            tags.all = { };
          };
        };
      };
    };
  };

  nodes = {
    jon = { };
    sara = { };
  };

  testScript =
    let
      trivialBuild = ''
        nix-build --expr '
          builtins.derivation {
            name = "hi";
            builder = "/bin/sh";
            args = [ "-c" "echo hi > $out" ];
            system = "${pkgs.stdenv.hostPlatform.system}";
          }
        ' 2>&1
      '';
    in
    ''
      start_all()

      jon.wait_for_unit("harmonia")
      jon.succeed("systemctl status harmonia")

      build_log = jon.succeed("""${trivialBuild}""")
      # Ensure Jon is really building the derivation
      assert "building" in build_log

      build_log = sara.succeed("""${trivialBuild}""")
      # Ensure Sara is **not** building the derivation: substitution works
      assert "building" not in build_log
    '';
}
