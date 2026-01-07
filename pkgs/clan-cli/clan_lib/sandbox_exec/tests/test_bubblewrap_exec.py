import subprocess
import sys
from pathlib import Path

import pytest
from clan_lib.sandbox_exec import bubblewrap_cmd


@pytest.mark.skipif(sys.platform != "linux", reason="linux only")
def test_bubblewrap_does_not_allow_network_by_default(temp_dir: Path) -> None:
    """Test that sandboxed process can not make calls to external services."""
    script = "nc -z 1.1.1.1 53"

    resolv_conf = Path(temp_dir, "resolv.conf")
    resolv_conf.write_text("nameserver 1.1.1.1\nnameserver 8.8.8.8\n")
    cmd = bubblewrap_cmd(
        script,
        temp_dir,
        resolv_conf_location=resolv_conf,
        extra_bind_dirs=[],
    )
    result = subprocess.run(cmd, check=False, capture_output=True, text=True)
    assert result.returncode != 0, f"Command did not fail: {result.stdout}"
    assert result.returncode == 1, (
        f"Command failed with unexpected code: {result.stderr}"
    )
    assert result.stderr == ""


@pytest.mark.skipif(sys.platform != "linux", reason="linux only")
def test_bubblewrap_allows_network_if_asked_to(temp_dir: Path) -> None:
    """Test that sandboxed process can make calls to external services."""
    r = subprocess.run(
        ["nc", "-z", "1.1.1.1", "53"], check=False, capture_output=True, text=True
    )
    assert "not in theree" in r.stdout + r.stderr
    r = subprocess.run(
        [
            "python",
            "-c",
            'import urllib.request; print(urllib.request.urlopen("https://clan.lol").status)',
        ],
        check=False,
        capture_output=True,
        text=True,
    )
    assert "not in there" in r.stdout + r.stderr
    resolv_conf = Path(temp_dir, "resolv.conf")
    resolv_conf.write_text("nameserver 1.1.1.1\nnameserver 8.8.8.8\n")
    script = "python -c 'import urllib.request; print(urllib.request.urlopen(\"https://clan.lol\").status)'"

    cmd = bubblewrap_cmd(
        script,
        temp_dir,
        allow_network=True,
        resolv_conf_location=resolv_conf,
        extra_bind_dirs=[],
    )
    result = subprocess.run(cmd, check=False, capture_output=True, text=True)
    assert result.returncode == 0, f"Command failed: {result.stderr}"
    assert result.stdout == "200\n"


@pytest.mark.impure
@pytest.mark.skipif(sys.platform != "linux", reason="linux only")
def test_bubblewrap_allows_write_to_tmpdir(temp_dir: Path) -> None:
    """Test that sandboxed process can write to the allowed tmpdir."""
    test_file = temp_dir / "test_output.txt"

    # Create a script that writes to the tmpdir using absolute path
    script = f'echo "test content" > "{test_file}"'

    cmd = bubblewrap_cmd(script, temp_dir)
    result = subprocess.run(cmd, check=False, capture_output=True, text=True)
    assert result.returncode == 0, f"Command failed: {result.stderr}"
    assert test_file.exists(), "File was not created in tmpdir"
    assert test_file.read_text().strip() == "test content"


@pytest.mark.impure
@pytest.mark.skipif(sys.platform != "linux", reason="linux only")
def test_bubblewrap_denies_write_to_home(temp_dir: Path) -> None:
    """Test that sandboxed process cannot write to user home directory."""
    # Try to write to a file in home directory (should be denied)
    forbidden_file = Path.home() / ".sandbox_test_forbidden.txt"
    script = f'echo "forbidden" > "{forbidden_file}" 2>&1 || echo "write denied"'

    try:
        # Ensure the file doesn't exist before test
        if forbidden_file.exists():
            forbidden_file.unlink()

        cmd = bubblewrap_cmd(script, temp_dir)
        result = subprocess.run(
            cmd,
            check=False,
            capture_output=True,
            text=True,
        )

        assert not forbidden_file.exists(), "File was created though not allowed"
        assert "write denied" in result.stdout or result.returncode != 0
    finally:
        # Clean up test file if it was created
        try:
            if forbidden_file.exists():
                forbidden_file.unlink()
        except OSError:
            pass


@pytest.mark.impure
@pytest.mark.skipif(sys.platform != "linux", reason="linux only")
def test_bubblewrap_allows_nix_store_read(temp_dir: Path) -> None:
    """Test that sandboxed process can read from nix store."""
    # Use ls to read from nix store (should work) and write result to file
    success_file = temp_dir / "nix_test.txt"
    script = f'ls $(realpath $(which ls)) >/dev/null 2>&1 && echo "success" > "{success_file}"'

    cmd = bubblewrap_cmd(script, temp_dir)
    result = subprocess.run(cmd, check=False, capture_output=True, text=True)
    assert result.returncode == 0, f"Command failed: {result.stderr}"
    assert success_file.exists(), "Success file was not created"
    assert success_file.read_text().strip() == "success"
