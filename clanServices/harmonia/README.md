## Usage

```nix
instances = {
  harmonia = {
    module = {
      name = "harmonia";
      input = "clan-core";
    };

    roles.server.machines."jon" = { };
    roles.client.tags.all = { };
    };
  };
};
```
