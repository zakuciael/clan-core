"""Unit tests for network_status module."""

from __future__ import annotations

import sys
from pathlib import Path
from typing import TYPE_CHECKING
from unittest.mock import MagicMock, patch

if TYPE_CHECKING:
    import pytest

# Add parent directory to path to import the module
sys.path.insert(0, str(Path(__file__).parent.parent))

import network_status


class TestGetHostname:
    """Tests for get_hostname function."""

    def test_returns_nixos_when_file_not_found(self) -> None:
        with patch.object(Path, "read_text", side_effect=FileNotFoundError):
            assert network_status.get_hostname() == "nixos"

    def test_returns_hostname_from_file(self, tmp_path: Path) -> None:
        hostname_file = tmp_path / "hostname"
        hostname_file.write_text("myhost\n")

        with patch.object(Path, "read_text", return_value=hostname_file.read_text()):
            result = network_status.get_hostname()
            assert result == "myhost"

    def test_strips_whitespace(self) -> None:
        with patch.object(Path, "read_text", return_value="  testhost  \n"):
            assert network_status.get_hostname() == "testhost"


class TestCenterText:
    """Tests for center_text function."""

    def test_centers_single_line(self) -> None:
        result = network_status.center_text("hello", 20)
        # "hello" is 5 chars, (20-5)//2 = 7 spaces padding
        assert result == "       hello"

    def test_centers_multiple_lines(self) -> None:
        result = network_status.center_text("ab\ncd", 10)
        lines = result.splitlines()
        assert len(lines) == 2
        # Each 2-char line gets (10-2)//2 = 4 spaces padding
        assert lines[0] == "    ab"
        assert lines[1] == "    cd"

    def test_handles_empty_string(self) -> None:
        result = network_status.center_text("", 20)
        assert result == ""

    def test_handles_line_wider_than_width(self) -> None:
        result = network_status.center_text("very long line", 5)
        # No padding when line is wider than width
        assert result == "very long line"


class TestGetTerminalWidth:
    """Tests for get_terminal_width function."""

    def test_returns_default_on_failure(self) -> None:
        with patch("shutil.get_terminal_size", side_effect=OSError):
            assert network_status.get_terminal_width() == 80


