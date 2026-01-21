import json
import logging
import tempfile
from dataclasses import dataclass
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Literal, TypedDict

from clan_lib.async_run import is_async_cancelled
from clan_lib.cmd import run
from clan_lib.errors import ClanError
from clan_lib.machines.machines import Machine
from clan_lib.nix import nix_build, nix_config, nix_shell
from clan_lib.vars.generate import run_generators

log = logging.getLogger(__name__)


class FileMetadata(TypedDict, total=False):
    """Metadata for a file to be installed on the target system.

    Attributes:
        owner: File owner in "user:group" format (default: "root:root")
        permissions: File permissions as octal string (default: "400")

    """

    owner: str
    permissions: str


class InstallerConfig(TypedDict, total=False):
    """Configuration for the NixOS installer ISO.

    Attributes:
        flakeUrl: Flake URL to install automatically (e.g., "github:user/nixos-config")
        fileMetadata: Mapping of target paths to their metadata

    """

    flakeUrl: str
    fileMetadata: dict[str, FileMetadata]


@dataclass
class BuildResult:
    """Result of building a machine configuration."""

    machine_name: str
    build_path: str | None = None
    symlink_path: str | None = None


BuildFormat = Literal["toplevel", "vm", "iso"]


@dataclass
class BuildOptions:
    """Options for building machines."""

    bformat: BuildFormat = "toplevel"
    force: bool = False
    dry_run: bool = False
    no_link: bool = False
    output: Path | None = None


def get_build_target(machine: Machine, build_format: BuildFormat) -> str:
    """Get the nix build target for a machine.

    Special cases:
    - toplevel: config.system.build.toplevel
    - vm: config.system.build.vm
    - other formats: config.system.build.images.{format}
    """
    flake_ref = (
        machine.flake.identifier
        if not machine.flake.is_local
        else str(machine.flake.path)
    )
    # Use clanInternals.machines.<arch>.installer for the installer
    config = nix_config()
    system = config["system"]

    match build_format:
        case "toplevel":
            return f'{flake_ref}#nixosConfigurations."{machine.name}".config.system.build.toplevel'
        case "iso":
            return f'{flake_ref}#clanInternals.machines."{system}"."{machine.name}".config.system.clan.iso'
        case _:
            msg = f"Unsupported build format: {build_format}"
            raise ClanError(msg)


def build_machine(
    machine: Machine,
    options: BuildOptions | None = None,
) -> BuildResult:
    """Build a single machine configuration.

    Args:
        machine: The Machine instance to build.
        options: Build options (format, dry_run, no_link, etc.).

    Returns:
        BuildResult containing build information.

    Raises:
        ClanError: If the build fails or machine is invalid.

    """
    if options is None:
        options = BuildOptions()

    if options.bformat in ("iso",):
        if options.output is None:
            msg = "Output path must be specified for ISO builds"
            raise ClanError(msg)

        if options.force and options.output.exists():
            log.info(f"Removing existing output file: {options.output}")
            options.output.unlink()
        elif options.output.exists():
            msg = f"Output file '{options.output}' already exists."
            raise ClanError(msg)

    build_target = get_build_target(machine, options.bformat)
    nix_options = machine.flake.nix_options if machine.flake.nix_options else []

    build_flags = [build_target, *nix_options]
    if options.dry_run:
        build_flags.append("--dry-run")

    symlink_path = None
    if options.no_link:
        build_flags.append("--no-link")
    else:
        symlink_path = f"result-{machine.name}-{options.bformat}"
        build_flags.extend(["--out-link", symlink_path])

    run_generators([machine], generators=None, full_closure=False)

    cmd = nix_build(build_flags)
    proc = run(cmd)

    if is_async_cancelled():
        msg = "Build cancelled"
        raise ClanError(msg)

    build_path = proc.stdout.strip() if proc.stdout else None

    if build_path is None:
        msg = "Build path should not be None after successful build"
        raise ClanError(msg)

    if options.bformat in ("iso",):
        base_iso = _find_iso_in_build_output(Path(build_path))

        with TemporaryDirectory(prefix="iso-secrets-") as _base_directory:
            base_directory = Path(_base_directory).resolve()
            # files_root will be mapped to /files on the ISO
            # Contents get copied to / on the target system
            files_root = base_directory / "files"
            # Get upload directory from the secret store
            # (e.g., "/var/lib/sops-nix" or "/etc/secrets")
            secrets_target_dir = machine.secret_vars_store.get_upload_directory(
                machine.name
            )
            # Create the target directory structure under files_root
            # e.g., files_root/var/lib/sops-nix/...
            upload_dir = files_root / secrets_target_dir.lstrip("/")
            upload_dir.mkdir(parents=True)
            machine.secret_vars_store.populate_dir(
                machine.name,
                upload_dir,
                phases=["activation", "users", "services"],
            )

            assert options.output is not None  # noqa: S101

            # Generate installer config with metadata for all secret files
            installer_config = _generate_installer_config(files_root)
            _run_xorriso(
                base_iso,
                options.output,
                installer_config=installer_config,
                files_dir=files_root,
            )

    return BuildResult(
        machine_name=machine.name,
        build_path=build_path,
        symlink_path=symlink_path,
    )


