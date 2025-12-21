import getpass
import logging
from pathlib import Path

from clan_cli.secrets.key import generate_key
from clan_cli.secrets.sops import maybe_get_admin_public_keys
from clan_cli.secrets.users import add_user

from clan_lib.api import API
from clan_lib.api.directory import get_clan_dir
from clan_lib.errors import ClanError
from clan_lib.flake import Flake

log = logging.getLogger(__name__)


def get_user_or_default(user: str | None) -> str:
    """Get the user name, defaulting to the logged-in OS username if not provided."""
    if user is None:
        try:
            user = getpass.getuser()
        except Exception as e:
            msg = "No user provided and could not determine logged-in OS username. Please provide an explicit username via argument"
            raise ClanError(msg) from e
    return user


# TODO: Unify with "create clan" should be done automatically
@API.register
def create_secrets_user(
    flake_dir: Path | Flake,
    user: str | None = None,
    force: bool = False,
) -> None:
    """Initialize sops keys for vars"""
    user = get_user_or_default(user)
    pub_keys = maybe_get_admin_public_keys()
    if not pub_keys:
        pub_keys = [generate_key()]
    # TODO set flake_dir=flake.path / "vars"
    if isinstance(flake_dir, Flake):
        clan_dir = get_clan_dir(flake_dir)
        repo_dir = flake_dir.path
    else:
        clan_dir = flake_dir
        repo_dir = flake_dir
    add_user(
        flake_dir=clan_dir,
        repo_dir=repo_dir,
        name=user,
        keys=pub_keys,
        force=force,
    )
