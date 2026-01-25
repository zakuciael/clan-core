# Age Backend

The **age** backend provides a simple, direct approach to secret encryption using [age](https://github.com/FiloSottile/age). Unlike the SOPS backend which integrates with sops-nix for on-machine decryption, the age backend decrypts secrets on your admin machine and uploads them to target machines during deployment.

## When to Use the Age Backend

Choose the age backend when:

- You want **simple, direct age encryption** without the complexity of sops-nix
- You prefer to manage recipients directly in your Nix configuration
- Your secrets don't need to be decrypted on-demand on the target machine
- You want secrets stored directly in your repository (encrypted)

Choose the [SOPS backend](../sops/secrets.md) when:

- You need on-machine decryption with sops-nix integration
- You want automatic machine key generation
- You need complex access control with users, machines, and groups

## Quick Start

### 1. Generate an Age Keypair

First, generate an age keypair for encrypting and decrypting secrets:

```bash
age-keygen -o ~/.config/age/key.txt
```

**Output:**

```{.console, .no-copy}
Public key: age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p
```

!!! warning
    Keep your private key safe! If lost, you won't be able to decrypt your secrets.

### 2. Configure the Age Backend

In your `clan.nix` or flake configuration:

```nix
{
  # Select the age backend
  vars.settings.secretStore = "age";

  # Path to your age identity file (private key)
  vars.settings.age.keyFile = ~/.config/age/key.txt;

  # Configure recipients for each machine
  vars.settings.recipients.hosts.my-machine = [
    "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p"
  ];
}
```

### 3. Generate Secrets

Run the generator to create encrypted secrets:

```bash
clan vars generate my-machine
```

Secrets are encrypted and stored in `secrets/clan-vars/` within your repository.

### 4. Deploy

Deploy your machine as usual:

```bash
clan machines update my-machine
```

The age backend will:

1. Decrypt secrets locally using your identity file
2. Package them into tarballs
3. Upload to the target machine
4. Extract to `/run/secrets/` (or configured location)

## Configuration Reference

### Required Options

#### `vars.settings.secretStore`

Set to `"age"` to use the age backend:

```nix
vars.settings.secretStore = "age";
```

#### `vars.settings.age.keyFile`

Path to your age identity (private key) file:

```nix
vars.settings.age.keyFile = ~/.config/age/key.txt;
# Or use a path relative to your flake
vars.settings.age.keyFile = ./secrets/admin-key.txt;
```

#### `vars.settings.recipients.hosts.<machine>`

List of age public keys that can decrypt secrets for a specific machine:

```nix
vars.settings.recipients.hosts.webserver = [
  "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p"
];

vars.settings.recipients.hosts.database = [
  "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p"
  "age1abc123..."  # Additional recipient
];
```

### Optional Options

#### `vars.settings.recipients.default`

Fallback recipients used when no host-specific recipients are configured:

```nix
vars.settings.recipients.default = [
  "age1admin..."  # Used for machines without specific recipients
];
```

!!! note
    Default recipients are only used if `recipients.hosts.<machine>` is **not** set for a machine. They do not combine with host-specific recipients.

#### `clan.core.vars.age.secretLocation`

Location on the target machine where secrets are uploaded (default: `/etc/secret-vars`):

```nix
clan.core.vars.age.secretLocation = "/etc/my-secrets";
```

## Directory Structure

The age backend stores encrypted secrets in your repository:

```
your-clan/
├── clan.nix
├── secrets/
│   └── clan-vars/
│       └── per-machine/
│           └── my-machine/
│               └── openssh/
│                   └── ssh.id_ed25519/
│                       └── ssh.id_ed25519.age
└── vars/
    └── per-machine/
        └── my-machine/
            └── openssh/
                └── ssh.id_ed25519.pub/
                    └── value
```

- **`secrets/`**: Contains age-encrypted secret files (`.age`)
- **`vars/`**: Contains public (non-secret) generated values

## Multiple Recipients

You can specify multiple recipients for a machine. All recipients will be able to decrypt the secrets:

```nix
{
  vars.settings.recipients.hosts.production = [
    # Primary admin
    "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p"
    # Backup admin
    "age1abc123def456..."
    # CI/CD system
    "age1cicd..."
  ];
}
```

## Re-encrypting Secrets

If you need to update recipients (e.g., adding a new admin), use the fix command:

```bash
clan vars fix my-machine
```

This will re-encrypt all secrets with the current recipient configuration.

## Health Checks

The age backend performs health checks before operations:

```bash
clan vars check my-machine
```

This verifies:

- Recipients are configured for the machine
- The identity file exists and is readable

## Troubleshooting

### "No age recipients configured for machine"

Ensure you've set recipients for your machine:

```nix
vars.settings.recipients.hosts.my-machine = [ "age1..." ];
```

### "No age identity file configured"

Set the path to your age private key:

```nix
vars.settings.age.keyFile = ~/.config/age/key.txt;
```

### "Age identity file not found"

The configured identity file doesn't exist. Check:

1. The path in `vars.settings.age.keyFile` is correct
2. The file exists and is readable
3. Generate a new key with `age-keygen` if needed

### Decryption fails

Ensure your identity file contains a private key that matches one of the recipients used during encryption. You can verify the recipients in an encrypted file:

```bash
head -5 secrets/clan-vars/per-machine/my-machine/generator/secret.age
```

## Comparison with SOPS Backend

| Feature | Age Backend | SOPS Backend |
|---------|-------------|--------------|
| Encryption tool | age directly | sops (with age) |
| Secret storage | In repository | In repository |
| Decryption location | Admin machine | Target machine |
| Machine keys | Manual configuration | Auto-generated |
| Access control | Recipients list | Users/machines/groups |
| NixOS integration | Tarball extraction | sops-nix |
| Complexity | Simple | More features |

## See Also

- [Age encryption tool](https://github.com/FiloSottile/age)
- [Vars Overview](../vars-overview.md)
- [SOPS Backend](../sops/secrets.md)
