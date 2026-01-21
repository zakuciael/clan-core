#!/usr/bin/env python3
"""Network status display for terminal.

Displays network interface addresses, VPN status, Tor onion addresses,
and mDNS hostname. Designed to run inside kmscon as the login shell.
"""

from __future__ import annotations

import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path

# ANSI escape codes
BOLD_UNDERLINE = "\033[1;4m"
RESET = "\033[0m"

# VPN interface name patterns (prefix match)
VPN_NAME_PATTERNS = ["ygg", "zt", "mycelium", "tailscale"]

# Tor service directories to scan for .onion addresses
TOR_SERVICE_DIRS = [
    "/var/lib/tor/onion-service",  # Default NixOS location
    "/var/lib/tor",  # Some services put them directly here
    "/run/secrets",  # Clan vars secret store
]

# Clan logo using block characters (with signature dot on C)
CLAN_LOGO = """\n
  ██████ ██       █████  ███    ██
 ██      ██      ██   ██ ████   ██
 ██      ██      ███████ ██ ██  ██
 ██      ██      ██   ██ ██  ██ ██
  ██████ ███████ ██   ██ ██   ████
██                               """


def clear_screen() -> None:
    """Clear terminal and move cursor to home."""
    print("\033[2J\033[H", end="", flush=True)


def get_terminal_width() -> int:
    """Get terminal width, defaulting to 80 if unavailable."""
    try:
        return shutil.get_terminal_size().columns
    except Exception:  # noqa: BLE001
        return 80


