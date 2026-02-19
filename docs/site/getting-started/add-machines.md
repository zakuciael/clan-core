You will create a machine so it can be deployed to the target device.

```bash
clan machines create server
```

A dedicated folder will be created at `machines/server`.

Edit the following files:

```{.nix .annotate title="clan.nix" hl_lines="4"}
{
  inventory.machines = {
      server = {
          deploy.targetHost = "root@192.168.XXX.XXX";
          # Define tags here (optional)
          tags = [ ];
      };
  };
}
```

```{.nix .annotate title="machines/server/configuration.nix" hl_lines="3"}
{ config, pkgs, ... }: {
    users.users.root.openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC…"
    ];
}
```

## Checkpoint

Verify that your machines have been created successfully by listing them:

```bash
clan machines list
```

This should display all the machines you've created.
