# !/usr/bin/env python3
import argparse
import sys

from .create import register_create_parser


def deprecated_inspect_command(_args: argparse.Namespace) -> None:
    print("Error: 'clan inspect' has been removed.", file=sys.stderr)
    print("Use 'nix flake metadata' to inspect flake information.", file=sys.stderr)
    raise SystemExit(1)


# takes a (sub)parser and configures it
def register_parser(parser: argparse.ArgumentParser) -> None:
    subparser = parser.add_subparsers(
        title="command",
        description="the command to run",
        help="the command to run",
        required=True,
    )
    create_parser = subparser.add_parser("create", help="Create a clan")
    register_create_parser(create_parser)

    # Hidden deprecated command - shows error if used
    inspect_parser = subparser.add_parser("inspect", help=argparse.SUPPRESS)
    inspect_parser.set_defaults(func=deprecated_inspect_command)