class TestGetIpAddresses:
    """Tests for get_ip_addresses function."""

    def test_filters_loopback(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "lo UNKNOWN 127.0.0.1/8\neth0 UP 192.168.1.1/24"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_ip_addresses()
            # Should only have eth0, not lo
            assert len(addrs) == 1
            assert "192.168.1.1" in addrs[0]

    def test_filters_down_interfaces(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "eth0 DOWN 192.168.1.1/24\neth1 UP 10.0.0.1/24"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_ip_addresses()
            assert len(addrs) == 1
            assert "10.0.0.1" in addrs[0]

    def test_filters_link_local_ipv6(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "eth0 UP 192.168.1.1/24 fe80::1/64"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_ip_addresses()
            assert len(addrs) == 1
            assert "fe80" not in addrs[0]
            assert "192.168.1.1" in addrs[0]


class TestDetectVpnInterfaces:
    """Tests for detect_vpn_interfaces function."""

    def test_detects_wireguard_interfaces(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "3: wg0: <POINTOPOINT,NOARP,UP> mtu 1420"

        with (
            patch("subprocess.run", return_value=mock_result),
            patch.object(Path, "exists", return_value=False),
        ):
            interfaces = network_status.detect_vpn_interfaces()
            assert "wg0" in interfaces

    def test_detects_zerotier_interfaces(self, tmp_path: Path) -> None:
        mock_result = MagicMock()
        mock_result.stdout = ""  # No wireguard

        # Create mock /sys/class/net directory
        net_dir = tmp_path / "net"
        net_dir.mkdir()
        (net_dir / "eth0").mkdir()
        (net_dir / "zt1234abc").mkdir()

        with (
            patch("subprocess.run", return_value=mock_result),
            patch.object(Path, "exists", return_value=True),
            patch.object(
                Path,
                "iterdir",
                return_value=[net_dir / "eth0", net_dir / "zt1234abc"],
            ),
        ):
            interfaces = network_status.detect_vpn_interfaces()
            assert "zt1234abc" in interfaces
            assert "eth0" not in interfaces

    def test_detects_yggdrasil_interfaces(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = ""

        mock_iface = MagicMock()
        mock_iface.name = "ygg"

        with (
            patch("subprocess.run", return_value=mock_result),
            patch.object(Path, "exists", return_value=True),
            patch.object(Path, "iterdir", return_value=[mock_iface]),
        ):
            interfaces = network_status.detect_vpn_interfaces()
            assert "ygg" in interfaces

    def test_detects_tailscale_interfaces(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = ""

        mock_iface = MagicMock()
        mock_iface.name = "tailscale0"

        with (
            patch("subprocess.run", return_value=mock_result),
            patch.object(Path, "exists", return_value=True),
            patch.object(Path, "iterdir", return_value=[mock_iface]),
        ):
            interfaces = network_status.detect_vpn_interfaces()
            assert "tailscale0" in interfaces


class TestGetVpnAddresses:
    """Tests for get_vpn_addresses function."""

    def test_returns_addresses_for_up_interface(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "wg0 UP 10.0.0.1/24"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_vpn_addresses(["wg0"])
            assert len(addrs) == 1
            assert "10.0.0.1" in addrs[0]

    def test_shows_offline_for_down_interface(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = "wg0 DOWN"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_vpn_addresses(["wg0"])
            assert len(addrs) == 1
            assert "OFFLINE" in addrs[0]

    def test_shows_offline_for_missing_interface(self) -> None:
        mock_result = MagicMock()
        mock_result.stdout = ""

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_vpn_addresses(["wg0"])
            assert len(addrs) == 1
            assert "OFFLINE" in addrs[0]

    def test_handles_unknown_state(self) -> None:
        """UNKNOWN state is common for virtual interfaces like ZeroTier."""
        mock_result = MagicMock()
        mock_result.stdout = "zt0 UNKNOWN fdd7:10e7:a9c5::1/88"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_vpn_addresses(["zt0"])
            assert len(addrs) == 1
            assert "fdd7:10e7" in addrs[0]
            assert "OFFLINE" not in addrs[0]

    def test_shows_no_addresses_when_only_link_local(self) -> None:
        """Interface with only fe80:: link-local should show 'no addresses'."""
        mock_result = MagicMock()
        mock_result.stdout = "zt0 UNKNOWN fe80::1234/64"

        with patch("subprocess.run", return_value=mock_result):
            addrs = network_status.get_vpn_addresses(["zt0"])
            assert len(addrs) == 1
            assert "no addresses" in addrs[0]


class TestReadOnionAddress:
    """Tests for read_onion_address function."""

    def test_reads_valid_onion_address(self, tmp_path: Path) -> None:
        hostname_file = tmp_path / "hostname"
        hostname_file.write_text("abc123def456.onion\n")

        result = network_status.read_onion_address(hostname_file)
        assert result == "abc123def456.onion"

    def test_returns_none_for_non_onion(self, tmp_path: Path) -> None:
        hostname_file = tmp_path / "hostname"
        hostname_file.write_text("not-an-onion-address\n")

        result = network_status.read_onion_address(hostname_file)
        assert result is None

    def test_returns_none_for_missing_file(self, tmp_path: Path) -> None:
        result = network_status.read_onion_address(tmp_path / "nonexistent")
        assert result is None


class TestGetTorAddresses:
    """Tests for get_tor_addresses function."""

    def test_reads_explicit_paths(self, tmp_path: Path) -> None:
        hostname_file = tmp_path / "hostname"
        hostname_file.write_text("explicit123.onion\n")

        addrs = network_status.get_tor_addresses([str(hostname_file)])
        assert "explicit123.onion" in addrs

    def test_deduplicates_addresses(self, tmp_path: Path) -> None:
        hostname_file = tmp_path / "hostname"
        hostname_file.write_text("same123.onion\n")

        addrs = network_status.get_tor_addresses(
            [str(hostname_file), str(hostname_file)]
        )
        assert addrs.count("same123.onion") == 1


class TestPrintStatus:
    """Tests for print_status function."""

    def test_output_contains_sections(self, capsys: pytest.CaptureFixture[str]) -> None:
        network_status.print_status(
            ip_addrs=["eth0 UP 192.168.1.1/24"],
            vpn_addrs=["wg0 UP 10.0.0.1/24"],
            tor_addrs=["test123.onion"],
            hostname="testhost",
        )

        captured = capsys.readouterr()
        assert "Network Information" in captured.out
        assert "192.168.1.1" in captured.out
        assert "VPN Networks" in captured.out
        assert "10.0.0.1" in captured.out
        assert "Tor Hidden Services" in captured.out
        assert "test123.onion" in captured.out
        assert "Multicast DNS" in captured.out
        assert "testhost.local" in captured.out

    def test_hides_vpn_section_when_empty(
        self, capsys: pytest.CaptureFixture[str]
    ) -> None:
        network_status.print_status(
            ip_addrs=["eth0 UP 192.168.1.1/24"],
            vpn_addrs=[],
            tor_addrs=[],
            hostname="testhost",
        )

        captured = capsys.readouterr()
        assert "Network Information" in captured.out
        assert "VPN Networks" not in captured.out
        assert "Tor Hidden Services" not in captured.out

    def test_footer_present(self, capsys: pytest.CaptureFixture[str]) -> None:
        network_status.print_status(
            ip_addrs=["eth0 UP 192.168.1.1/24"],
            vpn_addrs=[],
            tor_addrs=[],
            hostname="testhost",
        )

        captured = capsys.readouterr()
        assert "Ctrl-C" in captured.out


class TestParseArgs:
    """Tests for parse_args function."""

    def test_parses_vpn_flag(self) -> None:
        vpn, tor, once = network_status.parse_args(
            ["network-status", "--vpn", "wg0", "--vpn", "zt0"]
        )
        assert vpn == ["wg0", "zt0"]
        assert tor == []
        assert once is False

    def test_parses_tor_address_flag(self) -> None:
        vpn, tor, once = network_status.parse_args(
            ["network-status", "--tor-address", "/path/to/hostname"]
        )
        assert vpn == []
        assert tor == ["/path/to/hostname"]
        assert once is False

    def test_parses_once_flag(self) -> None:
        vpn, tor, once = network_status.parse_args(["network-status", "--once"])
        assert vpn == []
        assert tor == []
        assert once is True

    def test_parses_combined_flags(self) -> None:
        vpn, tor, once = network_status.parse_args(
            [
                "network-status",
                "--vpn",
                "wg0",
                "--tor-address",
                "/path",
                "--once",
            ]
        )
        assert vpn == ["wg0"]
        assert tor == ["/path"]
        assert once is True
