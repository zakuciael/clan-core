import argparse
import logging
import os
import sys
from pathlib import Path
from typing import TYPE_CHECKING, get_args

from clan_lib.async_run import AsyncContext, AsyncOpts, AsyncRuntime
from clan_lib.errors import ClanError
from clan_lib.flake import require_flake
from clan_lib.flake.flake import Flake
from clan_lib.machines.actions import ListOptions, MachineFilter, list_machines
from clan_lib.machines.list import instantiate_inventory_to_machines
from clan_lib.machines.machines import Machine
from clan_lib.machines.suggestions import validate_machine_names
from clan_lib.machines.update import run_machine_update
from clan_cli.vars.generate import run_generators
from clan_cli.vars.upload import upload_secret_vars
from clan_lib.cmd import run, RunOpts
from clan_lib.nix import nix_command
from clan_lib.network.network import get_best_remote
from clan_lib.nix import nix_config
from clan_lib.ssh.host_key import HostKeyCheck
from clan_lib.ssh.localhost import LocalHost
from clan_lib.ssh.remote import Remote
from clan_lib.vars.generate import run_generators
from clan_lib.vars.generator import Generator

from clan_cli.completions import (
    add_dynamic_completer,
    complete_build_host,
    complete_machines,
    complete_tags,
)

if TYPE_CHECKING:
    from clan_lib.ssh.host import Host

log = logging.getLogger(__name__)


def run_prebuilt_update_with_network(
    machine: Machine,
    prebuilt_system: str,
    host_key_check: HostKeyCheck,
    target_host_override: str | None = None,
) -> None:
    """Deploy a pre-built system closure with clan-specific functionality.
    
    Args:
        machine: The Machine instance to deploy.
        prebuilt_system: Path to the pre-built system closure.
        host_key_check: Host key check mode.
        target_host_override: Optional target host override.
    """
    if target_host_override:
        # Direct connection without network context
        target_host = Remote.from_ssh_uri(
            machine_name=machine.name,
            address=target_host_override,
        ).override(host_key_check=host_key_check)
        run_prebuilt_machine_update(
            machine=machine,
            prebuilt_system=prebuilt_system,
            target_host=target_host,
        )
    else:
        # Use network context
        with get_best_remote(machine) as remote:
            target_host = remote.override(host_key_check=host_key_check)
            run_prebuilt_machine_update(
                machine=machine,
                prebuilt_system=prebuilt_system,
                target_host=target_host,
            )


def run_prebuilt_machine_update(
    machine: Machine,
    prebuilt_system: str,
    target_host: Remote | LocalHost,
) -> None:
    """Update machine with pre-built system closure.
    
    Args:
        machine: The Machine instance to deploy.
        prebuilt_system: Path to the pre-built system closure.
        target_host: Remote object representing the target host.
    """
    with target_host.host_connection() as host:
        # Some operations require root privileges on the target host.
        with host.become_root() as target_host_root:
            # Upload secrets to the target host using root
            upload_secret_vars(machine, target_host_root)
            
            # Copy the pre-built system to the target
            # Preserve PATH from local environment (nix copy runs locally)
            env = target_host_root.nix_ssh_env(os.environ.copy())
            remote_url = f"ssh-ng://{target_host.target}"
            copy_cmd = nix_command([
                "copy",
                "--to", remote_url,
                "--no-check-sigs",
                prebuilt_system,
            ])
            
            run(copy_cmd, RunOpts(
                env=env,
                needs_user_terminal=True,
                error_msg="failed to copy pre-built system",
                prefix=machine.name,
            ))
            
            # Activate the system directly (no evaluation)
            activate_cmd = [f"{prebuilt_system}/bin/switch-to-configuration", "switch"]
            target_host_root.run(activate_cmd, RunOpts(
                needs_user_terminal=True,
                error_msg="failed to activate pre-built system",
                prefix=machine.name,
            ))


