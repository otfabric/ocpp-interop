# SPDX-License-Identifier: MIT
"""`client run` and `client <Action>`: a station. The upstream ChargePoint
over a websockets client connection."""

from __future__ import annotations

import asyncio
import base64
import os
import signal
import sys
import time
from urllib.parse import quote

from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed, InvalidHandshake
from websockets.typing import Subprotocol

from . import output
from .endpoint import make_endpoint_class
from .server import MAX_MESSAGE_SIZE, SUBPROTOCOLS
from .tls import compression_negotiated


class ConnectFailed(Exception):
    """The WebSocket connection could not be opened, or the subprotocol was
    not accepted."""


# The characters RFC 3986 allows in a path segment (pchar) besides the
# unreserved ones, which quote() never encodes.
PCHAR_SAFE = "!$&'()*+,;=:@"


def station_url(url: str, station: str) -> str:
    """The URL with the identity appended as the last path segment,
    percent-encoded where RFC 3986 needs it (`|` becomes %7C; a `+` stays)."""
    return url if not station else url.rstrip("/") + "/" + quote(station, safe=PCHAR_SAFE)


def connect_arguments(version, url, station, fixture, security_profile, ssl_context, compression,
                      connect_timeout_s):
    """The URI and the keyword arguments of websockets' connect()."""
    headers = {}
    if security_profile in (1, 2):
        password = fixture.stations[station]["password"]
        token = base64.b64encode(f"{station}:{password}".encode()).decode()
        headers["Authorization"] = f"Basic {token}"
    # permessage-deflate is offered only with --compression.
    return station_url(url, station), {
        "subprotocols": [Subprotocol(SUBPROTOCOLS[version])], "additional_headers": headers,
        "open_timeout": connect_timeout_s, "ssl": ssl_context, "compression": "deflate" if compression else None,
        "max_size": MAX_MESSAGE_SIZE}


async def open_connection(version, url, station, fixture, security_profile, ssl_context, compression,
                          connect_timeout_s):
    uri, kwargs = connect_arguments(version, url, station, fixture, security_profile, ssl_context, compression,
                                    connect_timeout_s)
    subprotocol = SUBPROTOCOLS[version]
    try:
        connection = await connect(uri, **kwargs)
    except (OSError, EOFError, InvalidHandshake, asyncio.TimeoutError, TimeoutError, ValueError) as e:
        raise ConnectFailed(f"{e.__class__.__name__}: {e}") from e
    if connection.subprotocol != subprotocol:
        await connection.close()
        raise ConnectFailed(f"the server did not accept the subprotocol {subprotocol}")
    return connection


async def one_shot(version, url, station, fixture, security_profile, ssl_context, compression, connect_timeout_s,
                   timeout_s, action, payload) -> dict:
    """`client <Action>`: connect, send one CALL, disconnect."""
    started = time.monotonic()
    try:
        connection = await open_connection(version, url, station, fixture, security_profile, ssl_context, compression,
                                           connect_timeout_s)
    except ConnectFailed as e:
        return output.result(version, action, ok=False, request=payload, error_code="connect-failed",
                             error_message=str(e), elapsed_ms=(time.monotonic() - started) * 1000)
    endpoint = make_endpoint_class(version)(station, connection, fixture, "station", emit=False)
    reader = asyncio.ensure_future(_serve(endpoint, connection))
    try:
        document = await endpoint.execute(action, payload, timeout_s)
    finally:
        await connection.close()
        await asyncio.wait({reader}, timeout=2)
    document["elapsedMs"] = max(0, int((time.monotonic() - started) * 1000))
    return document


async def _serve(endpoint, connection):
    try:
        await endpoint.start()
    except ConnectionClosed:
        pass
    finally:
        if not endpoint.closed.done():
            endpoint.closed.set_result(True)


async def run(version, url, station, fixture, security_profile, ssl_context, compression, connect_timeout_s,
              hold_ms, ready_file, control_path, reconnect=False) -> int:
    """`client run`: stay connected, answer from the fixture, accept `call`."""
    from . import control  # pylint: disable=import-outside-toplevel

    if reconnect:
        return await run_reconnecting(version, url, station, fixture, security_profile, ssl_context, compression,
                                      connect_timeout_s, hold_ms, ready_file, control_path)

    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)

    full_url = station_url(url, station)
    try:
        connection = await open_connection(version, url, station, fixture, security_profile, ssl_context, compression,
                                           connect_timeout_s)
    except ConnectFailed as e:
        output.event("connection-failed", station, url=full_url, detail=str(e))
        output.event("stopped")
        return 3
    endpoint = make_endpoint_class(version)(station, connection, fixture, "station")
    output.event("connection-opened", station, subprotocol=connection.subprotocol, remote=full_url,
                 compression=compression_negotiated(connection))
    reader = asyncio.ensure_future(_serve(endpoint, connection))

    def find(wanted):
        if wanted not in (None, "", station) or endpoint.closed.done():
            return None
        return endpoint

    try:
        control_server = await control.serve(control_path, version, find)
    except OSError as e:
        print(f"client: cannot open the control socket {control_path}: {e}", file=sys.stderr)
        await connection.close()
        return 3
    with open(ready_file, "w", encoding="utf-8") as handle:
        handle.write("ready\n")
    output.event("ready", station, version=version, url=full_url)

    waits = {asyncio.ensure_future(stop.wait()), reader}
    hold = None
    if hold_ms > 0:
        hold = asyncio.ensure_future(asyncio.sleep(hold_ms / 1000))
        waits.add(hold)
    await asyncio.wait(waits, return_when=asyncio.FIRST_COMPLETED)
    lost = reader.done() and not stop.is_set() and not (hold and hold.done())

    try:
        os.unlink(ready_file)
    except OSError:
        pass
    control_server.close()
    if not lost:
        await connection.close()
        await asyncio.wait({reader}, timeout=5)
    output.event("connection-closed", station, code=connection.close_code, reason=connection.close_reason)
    output.event("stopped")
    return 1 if lost else 0


