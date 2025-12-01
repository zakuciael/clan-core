import argparse
import json
import logging
import subprocess
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory

from clan_lib.dirs import vm_state_dir
from clan_lib.machines.machines import Machine
from clan_lib.nix import nix_shell
from clan_lib.vars.generate import run_generators

from clan_cli.completions import add_dynamic_completer, complete_machines
from clan_cli.vars.upload import populate_secret_vars

log = logging.getLogger(__name__)


def get_secrets(machine: Machine, tmpdir: Path) -> Path:
    """Prepare secrets directory with vars."""
    secrets_dir = tmpdir / "secrets"
    secrets_dir.mkdir(parents=True, exist_ok=True)

    populate_secret_vars(machine, secrets_dir)

    return secrets_dir


def build_munix_command(
    toplevel: Path,
    secrets_dir: Path,
    state_dir: Path,
    bind_mounts: list[tuple[str, str]],
    ro_bind_mounts: list[tuple[str, str]],
    gpu: bool,
    wayland: bool,
    pipewire: bool,
    command: list[str],
) -> list[str]:
    """Build the munix command line."""
    cmd = ["munix"]

    if not gpu:
        cmd.append("--no-gpu")
    if not wayland:
        cmd.append("--no-wayland")
    if not pipewire:
        cmd.append("--no-pipewire")

    # Bind secrets directory (read-only)
    cmd.extend(["--ro-bind", str(secrets_dir), "/etc/secrets"])

    # Bind state directory for persistence
    cmd.extend(["--bind", str(state_dir), "/var/lib/clan-state"])

    # User-specified read-only bind mounts
    for src, dst in ro_bind_mounts:
        cmd.extend(["--ro-bind", src, dst])

    # User-specified bind mounts
    for src, dst in bind_mounts:
        cmd.extend(["--bind", src, dst])

    # The closure path (system toplevel)
    cmd.append(str(toplevel))

    # Command to run in VM
    cmd.extend(command)

    return cmd


def run_command(args: argparse.Namespace) -> None:
    """Main entry point for 'clan vms run' command."""
    machine = Machine(args.machine, args.flake)

    # Generate vars
    run_generators([machine], generators=None, full_closure=False)

    # Get the VM configuration (uses extendModules with munix)
    vm_json_path = Path(machine.select("config.system.clan.vm.create"))
    vm_config = json.loads(vm_json_path.read_text())
    toplevel = Path(vm_config["toplevel"])

    # Set up state directory for persistence
    state_dir = vm_state_dir(args.flake.identifier, machine.name)
    state_dir.mkdir(parents=True, exist_ok=True)

    with ExitStack() as stack:
        # Create temporary directory for secrets
        tmpdir = stack.enter_context(TemporaryDirectory(prefix="clan-vm-"))
        secrets_dir = get_secrets(machine, Path(tmpdir))

        # Parse bind mount arguments
        bind_mounts = []
        if args.bind:
            for bind in args.bind:
                parts = bind.split(":")
                if len(parts) != 2:
                    msg = f"Invalid --bind format: {bind}. Expected SRC:DST"
                    raise ValueError(msg)
                bind_mounts.append((parts[0], parts[1]))

        ro_bind_mounts = []
        if args.ro_bind:
            for bind in args.ro_bind:
                parts = bind.split(":")
                if len(parts) != 2:
                    msg = f"Invalid --ro-bind format: {bind}. Expected SRC:DST"
                    raise ValueError(msg)
                ro_bind_mounts.append((parts[0], parts[1]))

        # Determine command to run
        command = args.command if args.command else ["bash"]

        # Build munix command
        munix_args = build_munix_command(
            toplevel=toplevel,
            secrets_dir=secrets_dir,
            state_dir=state_dir,
            bind_mounts=bind_mounts,
            ro_bind_mounts=ro_bind_mounts,
            gpu=not args.no_gpu,
            wayland=not args.no_wayland,
            pipewire=not args.no_pipewire,
            command=command,
        )

        # Run munix via nix-shell to get the munix package from clan-core's flake input
        cmd = nix_shell(["git+https://git.clan.lol/clan/munix?ref=clan-integration#munix"], munix_args)
        machine.debug(f"Running VM with command: {cmd}")

        # Execute munix (interactive, inherits stdin/stdout/stderr)
        subprocess.run(cmd, check=True)


def register_run_parser(parser: argparse.ArgumentParser) -> None:
    """Register the 'run' subcommand parser."""
    machine_action = parser.add_argument(
        "machine",
        type=str,
        help="Machine in the flake to run",
    )
    add_dynamic_completer(machine_action, complete_machines)

    parser.add_argument(
        "--no-gpu",
        action="store_true",
        default=False,
        help="Disable GPU acceleration",
    )
    parser.add_argument(
        "--no-wayland",
        action="store_true",
        default=False,
        help="Disable Wayland support",
    )
    parser.add_argument(
        "--no-pipewire",
        action="store_true",
        default=False,
        help="Disable PipeWire audio",
    )
    parser.add_argument(
        "--bind",
        action="append",
        type=str,
        metavar="SRC:DST",
        help="Bind mount SRC to DST in the VM (can be repeated)",
    )
    parser.add_argument(
        "--ro-bind",
        action="append",
        type=str,
        metavar="SRC:DST",
        help="Read-only bind mount SRC to DST in the VM (can be repeated)",
    )
    parser.add_argument(
        "command",
        nargs="*",
        help="Command to run in the VM (default: bash)",
    )

    parser.set_defaults(func=run_command)
