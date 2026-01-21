#!/usr/bin/env bash
set -euo pipefail

echo "Processing installer configuration from ISO..."

# Find the ISO device (usually sr0, but could be others)
ISO_DEVICE=""
for dev in /dev/sr*; do
    if [ -b "$dev" ]; then
        ISO_DEVICE="$dev"
        break
    fi
done

if [ -z "$ISO_DEVICE" ]; then
    echo "No ISO device found, checking loop devices..."

    for dev in /dev/loop*; do
        if [ -b "$dev" ] && lsblk -no FSTYPE "$dev" 2>/dev/null | grep -q iso9660; then
            ISO_DEVICE="$dev"
            break
        fi
    done
fi

if [ -n "$ISO_DEVICE" ]; then
    echo "Found ISO device: $ISO_DEVICE"
    mkdir -p /mnt/iso
    if mount -t iso9660 -o ro "$ISO_DEVICE" /mnt/iso; then
        echo "Successfully mounted ISO"

        # Check for installer configuration
        if [ -f /mnt/iso/installer-config.json ]; then
            echo "Found installer configuration"
            CONFIG_FILE="/mnt/iso/installer-config.json"

            # Process files from file structure
            if [ -d /mnt/iso/files ]; then
                echo "Processing files from file structure..."

                # Copy all files from the files directory, preserving structure
                find /mnt/iso/files -type f | while read -r source_file; do
                # Remove /mnt/iso/files prefix to get target path
                target_path="${source_file#/mnt/iso/files}"
                echo "Copying file: $source_file -> $target_path"

                # Create target directory
                mkdir -p "$(dirname "$target_path")"

                # Copy the file
                cp "$source_file" "$target_path"

                # Apply metadata from JSON if present
                if jq -e ".fileMetadata[\"$target_path\"]" "$CONFIG_FILE" >/dev/null 2>&1; then
                    # Extract metadata for this file
                    OWNER=$(jq -r ".fileMetadata[\"$target_path\"].owner // \"root:root\"" "$CONFIG_FILE")
                    PERMS=$(jq -r ".fileMetadata[\"$target_path\"].permissions // \"400\"" "$CONFIG_FILE")

                    echo "Setting owner: $OWNER, permissions: $PERMS for $target_path"
                    chown "$OWNER" "$target_path" || echo "Warning: failed to set owner $OWNER"
                    chmod "$PERMS" "$target_path" || echo "Warning: failed to set permissions $PERMS"
                else
                    # Apply defaults: root:root, 400
                    echo "Applying default metadata for $target_path"
                    chown root:root "$target_path" || echo "Warning: failed to set default owner"
                    chmod 400 "$target_path" || echo "Warning: failed to set default permissions"
                fi
                done
            fi

        else
            echo "No installer configuration found in ISO"
        fi

    umount /mnt/iso
    else
        echo "Failed to mount ISO device $ISO_DEVICE"
    fi
else
    echo "No ISO device found"
fi