async def run_reconnecting(version, url, station, fixture, security_profile, ssl_context, compression,
                           connect_timeout_s, hold_ms, ready_file, control_path) -> int:
    """`client run --reconnect`: as run(), but a lost connection is re-dialled
    by websockets' own reconnection, `async for connection in connect(...)`
    (websockets.asyncio.client.connect.__aiter__): its back-off
    (websockets.client.backoff) and its choice of which failures to retry
    (websockets.client.process_exception). The adapter adds no retry of its
    own. A failure that websockets does not retry ends the run with
    connection-failed and exit 3."""
    from . import control  # pylint: disable=import-outside-toplevel

    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)

    full_url = station_url(url, station)
    subprotocol = SUBPROTOCOLS[version]
    endpoint_class = make_endpoint_class(version)
    # The connection of the moment, its endpoint, and whether its
    # connection-closed is still to come.
    current = {"connection": None, "endpoint": None, "open": False}
    stopping = asyncio.Event()

    def opened(connection):
        endpoint = endpoint_class(station, connection, fixture, "station")
        current.update(connection=connection, endpoint=endpoint, open=True)
        output.event("connection-opened", station, subprotocol=connection.subprotocol, remote=full_url,
                     compression=compression_negotiated(connection))
        return endpoint

    def closed(connection):
        if current["connection"] is connection and current["open"]:
            current["open"] = False
            output.event("connection-closed", station, code=connection.close_code, reason=connection.close_reason)

    try:
        first = await open_connection(version, url, station, fixture, security_profile, ssl_context, compression,
                                      connect_timeout_s)
    except ConnectFailed as e:
        output.event("connection-failed", station, url=full_url, detail=str(e))
        output.event("stopped")
        return 3
    first_reader = asyncio.ensure_future(_serve(opened(first), first))

    async def redial():
        await first_reader
        closed(first)
        if stopping.is_set():
            return
        uri, kwargs = connect_arguments(version, url, station, fixture, security_profile, ssl_context, compression,
                                        connect_timeout_s)
        # The first attempt after a lost connection is immediate; websockets
        # waits between the failed attempts that follow.
        async for connection in connect(uri, **kwargs):
            if connection.subprotocol != subprotocol:
                await connection.close()
                raise ConnectFailed(f"the server did not accept the subprotocol {subprotocol}")
            await _serve(opened(connection), connection)
            closed(connection)
            if stopping.is_set():
                return

    def find(wanted):
        endpoint = current["endpoint"]
        if wanted not in (None, "", station) or not current["open"] or endpoint.closed.done():
            return None
        return endpoint

    try:
        control_server = await control.serve(control_path, version, find)
    except OSError as e:
        print(f"client: cannot open the control socket {control_path}: {e}", file=sys.stderr)
        await first.close()
        return 3
    with open(ready_file, "w", encoding="utf-8") as handle:
        handle.write("ready\n")
    output.event("ready", station, version=version, url=full_url)

    connections = asyncio.ensure_future(redial())
    waits = {asyncio.ensure_future(stop.wait()), connections}
    if hold_ms > 0:
        waits.add(asyncio.ensure_future(asyncio.sleep(hold_ms / 1000)))
    await asyncio.wait(waits, return_when=asyncio.FIRST_COMPLETED)

    try:
        os.unlink(ready_file)
    except OSError:
        pass
    control_server.close()
    failure = None
    if connections.done():
        # redial() returns only when stopping; anything else it ends with is
        # a failure websockets does not retry.
        error = connections.exception()
        failure = f"{error.__class__.__name__}: {error}" if error else "the reconnection ended"
    else:
        stopping.set()
        if current["open"]:
            await current["connection"].close()
            await asyncio.wait({connections}, timeout=5)
        if not connections.done():
            # Waiting between attempts, or in a handshake.
            connections.cancel()
            await asyncio.gather(connections, return_exceptions=True)
        if current["connection"] is not None:
            closed(current["connection"])
    if failure is not None:
        output.event("connection-failed", station, url=full_url, detail=failure)
        output.event("stopped")
        return 3
    output.event("stopped")
    return 0