def _generate_installer_config(
    files_dir: Path,
) -> InstallerConfig:
    """Generate installer config from a files directory.

    Walks the files directory and creates metadata entries for each file,
    preserving the actual owner and permission bits from the filesystem.

    Args:
        files_dir: Root directory containing files to embed in the ISO.
        flake_url: Optional flake URL for automatic installation.

    Returns:
        InstallerConfig with fileMetadata populated from the directory contents.

    """
    config: InstallerConfig = {}

    file_metadata: dict[str, FileMetadata] = {}

    # Walk through all files in the directory
    for dirpath, _dirnames, filenames in files_dir.walk():
        for filename in filenames:
            file_path = dirpath / filename
            # Calculate target path by removing the files_dir prefix
            target_path = "/" + str(file_path.relative_to(files_dir))

            file_metadata[target_path] = {
                "owner": "root:root",
                "permissions": "400",  # Read-only for owner
            }

    if file_metadata:
        config["fileMetadata"] = file_metadata

    return config


def _find_iso_in_build_output(build_path: Path) -> Path:
    """Find the ISO file in the nix build output directory."""
    iso_dir = build_path / "iso"
    if not iso_dir.exists():
        msg = f"Expected 'iso' directory not found in build output: {build_path}"
        raise ClanError(msg)

    iso_files = list(iso_dir.glob("*.iso"))
    if not iso_files:
        msg = f"No ISO files found in {iso_dir}"
        raise ClanError(msg)

    if len(iso_files) > 1:
        log.warning("Multiple ISO files found, using first: %s", iso_files[0])

    return iso_files[0]


def _run_xorriso(
    base_iso: Path,
    output: Path,
    installer_config: InstallerConfig | None = None,
    files_dir: Path | None = None,
) -> None:
    """Run xorriso to embed configuration into the ISO.

    Args:
        base_iso: Path to the base ISO file to modify.
        output: Path where the modified ISO will be written.
        installer_config: Configuration to embed as installer-config.json.
            Contains flakeUrl for automatic installation and fileMetadata
            for setting ownership/permissions on files.
        files_dir: Directory containing files to copy to the target system.
            Files are copied preserving directory structure (e.g., files/etc/foo
            becomes /etc/foo on the target).

    """
    xorriso_args = [
        "xorriso",
        "-indev",
        str(base_iso),
        "-outdev",
        str(output),
        "-boot_image",
        "any",
        "replay",
    ]

    config_file_path: Path | None = None

    # Create temporary file for config JSON if provided
    if installer_config is not None:
        with tempfile.NamedTemporaryFile(
            mode="w", suffix=".json", delete=False
        ) as config_file:
            json.dump(installer_config, config_file)
            config_file_path = Path(config_file.name)
        xorriso_args.extend(["-map", str(config_file_path), "/installer-config.json"])

    if files_dir is not None:
        xorriso_args.extend(["-map", str(files_dir), "/files"])

    xorriso_args.extend(["-commit_eject", "all"])

    try:
        cmd = nix_shell(["xorriso"], xorriso_args)
        run(cmd)
    finally:
        # Clean up temporary config file
        if config_file_path is not None:
            config_file_path.unlink(missing_ok=True)