def run_update_with_network(
    machine: Machine,
    build_host: Remote | LocalHost | None,
    upload_inputs: bool,
    host_key_check: HostKeyCheck,
    target_host_override: str | None = None,
) -> None:
    """Run machine update with proper network context handling.

    If target_host_override is provided, use it directly.
    Otherwise, use get_best_remote to establish network connection.
    """
    if target_host_override:
        # Direct connection without network context
        target_host = Remote.from_ssh_uri(
            machine_name=machine.name,
            address=target_host_override,
        ).override(host_key_check=host_key_check)
        run_machine_update(
            machine=machine,
            target_host=target_host,
            build_host=build_host,
            upload_inputs=upload_inputs,
        )
    else:
        # Use network context
        with get_best_remote(machine) as remote:
            target_host = remote.override(host_key_check=host_key_check)
            run_machine_update(
                machine=machine,
                target_host=target_host,
                build_host=build_host,
                upload_inputs=upload_inputs,
            )


def requires_explicit_update(m: Machine) -> bool:
    try:
        if m.select("config.clan.deployment.requireExplicitUpdate"):
            return False
    except (ClanError, AttributeError):
        pass

    try:
        # check if the machine has a target host set
        m.target_host  # noqa: B018
    except ClanError:
        return False

    return True


def get_machines_for_update(
    flake: Flake,
    explicit_names: list[str],
    filter_tags: list[str],
) -> list[Machine]:
    all_machines = list_machines(flake)
    machines_with_tags = list_machines(
        flake,
        ListOptions(filter=MachineFilter(tags=filter_tags)),
    )

    if filter_tags and not machines_with_tags:
        msg = f"No machines found with tags: {' AND '.join(filter_tags)}"
        raise ClanError(msg)

    # Implicit update all machines / with tags
    # Using tags is not an explicit update
    if not explicit_names:
        machines_to_update = list(
            filter(
                requires_explicit_update,
                instantiate_inventory_to_machines(
                    flake, {name: m.data for name, m in machines_with_tags.items()}
                ).values(),
            ),
        )
        # all machines that are in the clan but not included in the update list
        machine_names_to_update = [m.name for m in machines_to_update]
        ignored_machines = {
            m_name for m_name in all_machines if m_name not in machine_names_to_update
        }

        if not machines_to_update and ignored_machines:
            print(
                "WARNING: No machines to update.\n"
                "The following defined machines were ignored because they\n"
                "- Require explicit update (see 'requireExplicitUpdate')\n",
                file=sys.stderr,
            )
            for m in ignored_machines:
                print(m, file=sys.stderr)

        return machines_to_update

    # Else: Explicit update
    machines_to_update = []
    valid_names = validate_machine_names(explicit_names, flake)
    for name in valid_names:
        machine = machines_with_tags.get(name)
        if not machine:
            msg = "This is an internal bug"
            raise ClanError(msg)

        machines_to_update.append(
            Machine.from_inventory(name, flake, machine.data),
        )

    return machines_to_update


