"""VM runner using munix (muvm/libkrun).

This module provides the `clan vms run` command which runs NixOS machines
in a lightweight microVM using munix.
"""

import argparse
import logging
import os
import subprocess
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory

from clan_lib.dirs import vm_state_dir
from clan_lib.machines.machines import Machine
from clan_lib.nix import nix_test_store
from clan_lib.vars.generate import run_generators

from clan_cli.completions import add_dynamic_completer, complete_machines
from clan_cli.vars.upload import populate_secret_vars

log = logging.getLogger(__name__)


@dataclass
class MunixConfig:
    """Configuration for munix VM settings."""

    graphics: bool
    enable_gpu: bool
    enable_wayland: bool
    enable_pipewire: bool


def get_vm_config(machine: Machine) -> MunixConfig:
    """Get VM configuration from the machine's flake."""
    data = machine.select("config.clan.virtualisation")
    munix = data.get("munix", {})
    return MunixConfig(
        graphics=data.get("graphics", True),
        enable_gpu=munix.get("enableGpu", True),
        enable_wayland=munix.get("enableWayland", True),
        enable_pipewire=munix.get("enablePipewire", True),
    )


def get_secrets(machine: Machine, tmpdir: Path) -> Path:
    """Populate secrets for the machine into a temporary directory."""
    secrets_dir = tmpdir / "secrets"
    secrets_dir.mkdir(parents=True, exist_ok=True)
    populate_secret_vars(machine, secrets_dir)
    return secrets_dir


@dataclass
class RuntimeConfig:
    """Runtime configuration for VM execution."""

    command: list[str] | None = None


def build_munix_command(
    machine: Machine,
    munix_config: MunixConfig,
    secrets_dir: Path,
    state_dir: Path,
    runtime_config: RuntimeConfig,
) -> list[str]:
    """Build the munix command line."""
    # Get the munix wrapper path from the flake
    munix_path = machine.select("config.system.clan.vm.munix")
    if tmp_store := nix_test_store():
        munix_path = str(tmp_store.joinpath(*Path(munix_path).parts[1:]))

    cmd = [str(munix_path) + "/bin/munix"]

    # Add GPU/Wayland/PipeWire flags based on config
    if not munix_config.enable_gpu or not munix_config.graphics:
        cmd.append("--no-gpu")

    if not munix_config.enable_wayland or not munix_config.graphics:
        cmd.append("--no-wayland")

    if not munix_config.enable_pipewire:
        cmd.append("--no-pipewire")

    # Add secrets bind mount (read-only) - sops-nix expects key at /var/lib/sops-nix/key.txt
    cmd.extend(["--ro-bind", str(secrets_dir), "/var/lib/sops-nix"])

    # Add state persistence bind mount
    cmd.extend(["--bind", str(state_dir), "/vmstate"])

    # Add the command to run (if specified)
    # Use -- to separate munix options from command arguments
    if runtime_config.command:
        cmd.append("--")
        cmd.extend(runtime_config.command)

    return cmd


def run_vm(
    machine: Machine,
    munix_config: MunixConfig,
    runtime_config: RuntimeConfig,
) -> int:
    """Run the VM and return the exit code."""
    state_dir = vm_state_dir(machine.flake.identifier, machine.name)
    state_dir.mkdir(parents=True, exist_ok=True)

    with TemporaryDirectory(prefix="clan-vm-secrets-") as tmpdir:
        secrets_dir = get_secrets(machine, Path(tmpdir))

        cmd = build_munix_command(
            machine,
            munix_config,
            secrets_dir,
            state_dir,
            runtime_config,
        )

        machine.debug(f"Running VM with command: {' '.join(cmd)}")

        # Execute munix - it handles its own TTY
        result = subprocess.run(cmd, check=False)
        return result.returncode


def run_command(args: argparse.Namespace) -> None:
    """Entry point for the 'clan vms run' command."""
    machine = Machine(args.machine, args.flake)

    # Generate vars/secrets if needed
    run_generators([machine], generators=None, full_closure=False)

    # Get VM configuration
    munix_config = get_vm_config(machine)

    # Check Wayland availability
    if not os.environ.get("WAYLAND_DISPLAY"):
        munix_config.enable_wayland = False
        munix_config.graphics = False
        log.warning("No WAYLAND_DISPLAY set, disabling graphics")

    runtime_config = RuntimeConfig(
        command=args.command,
    )

    exit_code = run_vm(machine, munix_config, runtime_config)
    if exit_code != 0:
        raise SystemExit(exit_code)


def register_run_parser(parser: argparse.ArgumentParser) -> None:
    """Register the 'run' subcommand parser."""
    machine_action = parser.add_argument(
        "machine",
        type=str,
        help="machine in the flake to run",
    )
    add_dynamic_completer(machine_action, complete_machines)

    parser.add_argument(
        "--command",
        "-c",
        nargs=argparse.REMAINDER,
        help="command to run in the VM (default: bash)",
    )

    parser.set_defaults(func=lambda args: run_command(args))
