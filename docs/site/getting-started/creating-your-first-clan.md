## Creating your first Clan

### Summary

Ready to manage your fleet of machines?

In this guide, we will create a declarative infrastructure using **Clan**, **git**, and **Nix Flakes**.

At the end of this getting started guide, you will have a centrally managed fleet of Clan machines at your disposal.

If you want to [migrate your existing systems](../guides/migrations/convert-existing-NixOS-configuration.md) instead of following this guide for a completely fresh setup, please find the corresponding links in our Guides database instead. Note that you can also always migrate your existing systems into the new Clan after following this getting started guide, too.


### Requirements

* **Expected knowledge levels for this guide:**
    Linux 2/5 - NixOS 0/5 - Computer Networks 1/5

* **Estimated time for this step:** 20 minutes

* **One Setup Machine**: A Linux machine from which the setup commands will be run. We recommend using NixOS for the Setup Machine. It can be an existing admin laptop or a completely new cloud VM, whatever you personally prefer. The Setup Machine will NOT be part of the Clan initially. It is the primary, external management machine.

    !!! Warning "Hardware and Operating System Recommendations" 
        We are currently working on more refined operating system recommendations.

        - Minimum system requirements: 2 CPUs, 4GB RAM, 30gb HDD space, network interface

        - We currently recommend NixOS 25.11 for this guide, but other Linux systems are supported, too.

        - Root user access will be required throughout the whole setup.


* **Nix**: The Nix package manager installed on your Setup Machine.

    ??? info "**How to install Nix**"

        **On Linux (or macOS):**

        1.  Run the recommended installer:
            ```shellSession
            curl --proto '=https' --tlsv1.2 -sSf -L https://artifacts.nixos.org/nix-installer | sh -s -- install
            ```

        2.  After installation, ensure flakes are enabled by adding this line to `~/.config/nix/nix.conf`:
            ```ini
            experimental-features = nix-command flakes
            ```

        **On NixOS:**

        Nix is already installed.
        You only need to enable flakes for your user via `nano /etc/nixos/configuration.nix`:

        ```nix
        {
          nix.settings.experimental-features = [ "nix-command" "flakes" ];
        }
        ```
        Then, run `nixos-rebuild switch` to apply the changes.

*  **[direnv](https://direnv.net/)**: Many commands in this guide will require direnv to be installed on your Setup Machine.

    ??? info "**How to install direnv**"

        === "NixOS (recommended)"
            1. Add the required lines to your `configuration.nix`:

                ```nix
                {
                  programs.direnv.enable = true;
                  programs.direnv.nix-direnv.enable = true;
                }
                ```

            2. Run:

                ```bash
                sudo nixos-rebuild switch
                ```

            3. Reboot your system.

            4. Verify installation:

                ```bash
                direnv --version
                ```

        === "Other Linux"
            1. Install direnv:

                ```bash
                sudo apt install direnv
                ```
                or for Arch:
                ```bash
                sudo pacman -S direnv
                ```

            2. Add a hook to your shell:

                ```bash
                echo 'eval "$(direnv hook bash)"' >> ~/.bashrc
                ```
                or for zsh:
                ```bash
                echo 'eval "$(direnv hook zsh)"' >> ~/.zshrc
                ```

            3. Restart your shell and then allow direnv for the current folder to test if it worked:

                ```bash
                direnv allow
                ```

* **Target Machine(s)**: Any number of physical and / or virtual Linux or macOS machines with SSH root access to. The minimum hardware requirements are equal to the Setup Machine specs above.


* **SSH Keys On Setup Machine**: If not already done, generate a key pair for your root user on the Setup Machine.

    ??? info "**Find or generate your keys**"

        1.  As root, check if a key already exists:
            ```shellSession
            cat /root/.ssh/id_ed25519.pub
            ```

        2.  If not, generate one:
            ```shellSession
            ssh-keygen -t ed25519
            ```


* **In Case of Physical Target Machine(s):** A USB drive with at least 1.5GB total space (all data on it will be lost)


### Create a New Clan

A "Clan" is the top level concept of the environment you are building.

In your Clan, you will create and manage your machines, users, and services. It can later also define the relation between services and machines via roles.

1. Navigate to your desired directory:

    ```shellSession
    cd <MY-DIRECTORY>
    ```

2. Create a new Clan flake:

    **Note:** This creates a new directory in your current location. Depending on your connection speed, this step may take a few minutes.

    ```shellSession
    nix run "https://git.clan.lol/clan/clan-core/archive/main.tar.gz#clan-cli" --refresh -- init
    ```

3. Enter a **name** in the prompt, for example `MY-NEW-CLAN`:

    ```{.shellSession .no-copy}
    Enter a name for the new clan: MY-NEW-CLAN
    ```

4. Make sure to save your generated age key externally! This key will be required to access your Clan from additional setup devices later on. If lost, the Clan's encrypted secrets CANNOT BE ACCESSED anymore!!

## Project Structure

Your new directory, `MY-NEW-CLAN`, should contain the following structure:

```
MY-NEW-CLAN/
├── clan.nix
├── flake.lock
├── flake.nix
├── modules/
└── sops/
```

!!! note "Templates"
    This is the structure for the `default` template.

    Use `clan templates list` and `clan templates --help` for available templates & more. Keep in mind that the exact files may change as templates evolve.


### Activating the Environment

To get started, `cd` into your new project directory.

```shellSession
cd MY-NEW-CLAN
```

Now, activate the environment using one of the following methods.

=== "Automatic (direnv, recommended)"
    If you installed direnv correctly following the required steps before, you should be presented with an error message now:

    `direnv: error /MY-DIRECTORY/MY-NEW-CLAN/.envrc is blocked. Run direnv allow to approve its content`

    To continue, simply allow direnv in your Clan directory:

    ```bash
    direnv allow
    ```

=== "Manual (nix develop)"
    Run nix develop to load the environment manually:

    ```bash
    nix develop
    ```

### Optional: Renaming Your Clan

You can now change the default name and top level domain by editing the `meta.name` and `meta.domain` fields in your `clan.nix` file.

- `meta.name` will reflect the name of your Clan.
- `meta.domain` will function as your internal top level domain. Select something catchy!
- `meta.description` is optional - we recommend using it for easy definitions.

Feel free to customize the highlighted values:

```{.nix title="clan.nix" hl_lines="3 4 5"}
{
  # Ensure this is unique among all clans you want to use.
  meta.name = "MY-NEW-CLAN";
  meta.domain = "MYDOMAIN";
  meta.description = "My selfhosted homelab";
}
```

See [Clan options](../reference/options/clan.md) for all available options.

### Checkpoint

Once your [environment is active](#activating-the-environment), verify that the Clan command is available by running:

```shellSession
clan show
```

You will see the metadata of your new Clan:

```shellSession
Name: MY-NEW-CLAN
Description: My selfhosted homelab
Domain: MYDOMAIN
```

This confirms your setup is working correctly up to this point. 

If you receive an error message for `clan show`, check for syntax errors in your clan.nix file first.

If the command is not recognized, [direnv](#requirements) was not installed correctly.


### Up Next

We will add machines to your freshly created Clan during the next step.
