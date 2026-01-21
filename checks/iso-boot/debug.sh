#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

cd "$REPO_ROOT"

echo "Building the modified ISO with embedded secrets..."
ISO_DIR=$(nix build .#test-iso-boot-iso --no-link --print-out-paths)
ISO_FILE=$(find "$ISO_DIR/iso" -name "*.iso" | head -1)

echo "ISO built at: $ISO_FILE"
echo ""
echo "Starting QEMU with port forwarding (SSH on localhost:2222)..."
echo "To connect via SSH from another terminal:"
echo "  ssh -o StrictHostKeyChecking=no -i $SCRIPT_DIR/../assets/ssh/privkey -p 2222 root@127.0.0.1"
echo ""

# Get OVMF firmware path
OVMF_FD=$(nix build nixpkgs#OVMF.fd --no-link --print-out-paths)

# Run QEMU with the ISO
nix shell nixpkgs#qemu -c qemu-kvm -cpu max -m 2048 \
  -cdrom "$ISO_FILE" \
  -drive "if=pflash,format=raw,unit=0,readonly=on,file=$OVMF_FD/FV/OVMF_CODE.fd" \
  -drive "if=pflash,format=raw,unit=1,readonly=on,file=$OVMF_FD/FV/OVMF_VARS.fd" \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0 \
  -nographic