def center_text(text: str, width: int) -> str:
    """Center text block within the given width.

    Uses the width of the longest line to calculate padding,
    so the entire block is centered as a unit.
    """
    lines = text.splitlines()
    if not lines:
        return ""
    max_len = max(len(line) for line in lines)
    padding = max(0, (width - max_len) // 2)
    return "\n".join(" " * padding + line for line in lines)


def get_hostname() -> str:
    """Read hostname from /etc/hostname."""
    try:
        return Path("/etc/hostname").read_text().strip()
    except (FileNotFoundError, PermissionError):
        return "nixos"


def get_ip_addresses() -> list[str]:
    """Get network interface addresses using `ip -brief -color addr`.

    Filters out loopback (127.0.0.1) and link-local IPv6 (fe80::).
    """
    try:
        result = subprocess.run(
            ["ip", "-brief", "-color", "addr"],
            capture_output=True,
            text=True,
            check=False,
        )
    except FileNotFoundError:
        return ["(ip command not found)"]

    addrs = []
    for line in result.stdout.splitlines():
        # Skip loopback and DOWN interfaces
        if "127.0.0.1" in line or "UP" not in line:
            continue
        # Filter out link-local IPv6 addresses (fe80::)
        # These may have ANSI color prefixes, so check with 'in'
        parts = [p for p in line.split() if "fe80" not in p]
        addrs.append(" ".join(parts))
    return addrs


def detect_vpn_interfaces() -> list[str]:
    """Detect VPN interfaces automatically.

    Uses two methods:
    1. `ip link show type wireguard` for WireGuard interfaces
    2. Name pattern matching for ZeroTier (zt*), Yggdrasil (ygg), Mycelium
    """
    interfaces: list[str] = []

    # Method 1: Detect WireGuard interfaces by type
    try:
        result = subprocess.run(
            ["ip", "link", "show", "type", "wireguard"],
            capture_output=True,
            text=True,
            check=False,
        )
        for line in result.stdout.splitlines():
            # Parse: "N: interface_name: <FLAGS>" or "N: interface_name@carrier: <FLAGS>"
            if ": " in line:
                parts = line.split()
                min_parts_for_interface_name = 2
                if len(parts) >= min_parts_for_interface_name:
                    name_part = parts[1].rstrip(":")
                    name = name_part.split("@")[0]
                    if name and name not in interfaces:
                        interfaces.append(name)
    except FileNotFoundError:
        pass

    # Method 2: Scan /sys/class/net for known VPN name patterns
    net_dir = Path("/sys/class/net")
    if net_dir.exists():
        for iface in net_dir.iterdir():
            name = iface.name
            if name in interfaces:
                continue
            if any(name.startswith(pattern) for pattern in VPN_NAME_PATTERNS):
                interfaces.append(name)

    interfaces.sort()
    return interfaces


def get_vpn_addresses(interfaces: list[str]) -> list[str]:
    """Get addresses for VPN interfaces."""
    addrs = []
    for iface in interfaces:
        try:
            result = subprocess.run(
                ["ip", "-brief", "-color", "addr", "show", iface],
                capture_output=True,
                text=True,
                check=False,
            )
        except FileNotFoundError:
            addrs.append(f"{iface} (ip command not found)")
            continue

        line = result.stdout.strip()
        if line:
            # Check for active states: UP or UNKNOWN (common for virtual interfaces)
            is_active = "UP" in line or "UNKNOWN" in line
            if is_active:
                # Filter out fe80:: link-local addresses
                parts = [p for p in line.split() if "fe80" not in p]
                filtered_line = " ".join(parts)
                # Check if any addresses remain after filtering
                # Format is: "iface STATE addr1 addr2 ..."
                has_addresses = len(parts) > 2  # noqa: PLR2004
                if has_addresses:
                    addrs.append(filtered_line)
                else:
                    # Interface is up but has no routable addresses
                    addrs.append(f"{iface} UP (no addresses)")
            else:
                addrs.append(f"{iface} OFFLINE")
        else:
            addrs.append(f"{iface} OFFLINE")
    return addrs


def read_onion_address(path: Path) -> str | None:
    """Read a .onion address from a hostname file."""
    try:
        content = path.read_text().strip()
        if content.endswith(".onion"):
            return content
    except (FileNotFoundError, PermissionError):
        pass
    return None


def get_tor_addresses(explicit_paths: list[str]) -> list[str]:
    """Detect Tor hidden service .onion addresses.

    If explicit paths are provided via --tor-address, reads from those files.
    Otherwise scans known Tor data directories for hostname files.
    """
    tor_addrs: list[str] = []

    # Read from explicitly specified paths
    for path_str in explicit_paths:
        addr = read_onion_address(Path(path_str))
        if addr and addr not in tor_addrs:
            tor_addrs.append(addr)

    # If no explicit paths given, auto-detect
    if not explicit_paths:
        for base_dir in TOR_SERVICE_DIRS:
            base_path = Path(base_dir)
            try:
                if not base_path.exists():
                    continue
            except PermissionError:
                continue

            # Check for hostname file directly in base dir
            direct_hostname = base_path / "hostname"
            addr = read_onion_address(direct_hostname)
            if addr and addr not in tor_addrs:
                tor_addrs.append(addr)

            # Scan subdirectories for hostname files
            # e.g., /var/lib/tor/onion-service/clan_default/hostname
            try:
                for entry in base_path.iterdir():
                    if entry.is_dir():
                        hostname_file = entry / "hostname"
                        addr = read_onion_address(hostname_file)
                        if addr and addr not in tor_addrs:
                            tor_addrs.append(addr)
            except PermissionError:
                pass

    tor_addrs.sort()
    return tor_addrs


def print_status(
    ip_addrs: list[str],
    vpn_addrs: list[str],
    tor_addrs: list[str],
    hostname: str,
) -> None:
    """Print formatted network status to terminal."""
    term_width = get_terminal_width()

    # Print centered logo
    print(center_text(CLAN_LOGO, term_width))
    print()

    # Network Information section
    print(f"  {BOLD_UNDERLINE}Network Information{RESET}")
    for addr in ip_addrs:
        print(f"    {addr}")

    # VPN Networks section
    if vpn_addrs:
        print()
        print(f"  {BOLD_UNDERLINE}VPN Networks{RESET}")
        for addr in vpn_addrs:
            print(f"    {addr}")

    # Tor Hidden Services section
    if tor_addrs:
        print()
        print(f"  {BOLD_UNDERLINE}Tor Hidden Services{RESET}")
        for addr in tor_addrs:
            print(f"    {addr}")

    # Multicast DNS section
    print()
    print(f"  {BOLD_UNDERLINE}Multicast DNS{RESET}")
    print(f"    {hostname}.local")

    # Footer
    print()
    print("  " + "\u2500" * 50)  # Unicode box-drawing horizontal line
    print("  Press 'Ctrl-C' for console access")


def print_help() -> None:
    """Print usage information."""
    print(
        """Usage: network-status [OPTIONS]

Display network status information on terminal.

Options:
  --vpn <interface>       Specify VPN interface to monitor (can be repeated)
  --tor-address <path>    Path to file containing .onion address (can be repeated)
  --once                  Print status once and exit (for testing)
  -h, --help              Show this help message

If no --vpn is specified, VPN interfaces are auto-detected (WireGuard, ZeroTier,
Yggdrasil, Mycelium).

If no --tor-address is specified, .onion addresses are auto-discovered from
standard Tor service directories."""
    )


def parse_args(args: list[str]) -> tuple[list[str], list[str], bool]:
    """Parse command line arguments.

    Returns
    -------
        Tuple of (vpn_interfaces, tor_address_paths, once_mode)

    """
    vpn_interfaces: list[str] = []
    tor_address_paths: list[str] = []
    once_mode = False

    i = 1
    while i < len(args):
        arg = args[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--vpn":
            if i + 1 >= len(args):
                print("Error: --vpn requires an interface name", file=sys.stderr)
                sys.exit(1)
            vpn_interfaces.append(args[i + 1])
            i += 2
        elif arg == "--tor-address":
            if i + 1 >= len(args):
                print("Error: --tor-address requires a file path", file=sys.stderr)
                sys.exit(1)
            tor_address_paths.append(args[i + 1])
            i += 2
        elif arg == "--once":
            once_mode = True
            i += 1
        else:
            i += 1

    return vpn_interfaces, tor_address_paths, once_mode


def main() -> None:
    """Main loop: poll and display network status."""
    vpn_interfaces, tor_address_paths, once_mode = parse_args(sys.argv)

    # Auto-detect VPN interfaces if none specified
    if not vpn_interfaces:
        vpn_interfaces = detect_vpn_interfaces()

    running = True

    def handle_sigint(_sig: int, _frame: object) -> None:
        nonlocal running
        running = False

    signal.signal(signal.SIGINT, handle_sigint)

    last_ip_addrs: list[str] | None = None
    last_vpn_addrs: list[str] | None = None
    last_tor_addrs: list[str] | None = None
    last_hostname: str | None = None

    while running:
        ip_addrs = get_ip_addresses()
        vpn_addrs = get_vpn_addresses(vpn_interfaces)
        tor_addrs = get_tor_addresses(tor_address_paths)
        hostname = get_hostname()

        # Only redraw if state changed
        state_changed = (
            ip_addrs != last_ip_addrs
            or vpn_addrs != last_vpn_addrs
            or tor_addrs != last_tor_addrs
            or hostname != last_hostname
        )

        if state_changed:
            clear_screen()
            print_status(
                ip_addrs=ip_addrs,
                vpn_addrs=vpn_addrs,
                tor_addrs=tor_addrs,
                hostname=hostname,
            )
            last_ip_addrs = ip_addrs
            last_vpn_addrs = vpn_addrs
            last_tor_addrs = tor_addrs
            last_hostname = hostname

        if once_mode:
            break

        # Sleep in small increments to respond to Ctrl-C quickly
        for _ in range(20):  # 2 seconds total (20 * 0.1s)
            if not running:
                break
            time.sleep(0.1)

    # Clear screen on exit
    clear_screen()


if __name__ == "__main__":
    main()
