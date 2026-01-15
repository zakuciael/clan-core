## Summary

Generate a hardware report for each virtual Target Machine so Clan can deploy to it remotely.


## Requirements
* **Setup Machine**: The same Setup Machine you were using during the previous steps.

* **Target Machine(s)**: Any number of virtual Linux or macOS machines with SSH root access to.

    !!! Warning "Operating System Recommendations"
        We are currently working on more refined operating system recommendations.

        - Minimum system requirements: 2 CPUs, 4GB RAM, 30GB HDD space, network interface

        - We currently recommend NixOS 25.11 for this guide, but other Linux systems are supported, too.

        - Root user access will be required throughout the whole setup.

* **Machine Configuration**: In the previous steps, we defined a Clan, at least one user (e.g. jon) and at least one machine (e.g. jon-machine). These are the minimum requirements for the following VM preparations.

* **kexec**: Clan supports any virtual machine that supports [kexec](https://wiki.archlinux.org/title/Kexec).


!!! warning "NixOS can cause strange issues when booting in certain cloud environments."
    If on Linode: Make sure that the system uses "Direct Disk boot kernel" (found in the configuration panel)


## Generating Hardware Reports

A hardware report needs to be created on each Target Machine before the actual deployment.

The following command will generate the hardware report with [nixos-facter](https://github.com/nix-community/nixos-facter) and write it back into the respective machine folder on your Setup Machine. 

The command will use [kexec](https://wiki.archlinux.org/title/Kexec) to boot the Target Machine into a minimal NixOS environment to gather the hardware information.


```bash
clan machines init-hardware-config $MACHINE_NAME \
  --target-host myuser@$TARGET_IP
```

This command may take a while. You will be prompted to enter the target device's root password during the process.

Do *not* reboot your Target Machine at this point! The system needs to stay in this kexec state for the remote deployment process.

!!! Warning
    After running the above command, be aware that the SSH login user changes from `myuser` to `root`. For subsequent SSH connections to the target device, use `root` as the login user. This change occurs because the system switches to the NixOS kernel using `kexec`.


## Checkpoint: Confirming the Hardware Reports

For each machine, check if the hardware report was saved under `machines/$MACHINE_NAME/facter.json` on your Setup Machine.


## Up Next

After the report is generated for all Target Machines, we will configure the disk layout in the next step and then deploy the machines remotely.