def update_command(args: argparse.Namespace) -> None:
    try:
        flake = require_flake(args.flake)
        machines_to_update = get_machines_for_update(flake, args.machines, args.tags)

        if args.target_host is not None and len(machines_to_update) > 1:
            msg = "Target Host can only be set for one machines"
            raise ClanError(msg)

        # Prepopulate the cache
        config = nix_config()
        system = config["system"]

        all_machines = list(flake.list_machines_full().values())
        machine_names = [machine.name for machine in all_machines]

        flake.precache(
            [
                *Generator.get_machine_selectors(machine_names),
                f"clanInternals.machines.{system}.{{{','.join(machine_names)}}}.config.clan.deployment.requireExplicitUpdate",
                f"clanInternals.machines.{system}.{{{','.join(machine_names)}}}.config.system.clan.deployment.nixosMobileWorkaround",
            ]
        )

        run_generators(all_machines, generators=None, full_closure=False)

        host_key_check = args.host_key_check

        # Check if using prebuilt system
        if hasattr(args, 'prebuilt_system') and args.prebuilt_system:
            # Resolve path (handles symlinks like ./result)
            prebuilt_path = Path(args.prebuilt_system).resolve()

            # Validate the path exists and points to a nix store path
            if not prebuilt_path.exists():
                msg = f"Prebuilt system path does not exist: {args.prebuilt_system}"
                raise ClanError(msg)

            if not str(prebuilt_path).startswith("/nix/store/"):
                msg = f"Prebuilt system must resolve to a /nix/store path, got: {prebuilt_path}"
                raise ClanError(msg)

            # Prebuilt deployment doesn't support multiple machines at once
            if len(machines_to_update) > 1:
                msg = "Prebuilt system deployment only supports one machine at a time"
                raise ClanError(msg)

            with AsyncRuntime() as runtime:
                for machine in machines_to_update:
                    # Schedule the prebuilt update
                    runtime.async_run(
                        AsyncOpts(
                            tid=machine.name,
                            async_ctx=AsyncContext(prefix=machine.name),
                        ),
                        run_prebuilt_update_with_network,
                        machine=machine,
                        prebuilt_system=str(prebuilt_path),
                        host_key_check=host_key_check,
                        target_host_override=args.target_host,
                    )
                runtime.join_all()
                runtime.check_all()
        else:
            # Standard deployment flow
            with AsyncRuntime() as runtime:
                for machine in machines_to_update:
                    # figure out on which machine to build on
                    build_host: Host | None = None
                    if args.build_host:
                        if args.build_host == "localhost":
                            build_host = LocalHost()
                        else:
                            build_host = Remote.from_ssh_uri(
                                machine_name=machine.name,
                                address=args.build_host,
                            ).override(host_key_check=host_key_check)
                    else:
                        build_host = machine.build_host()

                    # Schedule the update with network handling
                    runtime.async_run(
                        AsyncOpts(
                            tid=machine.name,
                            async_ctx=AsyncContext(prefix=machine.name),
                        ),
                        run_update_with_network,
                        machine=machine,
                        build_host=build_host,
                        upload_inputs=args.upload_inputs,
                        host_key_check=host_key_check,
                        target_host_override=args.target_host,
                    )
                runtime.join_all()
                runtime.check_all()

    except KeyboardInterrupt:
        log.warning("Interrupted by user")
        sys.exit(1)


def register_update_parser(parser: argparse.ArgumentParser) -> None:
    machines_parser = parser.add_argument(
        "machines",
        type=str,
        nargs="*",
        default=[],
        metavar="MACHINE",
        help="Machine to update. If no machines are specified, all machines that don't require explicit updates will be updated.",
    )
    add_dynamic_completer(machines_parser, complete_machines)

    tag_parser = parser.add_argument(
        "--tags",
        nargs="+",
        default=[],
        help="Tags that machines should be queried for. Multiple tags will intersect.",
    )
    add_dynamic_completer(tag_parser, complete_tags)

    parser.add_argument(
        "--host-key-check",
        choices=list(get_args(HostKeyCheck)),
        default="ask",
        help="Host key (.ssh/known_hosts) check mode.",
    )
    parser.add_argument(
        "--target-host",
        type=str,
        help="Address of the machine to update, in the format of user@host:1234.",
    )
    build_host_parser = parser.add_argument(
        "--build-host",
        type=str,
        help=(
            "The machine on which to build the machine configuration.\n"
            "Pass 'localhost' to build on the local machine, or an ssh address like user@host:1234\n"
        ),
    )
    add_dynamic_completer(build_host_parser, complete_build_host)
    parser.add_argument(
        "--upload-inputs",
        action="store_true",
        help=(
            "Upload all flake inputs from the local machine instead of the build host/target host.\n"
            "This is useful if downloading the inputs requires authentication "
            "which is only available to the local machine"
        ),
    )
    parser.add_argument(
        "--prebuilt-system",
        type=str,
        help=(
            "Deploy a pre-built system closure instead of building from source.\n"
            "Provide the path to a built system closure (e.g., /nix/store/...-nixos-system-...).\n"
            "This skips building but still handles clan-specific deployment (secrets, etc.)"
        ),
    )
    parser.set_defaults(func=update_command)
