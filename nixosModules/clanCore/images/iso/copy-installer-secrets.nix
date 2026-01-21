{ pkgs, ... }:

{

  # Process installer configuration from ISO during system activation
  system.activationScripts.copy-installer-secrets = {

    text = ''
      export PATH=$PATH:${pkgs.util-linux}/bin:${pkgs.gnugrep}/bin:${pkgs.findutils}/bin:${pkgs.coreutils}/bin:${pkgs.jq}/bin
    ''
    + builtins.readFile ./copy-installer-secrets.sh;

    deps = [ ];
  };

}
