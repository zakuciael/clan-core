import io
import logging
import shutil
import subprocess
import tarfile
from collections.abc import Iterable
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import override

from clan_lib.cmd import Log, RunOpts
from clan_lib.errors import ClanError
from clan_lib.flake import Flake
from clan_lib.ssh.host import Host
from clan_lib.ssh.upload import upload
from clan_lib.vars._types import StoreBase
from clan_lib.vars.generator import Generator, Var

log = logging.getLogger(__name__)


class SecretStore(StoreBase):
    """Age-based secret store that stores encrypted files directly in the repository."""

    @property
    def is_secret_store(self) -> bool:
        return True

    def __init__(self, flake: Flake) -> None:
        super().__init__(flake)
        self._recipients_cache: dict[str, list[str]] = {}

    @property
    def store_name(self) -> str:
        return "age"

    def secrets_dir(self) -> Path:
        return self.clan_dir / "secrets"

    def secret_path(self, generator: Generator, name: str) -> Path:
        """Get the path to an encrypted secret file."""
        rel_path = self.rel_dir(generator, name)
        return self.secrets_dir() / "clan-vars" / rel_path / f"{name}.age"

    def get_recipients(self, machine: str) -> list[str]:
        """Get age recipients for a machine from Nix config."""
        if machine in self._recipients_cache:
            return self._recipients_cache[machine]

        # Fetch host-specific recipients
        host_recipients_dict = self.flake.select_machine(
            machine,
            "config.clan.core.vars.settings.recipients.hosts",
        )
        # Fetch default recipients
        default_recipients = self.flake.select_machine(
            machine,
            "config.clan.core.vars.settings.recipients.default",
        )

        recipients: list[str] = []

        # Add host-specific recipients if configured
        if isinstance(host_recipients_dict, dict) and machine in host_recipients_dict:
            host_recipients = host_recipients_dict[machine]
            if isinstance(host_recipients, list):
                recipients.extend(host_recipients)

        # Fall back to default recipients if no host-specific  are set
        if not recipients and isinstance(default_recipients, list):
            recipients.extend(default_recipients)

        if not recipients:
            msg = (
                f"No age recipients configured for machine '{machine}'. "
                f"Please set vars.settings.recipients.hosts.{machine} or vars.settings.recipients.default in your clan.nix"
            )
            raise ClanError(msg)

        self._recipients_cache[machine] = recipients
        return recipients

    def get_identity(self) -> tuple[str | None, Path | None]:
        """Get the age identity from environment variables.

        Returns a tuple of (key_content, key_file_path).
        Either key_content is set (AGE_KEY) or key_file_path is set (AGE_KEYFILE), but not both.
        """
        import os

        age_key = os.environ.get("AGE_KEY")
        age_keyfile = os.environ.get("AGE_KEYFILE")

        if age_key:
            return (age_key, None)
        if age_keyfile:
            key_path = Path(age_keyfile)
            if not key_path.exists():
                msg = f"AGE_KEYFILE points to non-existent file: {age_keyfile}"
                raise ClanError(msg)
            return (None, key_path)

        msg = (
            "No age identity configured. "
            "Please set the AGE_KEY environment variable with your age private key, "
            "or set AGE_KEYFILE to the path of your age private key file."
        )
        raise ClanError(msg)

    def _run_age_encrypt(
        self,
        value: bytes,
        recipients: list[str],
        output_file: Path,
    ) -> None:
        """Encrypt data with age to the specified recipients."""
        cmd = ["age", "--armor"]
        for recipient in recipients:
            cmd.extend(["-r", recipient])
        cmd.extend(["-o", str(output_file)])

        result = subprocess.run(
            cmd,
            input=value,
            capture_output=True,
            check=False,
        )
        if result.returncode != 0:
            msg = f"Failed to encrypt secret: {result.stderr.decode()}"
            raise ClanError(msg)

    def _run_age_decrypt(self, encrypted_file: Path) -> bytes:
        """Decrypt an age-encrypted file using identity from environment."""
        key_content, key_file = self.get_identity()

        if key_content:
            # Use AGE_KEY content via stdin with -i -
            cmd = ["age", "--decrypt", "-i", "-", str(encrypted_file)]
            result = subprocess.run(
                cmd,
                input=key_content.encode(),
                capture_output=True,
                check=False,
            )
        else:
            # Use AGE_KEYFILE path
            assert key_file is not None
            cmd = ["age", "--decrypt", "-i", str(key_file), str(encrypted_file)]
            result = subprocess.run(
                cmd,
                capture_output=True,
                check=False,
            )

        if result.returncode != 0:
            msg = f"Failed to decrypt {encrypted_file}: {result.stderr.decode()}"
            raise ClanError(msg)
        return result.stdout

    def _set(
        self,
        generator: Generator,
        var: Var,
        value: bytes,
        machine: str,
    ) -> Path | None:
        """Encrypt and store a secret."""
        recipients = self.get_recipients(machine)

        secret_file = self.secret_path(generator, var.name)
        secret_file.parent.mkdir(parents=True, exist_ok=True)

        self._run_age_encrypt(value, recipients, secret_file)

        return secret_file

    def get(
        self,
        generator: Generator,
        name: str,
        cache: dict[Path, bytes] | None = None,
    ) -> bytes:
        """Decrypt and return a secret."""
        secret_file = self.secret_path(generator, name)

        if cache is not None and secret_file in cache:
            return cache[secret_file]

        if not secret_file.exists():
            msg = f"Secret file not found: {secret_file}"
            raise ClanError(msg)

        value = self._run_age_decrypt(secret_file)

        if cache is not None:
            cache[secret_file] = value

        return value

    def exists(self, generator: Generator, name: str) -> bool:
        """Check if a secret exists."""
        return self.secret_path(generator, name).exists()

    def delete(self, generator: Generator, name: str) -> Iterable[Path]:
        """Delete a secret."""
        secret_file = self.secret_path(generator, name)
        deleted_files: list[Path] = []
        if secret_file.exists():
            secret_file.unlink()
            deleted_files.append(secret_file)
            # Clean up empty parent directories
            parent = secret_file.parent
            while parent != self.secrets_dir() and parent.exists():
                if not any(parent.iterdir()):
                    parent.rmdir()
                    deleted_files.append(parent)
                    parent = parent.parent
                else:
                    break
        return deleted_files

    def delete_store(self, machine: str) -> Iterable[Path]:
        """Delete all secrets for a machine."""
        machine_dir = self.secrets_dir() / "clan-vars" / "per-machine" / machine
        deleted_files: list[Path] = []
        if machine_dir.exists():
            # Collect all files before deleting
            deleted_files.extend(
                file for file in machine_dir.rglob("*") if file.is_file()
            )
            shutil.rmtree(machine_dir)
            deleted_files.append(machine_dir)
        return deleted_files

    def generate_hash(self, machine: str) -> bytes:
        """Generate a hash to track upload state."""
        generators = Generator.get_machine_generators([machine], self.flake)

        # Build a manifest of all secrets
        manifest_parts = []
        for generator in generators:
            for file in generator.files:
                if file.secret:
                    secret_file = self.secret_path(generator, file.name)
                    if secret_file.exists():
                        # Include file path and modification time
                        mtime = secret_file.stat().st_mtime
                        manifest_parts.append(f"{secret_file}:{mtime}")

        manifest = "\n".join(sorted(manifest_parts))
        return manifest.encode()

    def needs_upload(self, machine: str, host: Host) -> bool:
        """Check if secrets need to be re-uploaded."""
        local_hash = self.generate_hash(machine)
        if not local_hash:
            return True

        remote_hash = host.run(
            [
                "cat",
                f"{self.get_upload_directory(machine)}/.age_info",
            ],
            RunOpts(log=Log.STDERR, check=False),
        ).stdout.strip()

        if not remote_hash:
            return True

        return local_hash != remote_hash.encode()

    def populate_dir(self, machine: str, output_dir: Path, phases: list[str]) -> None:
        """Prepare decrypted secrets for deployment."""
        vars_generators = Generator.get_machine_generators([machine], self.flake)

        if "users" in phases:
            with tarfile.open(
                output_dir / "secrets_for_users.tar.gz",
                "w:gz",
            ) as user_tar:
                for generator in vars_generators:
                    for file in generator.files:
                        if not file.deploy:
                            continue
                        if not file.secret:
                            continue
                        if file.needed_for != "users":
                            continue
                        tar_file = tarfile.TarInfo(name=f"{generator.name}/{file.name}")
                        content = self.get(generator, file.name)
                        tar_file.size = len(content)
                        tar_file.mode = file.mode
                        user_tar.addfile(tarinfo=tar_file, fileobj=io.BytesIO(content))

        if "services" in phases:
            with tarfile.open(output_dir / "secrets.tar.gz", "w:gz") as tar:
                for generator in vars_generators:
                    dir_exists = False
                    for file in generator.files:
                        if not file.deploy:
                            continue
                        if not file.secret:
                            continue
                        if file.needed_for != "services":
                            continue
                        if not dir_exists:
                            tar_dir = tarfile.TarInfo(name=generator.name)
                            tar_dir.type = tarfile.DIRTYPE
                            tar_dir.mode = 0o511
                            tar.addfile(tarinfo=tar_dir)
                            dir_exists = True
                        tar_file = tarfile.TarInfo(name=f"{generator.name}/{file.name}")
                        content = self.get(generator, file.name)
                        tar_file.size = len(content)
                        tar_file.mode = file.mode
                        tar_file.uname = file.owner
                        tar_file.gname = file.group
                        tar.addfile(tarinfo=tar_file, fileobj=io.BytesIO(content))

        if "activation" in phases:
            for generator in vars_generators:
                for file in generator.files:
                    if file.needed_for == "activation":
                        out_file = (
                            output_dir / "activation" / generator.name / file.name
                        )
                        out_file.parent.mkdir(parents=True, exist_ok=True)
                        content = self.get(generator, file.name)
                        out_file.write_bytes(content)

        if "partitioning" in phases:
            for generator in vars_generators:
                for file in generator.files:
                    if file.needed_for == "partitioning":
                        out_file = output_dir / generator.name / file.name
                        out_file.parent.mkdir(parents=True, exist_ok=True)
                        content = self.get(generator, file.name)
                        out_file.write_bytes(content)

        hash_data = self.generate_hash(machine)
        if hash_data:
            (output_dir / ".age_info").write_bytes(hash_data)

    @override
    def get_upload_directory(self, machine: str) -> str:
        """Get the target directory for secret upload."""
        return self.flake.select_machine(
            machine,
            "config.clan.core.vars.age.secretLocation",
        )

    def upload(self, machine: str, host: Host, phases: list[str]) -> None:
        """Upload decrypted secrets to the target machine."""
        if "partitioning" in phases:
            msg = "Cannot upload partitioning secrets"
            raise NotImplementedError(msg)

        if not self.needs_upload(machine, host):
            log.info("Secrets already uploaded")
            return

        with TemporaryDirectory(prefix="age-upload-") as _tempdir:
            upload_dir = Path(_tempdir).resolve()
            self.populate_dir(machine, upload_dir, phases)
            upload(host, upload_dir, Path(self.get_upload_directory(machine)))

    @override
    def health_check(
        self,
        machine: str,
        generators: list[Generator] | None = None,
        file_name: str | None = None,
    ) -> str | None:
        """Check if secrets are properly configured for the age backend."""
        del generators, file_name  # Unused for basic health check

        # Check if recipients are configured
        try:
            self.get_recipients(machine)
        except ClanError as e:
            return str(e)

        # Check if identity is available via environment
        try:
            self.get_identity()
        except ClanError as e:
            return str(e)

        return None

    @override
    def fix(
        self,
        machine: str,
        generators: list[Generator] | None = None,
        file_name: str | None = None,
    ) -> None:
        """Re-encrypt secrets with updated recipients."""
        if generators is None:
            generators = Generator.get_machine_generators([machine], self.flake)

        recipients = self.get_recipients(machine)

        for generator in generators:
            for file in generator.files:
                if file_name and file.name != file_name:
                    continue
                if not file.secret:
                    continue
                if not self.exists(generator, file.name):
                    continue

                # Decrypt and re-encrypt with current recipients
                secret_file = self.secret_path(generator, file.name)
                value = self._run_age_decrypt(secret_file)
                self._run_age_encrypt(value, recipients, secret_file)
                log.info(f"Re-encrypted {generator.name}/{file.name}")
