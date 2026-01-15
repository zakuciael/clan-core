"""Tests for the munix-based VM CLI."""

from pathlib import Path
from typing import TYPE_CHECKING

import pytest
from clan_cli.tests.helpers import cli
from clan_lib.dirs import vm_state_dir
from clan_lib.flake import Flake

if TYPE_CHECKING:
    from .age_keys import KeyPair

no_kvm = not Path("/dev/kvm").exists()


@pytest.mark.skipif(no_kvm, reason="Requires KVM")
@pytest.mark.with_core
def test_run(
    monkeypatch: pytest.MonkeyPatch,
    vm_test_flake: Path,
    age_keys: list["KeyPair"],
) -> None:
    """Test running a VM with secrets deployment."""
    with monkeypatch.context():
        monkeypatch.chdir(vm_test_flake)
        monkeypatch.setenv("SOPS_AGE_KEY", age_keys[0].privkey)

        cli.run(
            [
                "secrets",
                "users",
                "add",
                "user1",
                age_keys[0].pubkey,
            ],
        )
        cli.run(
            [
                "secrets",
                "groups",
                "add-user",
                "admins",
                "user1",
            ],
        )

        # Generate vars/secrets for the machine
        cli.run(
            [
                "vars",
                "generate",
                "--flake",
                str(vm_test_flake),
                "test-vm-deployment",
            ],
        )

        # Get state dir to verify side effects
        flake = Flake(str(vm_test_flake))
        state_dir = vm_state_dir(flake.identifier, "test-vm-deployment")
        marker_file = state_dir / "test-marker"

        # Clean up any previous marker
        if marker_file.exists():
            marker_file.unlink()

        # Run VM and verify secrets are decrypted properly by sops-install-secrets
        cli.run(
            [
                "vms",
                "run",
                "test-vm-deployment",
                "-c",
                "/bin/sh",
                "-c",
                "for i in $(seq 1 30); do test -f /run/secrets/vars/m1_generator/my_secret && break; sleep 0.1; done && grep -q hello /run/secrets/vars/m1_generator/my_secret && echo 'vm-ran-successfully' > /vmstate/test-marker",
            ],
        )

        # Verify the VM actually ran by checking the marker file
        assert marker_file.exists(), "VM did not create marker file"
        assert marker_file.read_text().strip() == "vm-ran-successfully"
