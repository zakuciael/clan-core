import contextlib
import json
import urllib.request
from typing import TypedDict


class MyCeliumConfig(TypedDict):
    nodeSubnet: str
    nodePubkey: str


def get_mycelium_node() -> MyCeliumConfig:
    # Placeholder for actual Mycelium running check
    res = urllib.request.urlopen("http://localhost:8989/api/v1/admin")
    return json.load(res)


def check_mycelium_running() -> bool:
    with contextlib.suppress(urllib.error.URLError):
        get_mycelium_node()
        return True
    return False
