import json
import os
import socket
import time
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen


def start(command):
    token = Path(os.environ["DRUID_TOKEN_FILE"]).read_text().strip()
    request = Request(
        os.environ["DRUID_API_URL"] + "/api/v1/command",
        data=json.dumps({"command": command}).encode(),
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"},
    )
    try:
        with urlopen(request, timeout=35):
            pass
    except HTTPError as error:
        if error.code != 409:
            raise


start("postgres")
deadline = time.monotonic() + 1800
endpoint = (os.environ["DRUID_PORT_POSTGRES_INTERNAL_HOST"], int(os.environ["DRUID_PORT_POSTGRES"]))
while True:
    try:
        with socket.create_connection(endpoint, timeout=2):
            break
    except OSError:
        if time.monotonic() >= deadline:
            raise TimeoutError("The private PostgreSQL service did not become ready") from None
        time.sleep(2)

start("gateway")
start("sidebar")
