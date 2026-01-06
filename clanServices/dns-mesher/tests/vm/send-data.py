"""Send signed data to a data-smasher instance.
Used for testing the dns-mesher service.

This would eventually be part of `clan machine update` or  separate clan CLI subcommand
"""

import argparse
import base64
import struct
import sys
import time
from pathlib import Path

import requests
from cryptography.hazmat.primitives import serialization


def main() -> None:
    parser = argparse.ArgumentParser(description="Send signed data to data-smasher")
    parser.add_argument("--port", default="8080", help="Port to connect to")
    parser.add_argument(
        "--filename", required=True, help="Filename/domain for the data"
    )
    parser.add_argument("--data", required=True, help="Data content to send")
    parser.add_argument(
        "--key-file", required=True, help="Path to SSH private key file"
    )
    parser.add_argument("--host", default="localhost", help="Host to connect to")
    args = parser.parse_args()

    timestamp = int(time.time())

    # Load private key
    with Path(args.key_file).open("rb") as f:
        key = serialization.load_ssh_private_key(f.read(), password=None)

    # Build message: 8-byte big-endian timestamp + filename + data
    data_bytes = args.data.encode()
    filename_bytes = args.filename.encode()
    message = struct.pack(">q", timestamp) + filename_bytes + data_bytes

    # Sign
    signature = key.sign(message)
    signature_b64 = base64.b64encode(signature).decode()

    url = f"http://{args.host}:{args.port}/data"
    print(f"Sending to {url}")
    print(f"  Filename: {args.filename}")
    print(f"  Timestamp: {timestamp}")
    print(f"  Data length: {len(data_bytes)}")
    print(f"  Signature: {signature_b64[:50]}...")

    # Send request
    resp = requests.post(
        url,
        headers={
            "X-Filename": args.filename,
            "X-Signature": signature_b64,
            "X-Timestamp": str(timestamp),
        },
        data=data_bytes,
        timeout=30,
    )

    print(f"Response code: {resp.status_code}")
    if resp.text:
        print(f"Response: {resp.text}")

    if resp.status_code != 200:
        sys.exit(1)


if __name__ == "__main__":
    main()
