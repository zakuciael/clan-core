Create a declarative infrastructure using Clan, git, and Nix.

!!! Tip
    To [migrate existing systems](../guides/migrations/convert-existing-NixOS-configuration.md) instead, see the Guides.

### Requirements

* **One Setup Device**: A Linux device from which the setup commands will be run.

    Minimum system requirements: 2 CPUs, 4GB RAM, 30GB HDD, network interface. We recommend NixOS 25.11, but other Linux systems work too. Root access required.


* **Nix**: The Nix package manager installed on your setup device.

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

*  **[direnv](https://direnv.net/)**: Many commands in this guide will require direnv to be installed on your setup device.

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

* **Target Device(s)**: Any number of physical and / or virtual Linux or macOS devices with SSH root access to. The minimum hardware requirements are equal to the setup device specs above.

    If your setup device is running on NixOS, it can also be included in the Clan we are going to build, but we will not address this option in this guide.


* **SSH Keys On Setup Device**: If not already done, generate a key pair for your root user on the setup device.

    ??? info "**Find or generate your keys**"

        1.  As root, check if a key already exists:
            ```shellSession
            cat /root/.ssh/id_ed25519.pub
            ```

        2.  If not, generate one:
            ```shellSession
            ssh-keygen -t ed25519
            ```

* **In Case of Physical Target Device(s):** A USB drive with at least 1.5GB total space (all data on it will be lost)

### Create a New Clan

1. Navigate to your desired directory:

    ```shellSession
    cd <MY-DIRECTORY>
    ```

2. Create a new Clan:

    **Note:** This creates a new directory in your current location.

    ```shellSession
    nix run "https://git.clan.lol/clan/clan-core/archive/main.tar.gz#clan-cli" --refresh -- init
    ```

3. Follow the instructions in your terminal

### Project Structure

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

```shellSession
cd MY-NEW-CLAN
direnv allow
```

This will make the `clan` command available inside your shell

### Checkpoint

Once your [environment is active](#activating-the-environment), verify that the Clan command is available by running:

```shellSession
clan show
```

It should look like this:

```shellSession
Name: MY-NEW-CLAN
Description: None
Domain: mydomain
```

This confirms your setup is working correctly.