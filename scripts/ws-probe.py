#!/usr/bin/env python3
"""Raw WebSocket probes of an adapter: what a WebSocket library hides.

Standard library only. Two modes:

  ws-probe.py csms --url ws://127.0.0.1:PORT/ocpp/ID --subprotocol ocpp2.0.1
                   --boot JSON [--user U --password P] [--compression]
                   [--large-messages] [--checks ping,compression,size]
      The probe is the station; the adapter under test is the CSMS.

  ws-probe.py station --port PORT --subprotocol ocpp2.0.1 --mode MODE
                   [--large-messages]
      The probe is the CSMS and listens on PORT for one connection of the
      adapter's station. MODE is one of
        ping            ping/pong and fragmentation checks, then size
        ext-unoffered   answers with permessage-deflate the station did not
                        offer (it must fail the connection, RFC 6455 §4.1)
        ext-unknown     answers with permessage-deflate and an unknown
                        parameter (it must fail the connection, RFC 7692 §5)
        no-context-takeover  accepts permessage-deflate with
                        client_no_context_takeover; every message of the
                        station must then inflate on its own (RFC 7692
                        §7.1.1.2)
        ordering        the scripted responder of CALL ordering and timeouts
                        (below); also --checks ordering in csms mode

  ws-probe.py tls-csms --port PORT --subprotocol ocpp2.0.1 --version V
                   --phase NAME:DIR:EXPECT[:tls11] ... [--hold S]
      The probe is a TLS CSMS for a station that re-dials (client run
      --reconnect): certificate rotation and security events. Each phase
      serves one connection attempt with DIR/server.crt and DIR/server.key
      (TLS 1.2 or later; with tls11, TLS 1.0 and 1.1 only). EXPECT ok: the
      station completes TLS and the WebSocket handshake and answers a CALL,
      then the probe closes the connection after --hold seconds; EXPECT
      refused: the station does not complete the TLS handshake. Every
      SecurityEventNotification the station sends is answered and recorded
      with the phase it arrived in.

Each check prints one JSON line: {"check", "ok", "detail"}; "ok" is null for
what is recorded, not judged. The exit status is 0 unless the probe itself
could not run (2). The checks (RFC 6455 and RFC 7692):

  ping / ping-empty / ping-125   a Ping (application data, none, 125 bytes,
                                 the largest a control frame may have) is
                                 answered with a Pong of the same data
                                 (RFC 6455 §5.5.2)
  pong-unsolicited               an unsolicited Pong is ignored: the
                                 connection still answers a CALL (§5.5.3)
  ping-in-fragmented             a Ping between the frames of a fragmented
                                 CALL is answered, and the CALL too (§5.4)
  masking                        frames from a client are masked, frames from
                                 a server are not (§5.1)
  size-128k                      a CALL whose frame is exactly 131072 bytes
                                 (128 KiB, contract 0.9) is answered
  offer-*                        permessage-deflate offers: the CSMS accepts a
                                 plain offer and one with client_max_window_bits,
                                 declines an offer with an unknown parameter,
                                 takes the second of two offers when the first
                                 is declined, and answers parameters as RFC 7692
                                 §7.1 has it
  handshake-*, framing-*         the opening handshake (§4), subprotocol
                                 selection (OCPP-J §3), the close handshake
                                 (§5.5.1) and frames an endpoint must fail
                                 on (§5.1, §5.2); see handshake_csms
  compressed-*                   compressed CALLs with context takeover, a
                                 compressed 128 KiB CALL, and an uncompressed
                                 message on a compressed connection (RSV1 is
                                 per message, RFC 7692 §6)
"""

import argparse
import base64
import hashlib
import json
import os
import re
import socket
import ssl
import struct
import threading
import sys
import time
import urllib.parse
import uuid
import warnings
import zlib

# TLS 1.0 and 1.1 are offered on purpose, to see them refused.
warnings.filterwarnings("ignore", "ssl.TLSVersion.TLSv1", DeprecationWarning)

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
TIMEOUT = 10.0
SIZE = 128 * 1024


# The pause after closing a connection, before the next one of the same
# identity (see Conn.close).
CLOSE_PAUSE = 0.3


def out(check, ok, detail=""):
    print(json.dumps({"check": check, "ok": ok, "detail": detail[:400]}), flush=True)


class Closed(Exception):
    pass


class Conn:
    """One WebSocket connection; masks its frames when it is the client."""

    def __init__(self, sock, client, rest=b""):
        self.sock, self.client, self.buf = sock, client, rest
        self.deflate = None  # negotiated parameters, or None
        self.inflater = None
        self.compressor = None
        self.unmasked_from_client = False
        self.masked_from_server = False
        self.pongs = []
        self.parts, self.compressed = [], False

    def _parse(self):
        """One whole frame from the buffer, consumed, or None: a frame is
        never half read, so a deadline between reads loses nothing."""
        buf = self.buf
        if len(buf) < 2:
            return None
        b0, b1 = buf[0], buf[1]
        n, i = b1 & 0x7F, 2
        if n == 126:
            if len(buf) < 4:
                return None
            n, i = struct.unpack("!H", buf[2:4])[0], 4
        elif n == 127:
            if len(buf) < 10:
                return None
            n, i = struct.unpack("!Q", buf[2:10])[0], 10
        masked = b1 >> 7
        key = None
        if masked:
            if len(buf) < i + 4:
                return None
            key, i = buf[i:i + 4], i + 4
        if len(buf) < i + n:
            return None
        data, self.buf = buf[i:i + n], buf[i + n:]
        if key:
            data = bytes(c ^ key[j % 4] for j, c in enumerate(data))
        if self.client and masked:
            self.masked_from_server = True
        if not self.client and not masked:
            self.unmasked_from_client = True
        return b0 >> 7, (b0 >> 6) & 1, b0 & 0x0F, data

    def recv_frame(self, deadline):
        while True:
            frame = self._parse()
            if frame:
                return frame
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError()
            self.sock.settimeout(left)
            try:
                data = self.sock.recv(65536)
            except socket.timeout:
                raise TimeoutError() from None
            if not data:
                raise Closed()
            self.buf += data

    def send_frame(self, opcode, data, fin=True, rsv1=False):
        b0 = (0x80 if fin else 0) | (0x40 if rsv1 else 0) | opcode
        n = len(data)
        mask = 0x80 if self.client else 0
        if n < 126:
            head = struct.pack("!BB", b0, mask | n)
        elif n < 65536:
            head = struct.pack("!BBH", b0, mask | 126, n)
        else:
            head = struct.pack("!BBQ", b0, mask | 127, n)
        if self.client:
            key = os.urandom(4)
            data = bytes(c ^ key[i % 4] for i, c in enumerate(data))
            head += key
        self.sock.sendall(head + data)

    def send_text(self, text, compress=False):
        data = text.encode()
        if compress:
            data = self.compress(data)
        self.send_frame(0x1, data, rsv1=compress)

    def compress(self, data):
        mine = "client" if self.client else "server"
        if self.compressor is None or self.deflate.get(f"{mine}_no_context_takeover", False):
            bits = int(self.deflate.get(f"{mine}_max_window_bits") or 15)
            self.compressor = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -max(bits, 9))
        data = self.compressor.compress(data) + self.compressor.flush(zlib.Z_SYNC_FLUSH)
        return data[:-4] if data.endswith(b"\x00\x00\xff\xff") else data

    def inflate(self, data, fresh=False):
        peer = "server" if self.client else "client"
        if fresh or self.inflater is None or self.deflate.get(f"{peer}_no_context_takeover", False):
            bits = int(self.deflate.get(f"{peer}_max_window_bits") or 15)
            self.inflater = zlib.decompressobj(-bits)
        return self.inflater.decompress(data + b"\x00\x00\xff\xff")

    def recv(self, deadline, fresh_inflate=False):
        """The next message: ("text", str), ("ping", bytes) or ("pong", bytes).
        Control frames between fragments come back first."""
        while True:
            fin, rsv1, opcode, data = self.recv_frame(deadline)
            if opcode == 0x8:
                raise Closed(f"close {data[:2].hex()} {data[2:].decode(errors='replace')}")
            if opcode == 0x9:
                self.send_frame(0xA, data)
                return "ping", data
            if opcode == 0xA:
                self.pongs.append(data)
                return "pong", data
            # The fragments of a message survive a deadline between them.
            if opcode in (0x1, 0x2):
                self.parts, self.compressed = [data], bool(rsv1)
            else:
                self.parts.append(data)
            if fin:
                data, self.parts = b"".join(self.parts), []
                if self.compressed:
                    data = self.inflate(data, fresh_inflate)
                return "text", data.decode()

    def close(self, code=1000):
        """The closing handshake (RFC 6455 §7.1.2): a Close, the peer's Close
        or the end of the connection awaited a short while, then the TCP
        close. A peer that sees only the TCP close may keep the identity as
        connected for a while (CitrineOS refuses it with 401 meanwhile)."""
        try:
            self.send_frame(0x8, struct.pack("!H", code))
            deadline = time.monotonic() + 2
            while True:
                fin, rsv1, opcode, data = self.recv_frame(deadline)
                if opcode == 0x8:
                    break
        except (OSError, TimeoutError, Closed):
            pass
        try:
            self.sock.close()
        except OSError:
            pass
        # The peer forgets the connection after its close (CitrineOS: some
        # 100 ms later); the next connection of the same identity waits.
        time.sleep(CLOSE_PAUSE)


def parse_extensions(value):
    """Sec-WebSocket-Extensions: [(name, {param: value or True})]."""
    result = []
    for offer in filter(None, (o.strip() for o in value.split(","))):
        items = [i.strip() for i in offer.split(";")]
        params = {}
        for item in items[1:]:
            k, _, v = item.partition("=")
            params[k.strip()] = v.strip().strip('"') if v else True
        result.append((items[0].lower(), params))
    return result


def handshake_client(url, subprotocol, user=None, password=None, extensions=None):
    u = urllib.parse.urlsplit(url)
    sock = socket.create_connection((u.hostname, u.port or 80), timeout=TIMEOUT)
    key = base64.b64encode(os.urandom(16)).decode()
    lines = [f"GET {u.path} HTTP/1.1", f"Host: {u.hostname}:{u.port}", "Upgrade: websocket", "Connection: Upgrade",
             f"Sec-WebSocket-Key: {key}", "Sec-WebSocket-Version: 13", f"Sec-WebSocket-Protocol: {subprotocol}"]
    if user is not None:
        lines.append("Authorization: Basic " + base64.b64encode(f"{user}:{password}".encode()).decode())
    if extensions:
        lines.append(f"Sec-WebSocket-Extensions: {extensions}")
    sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
    buf, deadline = b"", time.monotonic() + TIMEOUT
    while b"\r\n\r\n" not in buf:
        sock.settimeout(max(deadline - time.monotonic(), 0.01))
        data = sock.recv(4096)
        if not data:
            raise Closed("closed during the handshake")
        buf += data
    head, _, rest = buf.partition(b"\r\n\r\n")
    status, *headers = head.decode(errors="replace").split("\r\n")
    hdr = {}
    for h in headers:
        k, _, v = h.partition(":")
        hdr[k.strip().lower()] = (hdr.get(k.strip().lower(), "") + ", " if k.strip().lower() in hdr else "") + v.strip()
    if " 101 " not in status + " ":
        raise Closed(f"handshake: {status}")
    want = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
    if hdr.get("sec-websocket-accept") != want:
        raise Closed("handshake: wrong Sec-WebSocket-Accept")
    conn = Conn(sock, client=True, rest=rest)
    conn.headers = hdr
    return conn


def call(conn, action, payload, deadline, compress=False, fresh_inflate=False):
    """Send a CALL, answer the peer's CALLs meanwhile, and return the
    CALLRESULT or CALLERROR of ours (a list), or raise."""
    mid = str(uuid.uuid4())[:36]
    conn.send_text(json.dumps([2, mid, action, payload]), compress)
    return await_result(conn, mid, deadline, fresh_inflate)


def await_result(conn, mid, deadline, fresh_inflate=False):
    while True:
        kind, data = conn.recv(deadline, fresh_inflate)
        if kind != "text":
            continue
        msg = json.loads(data)
        if refuse_call(conn, data):
            continue
        if msg[0] in (3, 4) and msg[1] == mid:
            return msg


def refuse_call(conn, text):
    """A CALL of the peer is answered NotImplemented: the probe handles none."""
    msg = json.loads(text)
    if msg[0] == 2:
        conn.send_text(json.dumps([4, msg[1], "NotImplemented", "ocpp-interop ws-probe", {}]))
        return True
    return False


def ping_checks(conn, call_once):
    """The ping/pong and fragmentation checks on an open connection.
    call_once(conn, deadline) sends one CALL and returns its answer."""
    sent = []
    for name, data in (("ping", b"ocpp-interop"), ("ping-empty", b""), ("ping-125", bytes(range(125)))):
        try:
            conn.send_frame(0x9, data)
            deadline = time.monotonic() + TIMEOUT
            extra = []
            while True:
                kind, got = conn.recv(deadline)
                if kind == "pong" and got != data and got in sent:
                    # A second Pong to an earlier Ping (CitrineOS answers
                    # each Ping twice): unsolicited Pongs are allowed
                    # (RFC 6455 §5.5.3); recorded, not judged.
                    extra.append(got)
                    continue
                if kind == "pong":
                    break
                if kind == "text":
                    refuse_call(conn, got)
            sent.append(data)
            if extra:
                out(name + "-extra-pong", None, f"{len(extra)} Pong(s) to an earlier Ping before this one's")
            out(name, got == data, "" if got == data else f"Pong data {got[:40].hex()}, want {data[:40].hex()}")
        except (TimeoutError, Closed, OSError) as e:
            out(name, False, f"no Pong: {type(e).__name__} {e}")
            return False
    try:
        conn.send_frame(0xA, b"unsolicited")
        msg = call_once(conn, time.monotonic() + TIMEOUT, None)
        out("pong-unsolicited", True, f"then answered: message type {msg[0]}")
    except (TimeoutError, Closed, OSError) as e:
        out("pong-unsolicited", False, f"no answer to a CALL after an unsolicited Pong: {type(e).__name__} {e}")
        return False
    try:
        conn.pongs.clear()
        msg = call_once(conn, time.monotonic() + TIMEOUT, "fragmented")
        deadline = time.monotonic() + 3
        while b"between-fragments" not in conn.pongs and time.monotonic() < deadline:
            kind, got = conn.recv(deadline)
            if kind == "text":
                refuse_call(conn, got)
        ok = b"between-fragments" in conn.pongs
        out("ping-in-fragmented", ok, f"answered (message type {msg[0]})" + ("" if ok else ", but no Pong to the Ping between the fragments"))
    except (TimeoutError, Closed, OSError) as e:
        out("ping-in-fragmented", False, f"{type(e).__name__} {e}")
        return False
    return True


def send_fragmented(conn, text):
    """text in two frames, with a Ping between them; waits for the Pong."""
    data = text.encode()
    half = len(data) // 2
    conn.send_frame(0x1, data[:half], fin=False)
    conn.send_frame(0x9, b"between-fragments")
    conn.send_frame(0x0, data[half:], fin=True)


def frame_of_size(action, mid, size, base):
    """A CALL [2, mid, action, payload] serialized to exactly size bytes, by
    padding the string field `pad` of base (a DataTransfer payload)."""
    payload = dict(base, data="")
    empty = len(json.dumps([2, mid, action, payload], separators=(",", ":")).encode())
    payload["data"] = "x" * (size - empty)
    text = json.dumps([2, mid, action, payload], separators=(",", ":"))
    assert len(text.encode()) == size
    return text


def size_check(conn, compress=False, check="size-128k"):
    mid = str(uuid.uuid4())[:36]
    text = frame_of_size("DataTransfer", mid, SIZE, {"vendorId": "OTFabric", "messageId": "MessageSize"})
    try:
        conn.send_text(text, compress)
        msg = await_result(conn, mid, time.monotonic() + TIMEOUT * 3)
        out(check, msg[0] == 3, "" if msg[0] == 3 else f"CALLERROR {msg[2:4]}")
    except (TimeoutError, Closed, OSError) as e:
        out(check, False, f"a {SIZE}-byte CALL: {type(e).__name__} {e}")


# ---- CALL ordering and timeouts: a scripted responder ----
#
# The adapter under test sends DataTransfer CALLs (the test drives them with
# `ocpp-interop call`); the messageId field of each says how the probe
# answers. Every answer is {"status": "Accepted", "data": "<messageId>-answer"}.
#   now-*        at once
#   hold-*       after 2 s; a CALL that arrives meanwhile is pipelined
#                (OCPP-J 1.6 §4.1.1 SHOULD NOT; 2.x Part 4 §4.1.1 SHALL NOT)
#   never-*      never
#   late-*       after 4 s, when the sender (--timeout-ms 2000) has given up:
#                the late answer must not answer a later CALL
#   unknown-*    a CALLRESULT with an id never sent first, then the answer
#   cross-*      the probe sends a CALL of its own first and answers only
#                once the adapter answered it: the adapter answers a CALL
#                while its own is outstanding
#   done         answered; then two CALLs back to back to the adapter (the
#                probe breaks the rule itself: what the adapter does is
#                recorded), and the probe reports and ends

def ordering(conn, version, own_call):
    """own_call: (action, payload) of a CALL the probe may send the adapter."""
    pending = []      # (due, message id, data) answers to send
    held = set()      # message ids of hold-* CALLs not yet answered
    cross = {}        # the probe's own CALL id -> the cross-* CALL it answers after
    pipelined, crossed = [], None
    seen = []
    deadline_end = time.monotonic() + 600

    def answer(mid, data):
        conn.send_text(json.dumps([3, mid, {"status": "Accepted", "data": data}]))
        held.discard(mid)

    while time.monotonic() < deadline_end:
        now = time.monotonic()
        for item in [p for p in pending if p[0] <= now]:
            pending.remove(item)
            answer(item[1], item[2])
        due = min([p[0] for p in pending] + [now + 0.5])
        try:
            kind, data = conn.recv(due)
        except TimeoutError:
            continue
        except Closed:
            out("ordering", False, "the adapter closed the connection")
            return
        if kind != "text":
            continue
        msg = json.loads(data)
        if msg[0] in (3, 4) and msg[1] in cross:
            crossed = msg[0] == 3
            answer(cross.pop(msg[1]), "cross-answer")
            continue
        if msg[0] != 2:
            continue
        mid, action, payload = msg[1], msg[2], msg[3] if len(msg) > 3 else {}
        step = payload.get("messageId", "") if action == "DataTransfer" and isinstance(payload, dict) else ""
        if held:
            pipelined.append(step or action)
        seen.append(step or action)
        if not step:
            conn.send_text(json.dumps([4, mid, "NotImplemented", "ocpp-interop ws-probe", {}]))
        elif step.startswith("now"):
            answer(mid, f"{step}-answer")
        elif step.startswith("hold"):
            held.add(mid)
            pending.append((time.monotonic() + 2, mid, f"{step}-answer"))
        elif step.startswith("late"):
            pending.append((time.monotonic() + 4, mid, "late-answer"))
        elif step.startswith("unknown"):
            conn.send_text(json.dumps([3, "ocpp-interop-never-sent", {"status": "Accepted"}]))
            answer(mid, f"{step}-answer")
        elif step.startswith("cross"):
            own = str(uuid.uuid4())[:36]
            cross[own] = mid
            conn.send_text(json.dumps([2, own, own_call[0], own_call[1]]))
        elif step == "done":
            answer(mid, "done-answer")
            break
        # never-*: no answer
    judged = version != "1.6"
    out("one-outstanding", (not pipelined) if judged else None,
        (f"CALLs sent while one was outstanding: {pipelined}" if pipelined else "one CALL outstanding at a time")
        + ("" if judged else " (1.6: SHOULD NOT, recorded)"))
    out("crossing", crossed, "answered the probe's CALL while its own was outstanding" if crossed
        else ("answered the probe's CALL with a CALLERROR" if crossed is False else "never answered the probe's CALL"))
    # The probe sends two CALLs back to back: what the adapter does is
    # recorded (the peer, the probe, breaks the rule).
    ids = [str(uuid.uuid4())[:36] for _ in range(2)]
    for i in ids:
        conn.send_text(json.dumps([2, i, own_call[0], own_call[1]]))
    got, deadline = {}, time.monotonic() + TIMEOUT
    try:
        while len(got) < 2:
            kind, data = conn.recv(deadline)
            if kind == "text":
                msg = json.loads(data)
                if msg[0] in (3, 4) and msg[1] in ids:
                    got[msg[1]] = msg[0]
                elif msg[0] == 2:
                    refuse_call(conn, data)
        detail = "answered both: " + ", ".join("CALLRESULT" if got[i] == 3 else "CALLERROR" for i in ids)
    except (TimeoutError, OSError) as e:
        detail = f"answered {len(got)} of 2 within {TIMEOUT:.0f} s ({type(e).__name__})"
    except Closed as e:
        detail = f"closed the connection ({e})"
    out("pipelined-in", None, detail)


# ---- the probe as a station, the adapter's CSMS under test ----

def csms(args):
    boot = json.loads(args.boot)
    checks = set(args.checks.split(","))

    def connect(ext=None):
        return handshake_client(args.url, args.subprotocol, args.user, args.password, ext)

    def call_once_factory(compress=False):
        def call_once(conn, deadline, how):
            if how == "fragmented":
                mid = str(uuid.uuid4())[:36]
                send_fragmented(conn, json.dumps([2, mid, "Heartbeat", {}]))
                return await_result(conn, mid, deadline)
            return call(conn, "Heartbeat", {}, deadline, compress)
        return call_once

    if "errors" in checks:
        try:
            conn = connect()
            call(conn, "BootNotification", boot, time.monotonic() + TIMEOUT)
        except (TimeoutError, Closed, OSError) as e:
            out("connect", False, f"{type(e).__name__} {e}")
            return 0
        print(json.dumps({"event": "connected"}), flush=True)
        def reopen():
            c = connect()
            call(c, "BootNotification", boot, time.monotonic() + TIMEOUT)
            return c
        try:
            finished = scripted_errors(conn, args.version, time.monotonic() + 300)
        except (Closed, OSError) as e:
            # The harness judges and records those steps itself; the
            # malformed frames still run, on a new connection.
            out("scripted-steps", None, f"the CSMS closed the connection during the scripted steps: {e}")
            conn, finished = None, True
        if finished:
            malformed_battery(conn, args.version, "csms", reopen)
            return 0
        out("errors", False, "the harness never sent done")
        conn.close()
        return 0

    if "ordering" in checks:
        try:
            conn = connect()
            call(conn, "BootNotification", boot, time.monotonic() + TIMEOUT)
        except (TimeoutError, Closed, OSError) as e:
            out("connect", False, f"{type(e).__name__} {e}")
            return 0
        print(json.dumps({"event": "connected"}), flush=True)
        ordering(conn, args.version, ("Heartbeat", {}))
        conn.close()
        return 0

    if "ping" in checks or "size" in checks:
        try:
            conn = connect()
            call(conn, "BootNotification", boot, time.monotonic() + TIMEOUT)
        except (TimeoutError, Closed, OSError) as e:
            out("connect", False, f"{type(e).__name__} {e}")
            return 0
        if "ping" in checks:
            ping_checks(conn, call_once_factory())
        if "size" in checks:
            if args.large_messages:
                size_check(conn)
            else:
                out("size-128k", None, "largeMessages false: not sent")
        out("masking", not conn.masked_from_server, "the CSMS masks its frames" if conn.masked_from_server else "")
        conn.close()

    if "compression" in checks:
        offers = [
            ("offer-plain", "permessage-deflate", "accept"),
            ("offer-client-max-window-bits", "permessage-deflate; client_max_window_bits", "accept"),
            ("offer-no-context-takeover", "permessage-deflate; server_no_context_takeover; client_no_context_takeover", "either"),
            ("offer-server-max-window-bits", "permessage-deflate; server_max_window_bits=10", "either"),
            ("offer-unknown-parameter", "permessage-deflate; x-ocpp-interop-unknown", "decline"),
            ("offer-fallback", "permessage-deflate; x-ocpp-interop-unknown, permessage-deflate", "accept"),
        ]
        for name, offer, want in offers:
            try:
                conn = connect(offer)
            except (TimeoutError, Closed, OSError) as e:
                out(name, False, f"the handshake failed: {type(e).__name__} {e}")
                continue
            answer = parse_extensions(conn.headers.get("sec-websocket-extensions", ""))
            deflate = [p for n, p in answer if n == "permessage-deflate"]
            problem = response_problem(offer, deflate)
            if problem:
                out(name, False, problem)
            elif want == "accept" and not deflate:
                out(name, False, f"declined: {offer}")
            elif want == "decline" and deflate:
                out(name, False, f"accepted an offer with an unknown parameter: {conn.headers.get('sec-websocket-extensions')}")
            else:
                ok, detail = True, conn.headers.get("sec-websocket-extensions", "declined")
                if deflate:
                    conn.deflate = deflate[0]
                    try:  # the negotiated parameters work: compressed CALLs, with context takeover
                        call(conn, "BootNotification", boot, time.monotonic() + TIMEOUT, compress=True)
                        call(conn, "Heartbeat", {}, time.monotonic() + TIMEOUT, compress=True)
                        call(conn, "Heartbeat", {}, time.monotonic() + TIMEOUT, compress=True)
                    except (TimeoutError, Closed, OSError, zlib.error) as e:
                        ok, detail = False, f"compressed CALLs on {detail}: {type(e).__name__} {e}"
                out(name, ok, detail)
                if ok and name == "offer-plain":
                    try:  # RSV1 is per message: an uncompressed one on the same connection
                        call(conn, "Heartbeat", {}, time.monotonic() + TIMEOUT, compress=False)
                        out("compressed-then-uncompressed", True)
                    except (TimeoutError, Closed, OSError) as e:
                        out("compressed-then-uncompressed", False, f"{type(e).__name__} {e}")
                    if args.large_messages:
                        size_check(conn, compress=True, check="compressed-size-128k")
            conn.close()
    return 0


def response_problem(offer, accepted):
    """What RFC 7692 §7.1 forbids in the parameters of an accepted offer."""
    if len(accepted) > 1:
        return "permessage-deflate accepted twice"
    if not accepted:
        return ""
    p = accepted[0]
    offers = parse_extensions(offer)
    allowed = {"server_no_context_takeover", "client_no_context_takeover", "server_max_window_bits", "client_max_window_bits"}
    unknown = set(p) - allowed
    if unknown:
        return f"unknown parameters in the response: {sorted(unknown)}"
    for k in ("server_max_window_bits", "client_max_window_bits"):
        if k in p and (p[k] is True or not str(p[k]).isdigit() or not 8 <= int(p[k]) <= 15):
            return f"{k}={p[k]}: not a value of 8 to 15"
    if "client_max_window_bits" in p and not any("client_max_window_bits" in o for _, o in offers):
        return "client_max_window_bits in the response, not in the offer (RFC 7692 §7.1.2.2)"
    for _, o in offers:
        if "server_max_window_bits" in o and "x-ocpp-interop-unknown" not in o:
            if "server_max_window_bits" not in p:
                return "server_max_window_bits offered and accepted without it in the response (RFC 7692 §7.1.2.1)"
            if int(p["server_max_window_bits"]) > int(o["server_max_window_bits"]):
                return "server_max_window_bits larger than offered"
        if "server_no_context_takeover" in o and "server_no_context_takeover" not in p:
            return "server_no_context_takeover offered and accepted without it in the response (RFC 7692 §7.1.1.1)"
    return ""


# ---- the probe as a CSMS, the adapter's station under test ----

def accept_station(srv, subprotocol, wait):
    """The next connection of the station, upgraded with subprotocol."""
    srv.settimeout(wait)
    sock, _ = srv.accept()
    sock.settimeout(TIMEOUT)
    buf = b""
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            sock.close()
            raise Closed("closed during the handshake")
        buf += data
    head, _, rest = buf.partition(b"\r\n\r\n")
    key = ""
    for h in head.decode(errors="replace").split("\r\n")[1:]:
        k, _, v = h.partition(":")
        if k.strip().lower() == "sec-websocket-key":
            key = v.strip()
    accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
    sock.sendall(("\r\n".join(["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                                f"Sec-WebSocket-Accept: {accept}", f"Sec-WebSocket-Protocol: {subprotocol}"])
                  + "\r\n\r\n").encode())
    return Conn(sock, client=False, rest=rest)


def station(args):
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    args.port = srv.getsockname()[1]  # --port 0: a free one
    srv.listen(1)
    srv.settimeout(args.accept_timeout)
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    try:
        sock, _ = srv.accept()
    except socket.timeout:
        out("connect", False, "no connection from the station")
        return 0
    sock.settimeout(TIMEOUT)
    buf = b""
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            out("connect", False, "closed during the handshake")
            return 0
        buf += data
    head, _, rest = buf.partition(b"\r\n\r\n")
    hdr = {}
    for h in head.decode(errors="replace").split("\r\n")[1:]:
        k, _, v = h.partition(":")
        hdr[k.strip().lower()] = v.strip()
    offered = parse_extensions(hdr.get("sec-websocket-extensions", ""))
    out("offer", None, hdr.get("sec-websocket-extensions", "none"))
    accept = base64.b64encode(hashlib.sha1((hdr.get("sec-websocket-key", "") + GUID).encode()).digest()).decode()
    lines = ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
             f"Sec-WebSocket-Accept: {accept}", f"Sec-WebSocket-Protocol: {args.subprotocol}"]
    deflate = None
    if args.mode == "ext-unoffered":
        lines.append("Sec-WebSocket-Extensions: permessage-deflate")
    elif args.mode == "ext-unknown":
        lines.append("Sec-WebSocket-Extensions: permessage-deflate; x-ocpp-interop-unknown")
    elif args.mode == "no-context-takeover":
        if not any(n == "permessage-deflate" for n, _ in offered):
            out("no-context-takeover", False, "the station did not offer permessage-deflate")
            return 0
        lines.append("Sec-WebSocket-Extensions: permessage-deflate; server_no_context_takeover; client_no_context_takeover")
        deflate = {"server_no_context_takeover": True, "client_no_context_takeover": True}
    sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
    conn = Conn(sock, client=False, rest=rest)
    conn.deflate = deflate

    if args.mode in ("ext-unoffered", "ext-unknown"):
        # The station must fail the connection: anything but a close or the
        # end of TCP within the time is a failure.
        try:
            kind, data = conn.recv(time.monotonic() + 5)
            out(args.mode, False, f"the station went on after an invalid extension response: {kind} {str(data)[:120]}")
        except Closed:
            out(args.mode, True, "the station closed the connection")
        except TimeoutError:
            out(args.mode, False, "the station kept the connection open")
        except OSError as e:
            out(args.mode, True, f"the station ended the connection: {e}")
        return 0

    def call_once(c, deadline, how):
        mid = str(uuid.uuid4())[:36]
        if how == "fragmented":
            send_fragmented(c, json.dumps([2, mid, "ClearCache", {}]))
            return await_result(c, mid, deadline)
        return call(c, "ClearCache", {}, deadline)

    if args.mode == "no-context-takeover":
        try:
            for i in range(3):  # three alike answers: the second and third would back-reference
                msg = call(conn, "ClearCache", {}, time.monotonic() + TIMEOUT, compress=True, fresh_inflate=True)
            out("no-context-takeover", True, f"three answers inflated on their own: message type {msg[0]}")
        except zlib.error as e:
            out("no-context-takeover", False, f"an answer of the station does not inflate on its own: {e}")
        except (TimeoutError, Closed, OSError) as e:
            out("no-context-takeover", False, f"{type(e).__name__} {e}")
        conn.close()
        return 0

    if args.mode == "errors":
        print(json.dumps({"event": "connected"}), flush=True)
        reopen = None
        if args.reconnect_wait:
            def reopen():
                return accept_station(srv, args.subprotocol, args.reconnect_wait)
        try:
            finished = scripted_errors(conn, args.version, time.monotonic() + 300)
        except (Closed, OSError) as e:
            out("scripted-steps", None, f"the station closed the connection during the scripted steps: {e}")
            conn, finished = None, True
        if finished:
            malformed_battery(conn, args.version, "station", reopen)
            return 0
        out("errors", False, "the harness never sent done")
        conn.close()
        return 0

    if args.mode == "ordering":
        print(json.dumps({"event": "connected"}), flush=True)
        ordering(conn, args.version, ("ClearCache", {}))
        conn.close()
        return 0

    if ping_checks(conn, call_once):
        if args.large_messages:
            size_check(conn)
        else:
            out("size-128k", None, "largeMessages false: not sent")
    out("masking", not conn.unmasked_from_client, "the station sends unmasked frames" if conn.unmasked_from_client else "")
    conn.close()
    return 0


# ---- certificate rotation and security events: a TLS CSMS in phases ----

def now_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def mini_answer(version, action):
    """A valid minimal answer of a CSMS, or None for NotImplemented."""
    if action == "BootNotification":
        return {"status": "Accepted", "currentTime": now_iso(), "interval": 300}
    if action == "Heartbeat":
        return {"currentTime": now_iso()}
    if action in ("StatusNotification", "SecurityEventNotification", "NotifyEvent", "FirmwareStatusNotification",
                  "LogStatusNotification", "DiagnosticsStatusNotification", "NotifyReport", "MeterValues"):
        return {}
    return None


def tls_context(directory, tls11):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.path.join(directory, "server.crt"), os.path.join(directory, "server.key"))
    if tls11:
        ctx.set_ciphers("DEFAULT:@SECLEVEL=0")
        ctx.minimum_version = ssl.TLSVersion.TLSv1
        ctx.maximum_version = ssl.TLSVersion.TLSv1_1
    else:
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    return ctx


def can_offer_tls11(directory):
    """Whether this host's OpenSSL completes a TLS 1.1 handshake with itself."""
    try:
        sctx = tls_context(directory, True)
        cctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        cctx.check_hostname, cctx.verify_mode = False, ssl.CERT_NONE
        cctx.set_ciphers("DEFAULT:@SECLEVEL=0")
        cctx.minimum_version = ssl.TLSVersion.TLSv1
        cctx.maximum_version = ssl.TLSVersion.TLSv1_1
    except (ssl.SSLError, ValueError, OSError):
        return False
    lsn = socket.socket()
    lsn.bind(("127.0.0.1", 0))
    lsn.listen(1)
    result = {}

    def serve():
        try:
            c, _ = lsn.accept()
            c.settimeout(5)
            with sctx.wrap_socket(c, server_side=True) as t:
                result["version"] = t.version()
        except (ssl.SSLError, OSError):
            pass
    th = threading.Thread(target=serve, daemon=True)
    th.start()
    try:
        with socket.create_connection(lsn.getsockname(), timeout=5) as c, cctx.wrap_socket(c) as t:
            t.version()
    except (ssl.SSLError, OSError):
        pass
    th.join(6)
    lsn.close()
    return result.get("version") in ("TLSv1", "TLSv1.1")


def ws_accept(sock, subprotocol):
    buf = b""
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            raise Closed("closed during the WebSocket handshake")
        buf += data
    head, _, rest = buf.partition(b"\r\n\r\n")
    hdr = {}
    for h in head.decode(errors="replace").split("\r\n")[1:]:
        k, _, v = h.partition(":")
        hdr[k.strip().lower()] = v.strip()
    accept = base64.b64encode(hashlib.sha1((hdr.get("sec-websocket-key", "") + GUID).encode()).digest()).decode()
    sock.sendall(("\r\n".join(["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                                f"Sec-WebSocket-Accept: {accept}", f"Sec-WebSocket-Protocol: {subprotocol}"]) + "\r\n\r\n").encode())
    return Conn(sock, client=False, rest=rest)


def tls_csms(args):
    phases = []
    for spec in args.phase:
        parts = spec.split(":")
        if len(parts) < 3 or parts[2] not in ("ok", "refused"):
            print(f"ws-probe: bad --phase {spec}", file=sys.stderr)
            return 2
        phases.append({"name": parts[0], "dir": parts[1], "expect": parts[2], "tls11": "tls11" in parts[3:]})
    events = []          # (phase, type)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    args.port = srv.getsockname()[1]  # --port 0: a free one
    srv.listen(4)
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    tls11_ok = None
    for i, ph in enumerate(phases):
        last = i == len(phases) - 1
        if ph["tls11"]:
            if tls11_ok is None:
                tls11_ok = can_offer_tls11(ph["dir"])
            if not tls11_ok:
                out(f"phase-{ph['name']}", None, "this host cannot offer TLS 1.1: not run")
                continue
        ctx = tls_context(ph["dir"], ph["tls11"])
        srv.settimeout(args.phase_timeout)
        try:
            raw, _ = srv.accept()
        except socket.timeout:
            out(f"phase-{ph['name']}", False, f"no connection attempt within {args.phase_timeout:.0f} s: the station did not re-dial")
            if ph["expect"] == "ok":
                break
            continue
        raw.settimeout(TIMEOUT)
        try:
            sock = ctx.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError) as e:
            raw.close()
            reason = getattr(e, "reason", None) or str(e)
            if ph["expect"] == "refused":
                out(f"phase-{ph['name']}", True, f"the station did not complete the TLS handshake ({reason})")
            else:
                out(f"phase-{ph['name']}", False, f"the TLS handshake failed ({reason})")
            continue
        version, conn = sock.version(), None
        try:
            conn = ws_accept(sock, args.subprotocol)
            own = str(uuid.uuid4())[:36]
            conn.send_text(json.dumps([2, own, "ClearCache", {}]))
            answered, closes = False, time.monotonic() + TIMEOUT
            while True:
                deadline = closes if not answered else hold_end
                try:
                    kind, data = conn.recv(deadline)
                except TimeoutError:
                    if not answered:
                        raise
                    break
                if kind != "text":
                    continue
                msg = json.loads(data)
                if msg[0] in (3, 4) and msg[1] == own and not answered:
                    answered = True
                    hold_end = time.monotonic() + (args.final_hold if last else args.hold)
                elif msg[0] == 2:
                    action = msg[2]
                    payload = msg[3] if len(msg) > 3 else {}
                    if action == "SecurityEventNotification" and isinstance(payload, dict):
                        events.append((ph["name"], payload.get("type")))
                    answer = mini_answer(args.version, action)
                    if answer is None:
                        conn.send_text(json.dumps([4, msg[1], "NotImplemented", "ocpp-interop ws-probe", {}]))
                    else:
                        conn.send_text(json.dumps([3, msg[1], answer]))
            if ph["expect"] == "ok":
                out(f"phase-{ph['name']}", True, f"{version}, the station answered a CALL")
            else:
                out(f"phase-{ph['name']}", False, f"the station completed {version} and answered a CALL")
        except (TimeoutError, Closed, OSError, ValueError) as e:
            out(f"phase-{ph['name']}", False, f"{version} completed, then {type(e).__name__} {e}")
        finally:
            # 1001, going away: what a CSMS sends when it restarts.
            if conn is not None:
                conn.close(1001)
            sock.close()
    srv.close()
    out("security-events", None, "; ".join(f"{t} (after {p})" for p, t in events) or "no SecurityEventNotification")
    return 0


# ---- offline: connections lost with CALLs in flight, CALLs while offline ----
#
# What happens to a CALL whose connection is lost, and to one made while
# there is no connection, is the stack's (queues, retries and their limits
# are application or configuration matters in OCPP; the 2.x attempts and
# intervals of transaction messages are in Part 2, which the suite does not
# judge). The probe records it. It judges only OCPP-J's message IDs (1.6
# §4.1.3, 2.x Part 4 §4.1.4: a CALL's ID differs from every earlier CALL ID
# of its sender on the connection) and, with a declared reconnect, that the
# station comes back.

def step_of(action, payload):
    return payload.get("messageId", "") if action == "DataTransfer" and isinstance(payload, dict) else ""


def id_checks(conns, who):
    """conns: one list of (id, action, payload text, step) per connection."""
    bad, reused = [], []
    for n, seen in enumerate(conns, 1):
        first = {}
        for mid, action, text, step in seen:
            # The rule is against the ID of "any other CALL" on the
            # connection: the same CALL (action and payload) sent again with
            # its ID is not another CALL, and is not judged.
            if mid in first and first[mid] != (action, text):
                bad.append(f"connection {n}: {mid} for {first[mid][0]} and {action}")
            first.setdefault(mid, (action, text))
    for n in range(1, len(conns)):
        earlier = {m: (a, t) for c in conns[:n] for m, a, t, _ in c}
        for mid, action, text, step in conns[n]:
            if mid in earlier:
                reused.append(f"{step or action} {mid} again on connection {n + 1}"
                              + (" (the same CALL)" if earlier[mid] == (action, text) else " (another CALL)"))
    out("message-ids", not bad, "; ".join(bad) if bad else f"{who}: no CALL ID reused on a connection")
    out("message-ids-across-connections", None, "; ".join(reused) if reused else "no CALL ID of an earlier connection reused")


def where(conns, prefix):
    hits = [(n, step) for n, seen in enumerate(conns, 1) for _, _, _, step in seen if step.startswith(prefix)]
    return hits


def offline_csms(args):
    """The probe as the CSMS of a client run --reconnect station."""
    answer_of = lambda mid, step: json.dumps([3, mid, {"status": "Accepted", "data": f"{step}-answer"}])

    def listen():
        lsn = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        lsn.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        lsn.bind(("0.0.0.0", args.port))
        args.port = lsn.getsockname()[1]  # --port 0: a free one
        lsn.listen(4)
        return lsn
    lsn, conns, delays, t_drop = listen(), [], [], None
    end, finished, errs = time.monotonic() + args.total, False, 0
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    while not finished and time.monotonic() < end:
        lsn.settimeout(max(end - time.monotonic(), 1))
        try:
            sock, _ = lsn.accept()
        except (socket.timeout, OSError):
            break
        sock.settimeout(TIMEOUT)
        try:
            conn = ws_accept(sock, args.subprotocol)
        except (Closed, OSError):
            sock.close()
            continue
        seen, drop, grace = [], False, None
        conns.append(seen)
        if t_drop is not None:
            delays.append(round(time.monotonic() - t_drop, 1))
            t_drop = None
        print(json.dumps({"event": "connected", "n": len(conns)}), flush=True)
        while time.monotonic() < end and (grace is None or time.monotonic() < grace):
            try:
                kind, data = conn.recv(min(time.monotonic() + 1, grace or end))
            except TimeoutError:
                continue
            except (Closed, OSError):
                break
            if kind != "text":
                continue
            try:
                msg = json.loads(data)
            except ValueError:
                continue
            if not isinstance(msg, list) or len(msg) < 3 or msg[0] != 2:
                continue
            mid, action = msg[1], msg[2]
            payload = msg[3] if len(msg) > 3 else {}
            step = step_of(action, payload)
            seen.append((mid, action, json.dumps(payload, sort_keys=True), step))
            print(json.dumps({"event": "call", "n": len(conns), "step": step or action}), flush=True)
            if not step:
                ans = mini_answer(args.version, action)
                conn.send_text(json.dumps([3, mid, ans]) if ans is not None
                               else json.dumps([4, mid, "NotImplemented", "ocpp-interop ws-probe", {}]))
            elif step.startswith("inflight") and len(conns) == 1:
                drop = True
                break
            elif step.startswith("err"):
                errs += 1
                conn.send_text(json.dumps([4, mid, "InternalError", "ocpp-interop ws-probe: on purpose", {}]))
            elif step == "done":
                conn.send_text(answer_of(mid, step))
                finished, grace = True, time.monotonic() + args.grace
            else:
                conn.send_text(answer_of(mid, step))
                # What the station may report as answered (smoke.sh answered_step).
                print(json.dumps({"event": "answered", "n": len(conns), "step": step, "data": f"{step}-answer"}),
                      flush=True)
        if drop:
            # Lost, not closed: no close frame, and nobody listens for a while.
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            sock.close()
            lsn.close()
            t_drop = time.monotonic()
            print(json.dumps({"event": "dropped"}), flush=True)
            time.sleep(args.down)
            lsn = listen()
            print(json.dumps({"event": "up"}), flush=True)
        else:
            conn.close(1000 if finished else 1001)
    lsn.close()
    plain = [[(m, a, t, st) for m, a, t, st in c] for c in conns]
    dropped = len(conns) >= 1 and any(st.startswith("inflight") for _, _, _, st in (conns[0] if conns else []))
    if not dropped:
        out("offline", False, "the station never sent the in-flight CALL")
        return 0
    out("reconnect", len(conns) >= 2, f"reconnected after {delays[0]} s" if delays else
        f"no new connection within {args.total:.0f} s of the start")
    id_checks(plain, "station")
    resent = where(plain[1:], "inflight")
    out("inflight-resent", None, ("the CALL lost in flight was sent again on the next connection" if resent
                                  else "the CALL lost in flight was not sent again"))
    late = where(plain[1:], "offline")
    out("offline-delivered", None, ("the CALL made while offline was sent after the reconnect" if late
                                    else "the CALL made while offline was never sent"))
    queued = [st for _, st in where(plain[1:], "queued")]
    out("queued", None, (f"sent after the reconnect, in this order: {', '.join(queued)}" if queued
                         else "none of the CALLs made while offline was sent after the reconnect"))
    out("retry-after-callerror", None, f"the CALL answered InternalError was sent {errs} time(s)")
    return 0


def offline_station(args):
    """The probe as a station of the adapter's CSMS: it drops the connection
    with the CSMS's CALL in flight, stays away, and connects again."""
    boot = json.loads(args.boot)
    conns = []

    def connect():
        conn = handshake_client(args.url, args.subprotocol, args.user, args.password)
        call(conn, "BootNotification", boot, time.monotonic() + TIMEOUT)
        conns.append([])
        print(json.dumps({"event": "connected", "n": len(conns)}), flush=True)
        return conn
    try:
        conn = connect()
    except (TimeoutError, Closed, OSError) as e:
        out("connect", False, f"{type(e).__name__} {e}")
        return 0
    end, grace = time.monotonic() + args.total, None
    while time.monotonic() < end and (grace is None or time.monotonic() < grace):
        try:
            kind, data = conn.recv(min(time.monotonic() + 1, grace or end))
        except TimeoutError:
            continue
        except (Closed, OSError):
            out("offline", False, "the CSMS closed the connection")
            return 0
        if kind != "text":
            continue
        msg = json.loads(data)
        if not isinstance(msg, list) or len(msg) < 3 or msg[0] != 2:
            continue
        mid, action = msg[1], msg[2]
        payload = msg[3] if len(msg) > 3 else {}
        step = step_of(action, payload)
        conns[-1].append((mid, action, json.dumps(payload, sort_keys=True), step))
        print(json.dumps({"event": "call", "n": len(conns), "step": step or action}), flush=True)
        if step.startswith("inflight") and len(conns) == 1:
            try:
                conn.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            conn.sock.close()
            print(json.dumps({"event": "dropped"}), flush=True)
            time.sleep(args.down)
            try:
                conn = connect()
            except (TimeoutError, Closed, OSError) as e:
                out("reconnect", False, f"the probe could not connect again: {type(e).__name__} {e}")
                return 0
            continue
        if not step:
            conn.send_text(json.dumps([4, mid, "NotImplemented", "ocpp-interop ws-probe", {}]))
            continue
        conn.send_text(json.dumps([3, mid, {"status": "Accepted", "data": f"{step}-answer"}]))
        if step == "done":
            grace = time.monotonic() + args.grace
    conn.close()
    if len(conns) < 2:
        out("offline", False, "the CSMS never sent the in-flight CALL")
        return 0
    id_checks(conns, "CSMS")
    resent = where(conns[1:], "inflight") + where(conns[1:], "offline")
    out("resent", None, ("sent again on the new connection: " + ", ".join(st for _, st in resent)) if resent
        else "neither the CALL lost in flight nor the one made while the station was away was sent on the new connection")
    return 0


# ---- errors: CALLERRORs through `call`, and malformed frames ----
#
# OCPP-J 1.6 §4.2.3 and 2.x Part 4 §4.3 list the error codes of each
# version; a CALLERROR is [4, id, code, description, details] with details a
# JSON object; an action the receiver does not know is NotImplemented; a
# corrupt CALL whose ID can be read gets a CALLERROR with that ID (1.6 §4,
# 2.x Part 4 §4.2.3), and in 2.x one whose ID cannot be read a CALLERROR
# with ID "-1" (Part 4 §4.2.3). 2.x ignores a frame of an unknown message type
# (errata 1161 and 1163 to Part 4). RFC 6455 §8.1: text that is not UTF-8
# fails the WebSocket connection. Which code a schema violation gets, and
# whether an endpoint validates at all or closes on garbage, the probe
# records.

CODES = {
    "1.6": ["NotImplemented", "NotSupported", "InternalError", "ProtocolError", "SecurityError", "FormationViolation",
            "PropertyConstraintViolation", "OccurenceConstraintViolation", "TypeConstraintViolation", "GenericError"],
    "2.x": ["FormatViolation", "GenericError", "InternalError", "MessageTypeNotSupported", "NotImplemented", "NotSupported",
            "OccurrenceConstraintViolation", "PropertyConstraintViolation", "ProtocolError", "RpcFrameworkError",
            "SecurityError", "TypeConstraintViolation"],
}
ERROR_DESCRIPTION = "ocpp-interop: an error on purpose, with \u00fcn\u00efc\u00f6de"
ERROR_DETAILS = {"otfabric": {"nested": [1, "two", None, True, 2.5]}}


def codes_of(version):
    return CODES["1.6" if version == "1.6" else "2.x"]


def scripted_errors(conn, version, end):
    """Answer the adapter's DataTransfer CALLs by their messageId until "done":
    callerror-CODE with that CALLERROR, callerror-empty with an empty
    description and details, badresult-* with a CALLRESULT whose payload
    is an array, anything else Accepted."""
    while time.monotonic() < end:
        try:
            kind, data = conn.recv(end)
        except TimeoutError:
            break
        if kind != "text":
            continue
        msg = json.loads(data)
        if not isinstance(msg, list) or len(msg) < 3 or msg[0] != 2:
            continue
        mid, action = msg[1], msg[2]
        step = step_of(action, msg[3] if len(msg) > 3 else {})
        if step == "callerror-empty":
            conn.send_text(json.dumps([4, mid, "GenericError", "", {}]))
        elif step.startswith("callerror-"):
            conn.send_text(json.dumps([4, mid, step[len("callerror-"):], ERROR_DESCRIPTION, ERROR_DETAILS]))
        elif step.startswith("badresult"):
            conn.send_text(json.dumps([3, mid, []]))
        elif step:
            conn.send_text(json.dumps([3, mid, {"status": "Accepted", "data": f"{step}-answer"}]))
            if step == "done":
                return True
        else:
            ans = mini_answer(version, action)
            conn.send_text(json.dumps([3, mid, ans]) if ans is not None
                           else json.dumps([4, mid, "NotImplemented", "ocpp-interop ws-probe", {}]))
    return False


def malformed_frames(version, target):
    """(name, how, frame, expect) for an adapter of role target; expect is
    notimplemented, callerror (judged: a CALLERROR with the ID),
    ignored-2x, fail-connection or record."""
    two = version != "1.6"
    if target == "csms":
        live, missing, wrong = ("Heartbeat", {}), ("BootNotification", {}), (
            ("BootNotification", {"chargePointVendor": 1, "chargePointModel": "x"}) if not two else
            ("BootNotification", {"reason": "PowerUp", "chargingStation": {"model": 1, "vendorName": "x"}}))
        extra = ("Heartbeat", {"otfabricUnknown": 1})
    else:
        live, missing = ("ClearCache", {}), ("ChangeAvailability", {})
        wrong = (("ChangeAvailability", {"connectorId": "one", "type": "Operative"}) if not two else
                 ("ChangeAvailability", {"operationalStatus": "Operative", "evse": {"id": "one"}}))
        extra = ("ClearCache", {"otfabricUnknown": 1})
    i = iter(range(1000))
    nid = lambda: f"otf-bad-{next(i)}"
    return live, [
        ("unknown-action", "text", lambda m: [2, m, "OTFabricUnknownAction", {}], "notimplemented"),
        ("payload-not-object", "text", lambda m: [2, m, live[0], []], "record"),
        ("missing-required", "text", lambda m: [2, m, missing[0], missing[1]], "record"),
        ("wrong-type", "text", lambda m: [2, m, wrong[0], wrong[1]], "record"),
        ("unknown-property", "text", lambda m: [2, m, extra[0], extra[1]], "record"),
        ("no-payload", "text", lambda m: [2, m, live[0]], "callerror"),
        ("action-not-string", "text", lambda m: [2, m, 42, {}], "callerror"),
        ("id-too-long", "text", lambda m: [2, "x" * 37, live[0], live[1]], "record"),
        ("id-not-string", "text", lambda m: [2, 42, live[0], live[1]], "record"),
        ("not-an-array", "text", lambda m: {"messageTypeId": 2, "messageId": m}, "minus1-2x"),
        ("empty-array", "text", lambda m: [], "minus1-2x"),
        ("not-json", "raw", lambda m: '[2, "' + m + '", "' + live[0] + '", {', "minus1-2x"),
        ("unknown-type", "text", lambda m: [7, m, live[0], live[1]], "ignored-2x"),
        ("binary-frame", "binary", lambda m: [2, m, live[0], live[1]], "record"),
        ("invalid-utf8", "bytes", lambda m: b'[2, "' + m.encode() + b'", "\xff\xfe", {}]', "fail-connection"),
    ], nid


def malformed_battery(conn, version, target, reopen=None):
    """Send each malformed frame and judge the answer. A case that closes the
    connection is judged on that (a failure where an answer is required)
    and the next case runs on a new connection from reopen(); without one,
    or when it fails, every case left is reported as not run (a failure
    where it is judged). Every case reports a result."""
    live, frames, nid = malformed_frames(version, target)
    codes, two = codes_of(version), version != "1.6"
    closed_after, errors_seen, reported = [], 0, set()

    def judged(expect):
        return expect in ("notimplemented", "callerror") or (two and expect in ("minus1-2x", "ignored-2x"))

    def report(name, ok, detail):
        reported.add(name)
        out(name, ok, detail)

    def answer_to(c, mid, wait):
        """The response to mid (or to "-1"), None for none, raises Closed."""
        end = time.monotonic() + wait
        while True:
            try:
                kind, data = c.recv(end)
            except TimeoutError:
                return None
            if kind != "text":
                continue
            try:
                msg = json.loads(data)
            except ValueError:
                continue
            if isinstance(msg, list) and len(msg) >= 2 and msg[0] == 2:
                ans = mini_answer(version, msg[2]) if target == "station" and len(msg) > 2 else None
                if ans is not None:
                    c.send_text(json.dumps([3, msg[1], ans]))
                else:
                    refuse_call(c, data)
                continue
            if isinstance(msg, list) and len(msg) >= 2 and msg[0] in (3, 4) and msg[1] in (mid, "x" * 37, "-1", -1, 42):
                return msg

    def shape(msg):
        if msg is None:
            return "no answer"
        if msg[0] == 3:
            return "a CALLRESULT"
        return f"CALLERROR {msg[2] if len(msg) > 2 else '?'}" + ("" if msg[1] not in ("-1", -1) else " with ID -1")

    def well_formed(msg):
        return (len(msg) == 5 and isinstance(msg[2], str) and isinstance(msg[3], str) and isinstance(msg[4], dict))

    def drop(c):
        try:
            c.close()
        except (Closed, OSError):
            pass

    lost = ""  # why there is no connection, when conn is None

    def usable():
        nonlocal conn, lost, reopen
        if conn is not None:
            return True
        if reopen is None:
            lost = lost or "the connection was lost and the probe has no way to open another"
            return False
        try:
            conn = reopen()
            return True
        except (TimeoutError, socket.timeout, Closed, OSError) as e:
            lost = f"no new connection after {closed_after[-1] if closed_after else 'the close'}: {type(e).__name__} {e}"
            reopen = None  # a failed reopen is not tried again
            return False

    bad_codes, bad_shape = [], []
    for name, how, frame, expect in frames:
        if expect == "fail-connection" and usable():
            # Still usable after the malformed frames? (robustness, recorded)
            mid = nid()
            try:
                conn.send_text(json.dumps([2, mid + "-live", live[0], live[1]]))
                msg = answer_to(conn, mid + "-live", 5)
                out("still-usable", None, f"a valid {live[0]} after the malformed frames: {shape(msg)}")
            except (Closed, OSError) as e:
                out("still-usable", None, f"closed: {e}")
                drop(conn)
                conn = None
        if not usable():
            report(name, False if judged(expect) or expect == "fail-connection" else None, f"not run: {lost}")
            continue
        mid = nid()
        body = frame(mid)
        try:
            if how == "text":
                conn.send_text(json.dumps(body))
            elif how == "raw":
                conn.send_text(body)
            elif how == "binary":
                conn.send_frame(0x2, json.dumps(body).encode())
            else:
                conn.send_frame(0x1, body)
            msg = answer_to(conn, mid, 3 if expect in ("ignored-2x", "fail-connection") else 5)
        except (Closed, OSError) as e:
            drop(conn)
            conn = None
            if expect != "fail-connection":
                closed_after.append(name)
            if expect == "fail-connection":
                report(name, True, f"the connection was failed ({e})")
            elif judged(expect):
                report(name, False, f"closed the connection instead of the required response ({e})")
            else:
                report(name, None, f"closed the connection ({e})")
            continue
        if msg is not None and msg[0] == 4:
            errors_seen += 1
            if len(msg) < 3 or msg[2] not in codes:
                bad_codes.append(f"{name}: {msg[2] if len(msg) > 2 else '?'}")
            if not well_formed(msg):
                bad_shape.append(f"{name}: {json.dumps(msg)[:120]}")
        if expect == "notimplemented":
            ok = msg is not None and msg[0] == 4 and msg[1] == mid and msg[2] == "NotImplemented"
            report(name, ok, shape(msg))
        elif expect == "callerror":
            report(name, msg is not None and msg[0] == 4 and msg[1] == mid, shape(msg))
        elif expect == "minus1-2x":
            got = msg is not None and msg[0] == 4 and msg[1] == "-1"
            report(name, got if two else None, shape(msg) + ("" if two else " (1.6: recorded)"))
        elif expect == "ignored-2x":
            # Errata 1161/1163 to 2.x Part 4: a frame of an unknown message
            # type is ignored; any answer to it is a deviation.
            report(name, (msg is None) if two else None, shape(msg) + ("" if two else " (1.6: recorded)"))
        elif expect == "fail-connection":
            report(name, False, f"the connection stayed open after text that is not UTF-8 ({shape(msg)})")
        else:
            report(name, None, shape(msg))
    if conn is not None:
        drop(conn)
    if errors_seen:
        out("error-codes", not bad_codes, "; ".join(bad_codes) if bad_codes else f"every CALLERROR code is one of {version}'s")
        out("callerror-shape", not bad_shape, "; ".join(bad_shape) if bad_shape else "every CALLERROR has a code, a description and details")
    else:
        out("error-codes", None, "no CALLERROR received: nothing to check")
        out("callerror-shape", None, "no CALLERROR received: nothing to check")
    missing = [n for n, _, _, _ in frames if n not in reported]
    out("complete", not missing, ("no result for " + ", ".join(missing)) if missing else f"a result for each of the {len(frames)} cases")
    out("survives", None, ("closed after " + ", ".join(closed_after) + " (robustness, recorded)") if closed_after
        else "the connection stayed open through every malformed frame before the invalid UTF-8")


# ---- auth: HTTP Basic authentication of profiles 1 and 2 ----
#
# OCPP-J 1.6 §3.1.1 and the 1.6 Security Whitepaper, 2.x Part 2 A00 and
# Part 4: the user name is the station identity and the CSMS SHALL check
# both the user name and the password (A00.FR.204, .207). RFC 7617: the
# credentials are base64 of user-id ":" password; RFC 7235 §2.1: the
# scheme is case-insensitive. What else a CSMS does with odd headers it
# decides; the probe records it, and the HTTP status of every refusal.

def raw_handshake(url, subprotocol, headers, ca=None):
    """The HTTP status of a WebSocket handshake with these extra headers
    (a list of (name, value)), 0 when the connection closed without one.
    Raises TimeoutError when the peer keeps it open without an answer."""
    u = urllib.parse.urlsplit(url)
    sock = socket.create_connection((u.hostname, u.port or 80), timeout=TIMEOUT)
    if u.scheme == "wss":
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.load_verify_locations(ca)
        ctx.check_hostname = False
        sock = ctx.wrap_socket(sock, server_hostname=u.hostname)
    key = base64.b64encode(os.urandom(16)).decode()
    lines = [f"GET {u.path} HTTP/1.1", f"Host: {u.hostname}:{u.port}", "Upgrade: websocket", "Connection: Upgrade",
             f"Sec-WebSocket-Key: {key}", "Sec-WebSocket-Version: 13", f"Sec-WebSocket-Protocol: {subprotocol}"]
    lines += [f"{k}: {v}" for k, v in headers]
    try:
        sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode())
        buf = b""
        while b"\r\n" not in buf:
            data = sock.recv(4096)
            if not data:
                return 0
            buf += data
    except TimeoutError:
        # Silent with the connection open: neither an answer nor a refusal.
        sock.close()
        raise
    except (OSError, ssl.SSLError):
        try:
            sock.close()
        except OSError:
            pass
        return 0
    parts = buf.split(b"\r\n", 1)[0].split()
    status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
    if status == 101:
        Conn(sock, client=True).close()  # the WebSocket closing handshake
    else:
        try:
            sock.close()
        except OSError:
            pass
    return status


def basic(user, password, scheme="Basic"):
    return f"{scheme} " + base64.b64encode(f"{user}:{password}".encode()).decode()


def auth_csms(args):
    me, pw, other, opw = args.user, args.password, args.other_user, args.other_password
    url = args.url
    b64 = lambda t: base64.b64encode(t.encode()).decode()
    cases = [
        ("valid", [("Authorization", basic(me, pw))], "accept"),
        ("no-credentials", [], "refuse"),
        ("wrong-password", [("Authorization", basic(me, pw[:-1] + ("X" if pw[-1] != "X" else "Y")))], "refuse"),
        ("password-other-case", [("Authorization", basic(me, pw.swapcase()))], "refuse"),
        ("password-prefix", [("Authorization", basic(me, pw[:-1]))], "refuse"),
        ("password-longer", [("Authorization", basic(me, pw + "0"))], "refuse"),
        ("empty-password", [("Authorization", basic(me, ""))], "refuse"),
        ("no-colon", [("Authorization", "Basic " + b64(me))], "refuse"),
        ("another-stations-credentials", [("Authorization", basic(other, opw))], "refuse"),
        ("another-stations-password", [("Authorization", basic(me, opw))], "refuse"),
        ("not-base64", [("Authorization", "Basic !!not-base64!!")], "refuse"),
        ("bearer", [("Authorization", "Bearer " + b64(me + ":" + pw))], "refuse"),
        ("scheme-lower-case", [("Authorization", basic(me, pw, "basic"))], "accept"),
        ("user-other-case", [("Authorization", basic(me.lower(), pw))], "record"),
        ("two-spaces", [("Authorization", "Basic  " + b64(me + ":" + pw))], "record"),
        ("wrong-then-right", [("Authorization", basic(me, pw + "0")), ("Authorization", basic(me, pw))], "record"),
        ("valid-again", [("Authorization", basic(me, pw))], "record"),
    ]
    for name, headers, expect in cases:
        try:
            status = raw_handshake(url, args.subprotocol, headers, args.ca)
        except OSError as e:
            # No connection (TCP or TLS), or no answer and no close within
            # TIMEOUT: not a refusal. A close after the request (status 0) is
            # one.
            why = f"no answer and no close in {TIMEOUT:g} s" if isinstance(e, TimeoutError) else f"could not connect: {e}"
            out(name, False if expect in ("accept", "refuse") else None, why)
            time.sleep(0.3)
            continue
        got = "accepted (101)" if status == 101 else (f"refused with HTTP {status}" if status else "closed without a status")
        if expect == "accept":
            out(name, status == 101, got)
        elif expect == "refuse":
            out(name, status not in (101,), got)
        else:
            out(name, None, got)
        time.sleep(0.3)
    return 0


def auth_station(args):
    """Listen for the station's handshakes; record what it sends and answer
    101 (then close) or 401."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    args.port = srv.getsockname()[1]  # --port 0: a free one
    srv.listen(4)
    srv.settimeout(args.accept_timeout)
    ctx = tls_context(args.tls_dir, False) if args.tls_dir else None
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    for n in range(args.connections):
        try:
            sock, _ = srv.accept()
        except socket.timeout:
            break
        try:
            if ctx:
                sock = ctx.wrap_socket(sock, server_side=True)
            sock.settimeout(TIMEOUT)
            buf = b""
            while b"\r\n\r\n" not in buf:
                data = sock.recv(4096)
                if not data:
                    break
                buf += data
            head = buf.partition(b"\r\n\r\n")[0].decode(errors="replace").split("\r\n")
            path = head[0].split(" ")[1] if len(head[0].split(" ")) > 1 else ""
            auths = [h.partition(":")[2].strip() for h in head[1:] if h.lower().startswith("authorization:")]
            user = password = None
            if len(auths) == 1 and auths[0][:6].lower() == "basic ":
                try:
                    user, _, password = base64.b64decode(auths[0][6:]).decode().partition(":")
                except (ValueError, UnicodeDecodeError):
                    pass
            print(json.dumps({"event": "handshake", "n": n + 1, "path": path, "authorization": len(auths),
                              "scheme": auths[0].split(" ")[0] if auths else None, "user": user,
                              "passwordLength": len(password) if password is not None else None,
                              "passwordOk": password == args.password if args.password else None}), flush=True)
            if args.respond == "401":
                sock.sendall(b"HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"ocpp\"\r\nContent-Length: 0\r\n\r\n")
            else:
                hdr = {}
                for h in head[1:]:
                    k, _, v = h.partition(":")
                    hdr[k.strip().lower()] = v.strip()
                accept = base64.b64encode(hashlib.sha1((hdr.get("sec-websocket-key", "") + GUID).encode()).digest()).decode()
                sock.sendall(("\r\n".join(["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                                             f"Sec-WebSocket-Accept: {accept}", f"Sec-WebSocket-Protocol: {args.subprotocol}"])
                              + "\r\n\r\n").encode())
                conn = Conn(sock, client=False, rest=b"")
                end = time.monotonic() + args.hold
                while time.monotonic() < end:
                    try:
                        kind, data = conn.recv(end)
                    except (TimeoutError, Closed, OSError):
                        break
                    if kind == "text":
                        msg = json.loads(data)
                        if msg[0] == 2:
                            ans = mini_answer(args.version, msg[2])
                            conn.send_text(json.dumps([3, msg[1], ans]) if ans is not None else
                                           json.dumps([4, msg[1], "NotImplemented", "ocpp-interop ws-probe", {}]))
                conn.close()
        except (OSError, ssl.SSLError) as e:
            print(json.dumps({"event": "handshake-failed", "n": n + 1, "detail": str(e)[:200]}), flush=True)
        finally:
            try:
                sock.close()
            except OSError:
                pass
    srv.close()
    return 0


# ---- handshake: RFC 6455 opening handshake and OCPP subprotocol selection ----
#
# RFC 6455 §4.2.1/§4.2.2 (server): a GET of HTTP/1.1 or later with Host,
# Upgrade containing "websocket" and Connection containing "Upgrade" (both
# case-insensitive), a Sec-WebSocket-Key of 16 bytes in base64 and
# Sec-WebSocket-Version 13; anything else is not upgraded (a version it does
# not speak with 426 and its Sec-WebSocket-Version). The 101 answer carries
# Upgrade, Connection and the right Sec-WebSocket-Accept, and at most one of
# the offered subprotocols. OCPP-J 1.6 §3.1.2, 2.x Part 4 §3.2: the station
# lists what it supports, the CSMS selects one; one that agrees to none does
# not keep that connection (it completes the handshake without the header
# and closes). §4.1 (client): a 101 with a wrong Sec-WebSocket-Accept, no
# Upgrade, or a subprotocol the client did not offer fails the connection;
# a status other than 101 is no WebSocket.

def http_exchange(url, request_lines, ca=None, body_after=b""):
    """Send the request lines; (status, headers, sock, rest). Raises
    TimeoutError when the peer keeps the connection open without an answer."""
    u = urllib.parse.urlsplit(url)
    sock = socket.create_connection((u.hostname, u.port or 80), timeout=TIMEOUT)
    if u.scheme == "wss":
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.load_verify_locations(ca)
        ctx.check_hostname = False
        sock = ctx.wrap_socket(sock, server_hostname=u.hostname)
    sock.sendall(("\r\n".join(request_lines) + "\r\n\r\n").encode() + body_after)
    buf = b""
    try:
        while b"\r\n\r\n" not in buf:
            data = sock.recv(4096)
            if not data:
                break
            buf += data
    except TimeoutError:
        sock.close()
        raise
    except (OSError, ssl.SSLError):
        pass
    head, _, rest = buf.partition(b"\r\n\r\n")
    lines = head.decode(errors="replace").split("\r\n")
    parts = lines[0].split() if lines and lines[0] else []
    status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
    hdr = {}
    for h in lines[1:]:
        k, _, v = h.partition(":")
        k = k.strip().lower()
        hdr[k] = (hdr[k] + ", " if k in hdr else "") + v.strip()
    return status, hdr, sock, rest


def closes_soon(sock, rest, wait=5.0):
    """Whether the peer closes (or sends a close frame) within wait seconds."""
    conn = Conn(sock, client=True, rest=rest)
    end = time.monotonic() + wait
    try:
        while True:
            kind, data = conn.recv(end)
            if kind == "text":
                continue
    except Closed:
        return True
    except (TimeoutError, OSError):
        return False


def handshake_csms(args):
    u = urllib.parse.urlsplit(args.url)
    path, host = u.path, f"{u.hostname}:{u.port}"
    auth = [f"Authorization: {basic(args.user, args.password)}"] if args.user else []
    ours = args.subprotocol
    others = [p for p in ("ocpp1.6", "ocpp2.0.1", "ocpp2.1") if p != ours]

    def req(method="GET", version="HTTP/1.1", upgrade="websocket", connection="Upgrade", key=None, wsv="13",
            protocols=(ours,), extra=(), target=None, with_host=True):
        k = key if key is not None else base64.b64encode(os.urandom(16)).decode()
        lines = [f"{method} {target or path} {version}"]
        if with_host:
            lines.append(f"Host: {host}")
        if upgrade is not None:
            lines.append(f"Upgrade: {upgrade}")
        if connection is not None:
            lines.append(f"Connection: {connection}")
        if k != "":
            lines.append(f"Sec-WebSocket-Key: {k}")
        if wsv is not None:
            lines.append(f"Sec-WebSocket-Version: {wsv}")
        for pr in protocols:
            lines.append(f"Sec-WebSocket-Protocol: {pr}")
        return lines + auth + list(extra), k

    def run(name, lines_key, expect):
        lines, key = lines_key
        try:
            status, hdr, sock, rest = http_exchange(args.url, lines, args.ca)
        except OSError as e:
            # No connection, or no answer and no close within TIMEOUT: a
            # judged case fails; an observation records it.
            why = f"no answer and no close in {TIMEOUT:g} s" if isinstance(e, TimeoutError) else f"no connection: {e}"
            out(name, False if expect in ("upgrade", "refuse", "no-agreement") else None, why)
            return
        chosen = hdr.get("sec-websocket-protocol")
        offered = [l.split(":", 1)[1].strip() for l in lines if l.lower().startswith("sec-websocket-protocol:")]
        offered = [p.strip() for o in offered for p in o.split(",")]
        detail = f"HTTP {status}" + (f", subprotocol {chosen}" if chosen else "")
        if expect == "upgrade":
            want = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
            problems = []
            if status != 101:
                problems.append("not upgraded")
            else:
                if hdr.get("sec-websocket-accept") != want:
                    problems.append("wrong Sec-WebSocket-Accept")
                if "websocket" not in hdr.get("upgrade", "").lower():
                    problems.append("no Upgrade: websocket")
                if "upgrade" not in hdr.get("connection", "").lower():
                    problems.append("no Connection: Upgrade")
                if chosen != ours:
                    problems.append(f"selected {chosen!r}, not {ours}")
            out(name, not problems, detail + ("; " + "; ".join(problems) if problems else ""))
        elif expect == "refuse":
            out(name, status != 101, detail)
        elif expect == "no-agreement":
            # Nothing it speaks was offered: never a subprotocol that was not
            # offered, and no connection left open without one.
            if status == 101 and chosen and chosen not in offered:
                out(name, False, detail + ": a subprotocol that was not offered")
            elif status == 101 and chosen:
                out(name, False, detail + ": selected an offered subprotocol of another version")
            elif status == 101:
                closed = closes_soon(sock, rest)
                out(name, closed, detail + (", then closed" if closed else ", and the connection stayed open"))
            else:
                out(name, True, detail + " (refused before the upgrade)")
        else:
            out(name, None, detail)
        if status == 101:
            Conn(sock, client=True, rest=rest).close()  # the closing handshake
        else:
            try:
                sock.close()
            except OSError:
                pass
        time.sleep(0.2)

    run("valid", req(), "upgrade")
    run("subprotocol-list", req(protocols=(", ".join(others[:1] + ["ocpp-interop.unknown", ours]),)), "upgrade")
    run("subprotocol-two-headers", req(protocols=(others[0], ours)), "upgrade")
    run("subprotocol-unknown-first", req(protocols=("ocpp-interop.unknown, " + ours,)), "upgrade")
    run("subprotocol-other-version", req(protocols=(others[0],)), "no-agreement")
    run("subprotocol-unknown", req(protocols=("ocpp-interop.unknown",)), "no-agreement")
    run("subprotocol-none", req(protocols=()), "no-agreement")
    run("subprotocol-upper-case", req(protocols=(ours.upper(),)), "record")
    run("upgrade-mixed-case", req(upgrade="WebSocket"), "upgrade")
    run("connection-token-list", req(connection="keep-alive, Upgrade"), "upgrade")
    run("connection-lower-case", req(connection="upgrade"), "upgrade")
    run("origin-header", req(extra=["Origin: http://ocpp-interop.invalid"]), "record")
    run("unknown-header", req(extra=["X-OCPP-Interop: 1"]), "upgrade")
    # RFC 6455 §4.4 lets a server speak more versions than 13 (its example
    # names 13, 8 and 7): 8 is recorded; a version nobody speaks (25, the
    # example of §4.4) is refused.
    run("websocket-version-8", req(wsv="8"), "record")
    run("websocket-version-unknown", req(wsv="25"), "refuse")
    run("no-websocket-version", req(wsv=None), "refuse")
    run("no-key", req(key=""), "refuse")
    run("key-not-16-bytes", req(key=base64.b64encode(b"short").decode()), "refuse")
    run("no-upgrade", req(upgrade=None), "refuse")
    run("no-connection", req(connection=None), "refuse")
    run("post", req(method="POST"), "refuse")
    run("http-1.0", req(version="HTTP/1.0"), "refuse")
    run("no-host", req(with_host=False), "record")
    run("trailing-slash", req(target=path + "/"), "record")
    run("query-string", req(target=path + "?ocpp-interop=1"), "record")
    run("percent-encoded-identity", req(target=path.rsplit("/", 1)[0] + "/" + "".join(f"%{b:02X}" for b in path.rsplit("/", 1)[1].encode())), "record")
    def connect():
        return handshake_client(args.url, args.subprotocol, args.user, args.password)
    framing_csms(args, connect)
    # The refusal of an unknown version names the versions the server speaks
    # (§4.4).
    lines, _ = req(wsv="25")
    try:
        status, hdr, sock, _ = http_exchange(args.url, lines, args.ca)
        sock.close()
        out("version-refusal-names-13", None, f"HTTP {status}, Sec-WebSocket-Version {hdr.get('sec-websocket-version')!r}")
    except OSError as e:
        out("version-refusal-names-13", None, str(e))
    return 0


def handshake_station(args):
    """One handshake of the station: check the request (RFC 6455 §4.1, the
    version's subprotocol offered, the identity last in the path), then answer
    as --respond says: ok, wrong-accept, no-upgrade, other-subprotocol,
    no-subprotocol, status-200, status-302."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    args.port = srv.getsockname()[1]  # --port 0: a free one
    srv.listen(2)
    srv.settimeout(args.accept_timeout)
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    try:
        sock, _ = srv.accept()
    except socket.timeout:
        out("request", False, "no connection from the station")
        return 0
    sock.settimeout(TIMEOUT)
    buf = b""
    while b"\r\n\r\n" not in buf:
        data = sock.recv(4096)
        if not data:
            break
        buf += data
    head, _, rest = buf.partition(b"\r\n\r\n")
    lines = head.decode(errors="replace").split("\r\n")
    first = lines[0].split()
    hdr = {}
    for h in lines[1:]:
        k, _, v = h.partition(":")
        k = k.strip().lower()
        hdr[k] = (hdr[k] + ", " if k in hdr else "") + v.strip()
    offered = [p.strip() for p in hdr.get("sec-websocket-protocol", "").split(",") if p.strip()]
    if args.respond == "ok":
        problems = []
        if not first or first[0] != "GET":
            problems.append(f"method {first[:1]}")
        # RFC 6455 §4.1: HTTP/1.1 or later.
        m = re.fullmatch(r"HTTP/(\d+)\.(\d+)", first[2]) if len(first) >= 3 else None
        if not m or (int(m.group(1)), int(m.group(2))) < (1, 1):
            problems.append(f"version {first[2:3]}")
        if "host" not in hdr:
            problems.append("no Host")
        if "websocket" not in hdr.get("upgrade", "").lower():
            problems.append("no Upgrade: websocket")
        if "upgrade" not in hdr.get("connection", "").lower():
            problems.append("no Connection: Upgrade")
        if hdr.get("sec-websocket-version") != "13":
            problems.append(f"Sec-WebSocket-Version {hdr.get('sec-websocket-version')!r}")
        try:
            if len(base64.b64decode(hdr.get("sec-websocket-key", ""), validate=True)) != 16:
                problems.append("a Sec-WebSocket-Key that is not 16 bytes")
        except ValueError:
            problems.append("a Sec-WebSocket-Key that is not base64")
        out("request", not problems, "; ".join(problems) if problems else f"{first[0]} {first[1]} {first[2]}")
        out("subprotocol-offered", args.subprotocol in offered, f"offered {offered}")
        out("offered-list", None, ", ".join(offered) or "none")
        ident = urllib.parse.unquote(first[1].split("?")[0].rstrip("/").rsplit("/", 1)[-1]) if len(first) > 1 else ""
        out("identity-in-path", ident == args.identity if args.identity else None, f"path {first[1] if len(first) > 1 else ''}")
    key = hdr.get("sec-websocket-key", "")
    accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
    r = args.respond
    proto = {"other-subprotocol": "ocpp-interop.unknown", "no-subprotocol": None}.get(r, args.subprotocol)
    if r == "status-200":
        resp = ["HTTP/1.1 200 OK", "Content-Length: 0"]
    elif r == "status-302":
        resp = ["HTTP/1.1 302 Found", "Location: http://ocpp-interop.invalid/ocpp", "Content-Length: 0"]
    else:
        resp = ["HTTP/1.1 101 Switching Protocols", "Connection: Upgrade"]
        if r != "no-upgrade":
            resp.append("Upgrade: websocket")
        resp.append("Sec-WebSocket-Accept: " + (base64.b64encode(os.urandom(20)).decode() if r == "wrong-accept" else accept))
        if proto:
            resp.append(f"Sec-WebSocket-Protocol: {proto}")
    try:
        sock.sendall(("\r\n".join(resp) + "\r\n\r\n").encode())
        if resp[0].startswith("HTTP/1.1 101"):
            conn = Conn(sock, client=False, rest=rest)
            end = time.monotonic() + args.hold
            while time.monotonic() < end:
                try:
                    kind, data = conn.recv(end)
                except (TimeoutError, Closed, OSError):
                    break
                if kind == "text":
                    msg = json.loads(data)
                    if msg[0] == 2:
                        ans = mini_answer(args.version, msg[2])
                        conn.send_text(json.dumps([3, msg[1], ans]) if ans is not None else
                                       json.dumps([4, msg[1], "NotImplemented", "ocpp-interop ws-probe", {}]))
        sock.close()
    except OSError:
        pass
    srv.close()
    return 0


# ---- framing: the close handshake and frames an endpoint must fail on ----

def raw_frame(fin=True, rsv=0, opcode=0x1, data=b"", mask=True):
    b0 = (0x80 if fin else 0) | (rsv << 4) | opcode
    n = len(data)
    m = 0x80 if mask else 0
    if n < 126:
        head = struct.pack("!BB", b0, m | n)
    elif n < 65536:
        head = struct.pack("!BBH", b0, m | 126, n)
    else:
        head = struct.pack("!BBQ", b0, m | 127, n)
    if mask:
        key = os.urandom(4)
        return head + key + bytes(c ^ key[i % 4] for i, c in enumerate(data))
    return head + data


def peer_reaction(conn, wait=5.0):
    """("close", code) for a close frame, ("closed", None) for a dropped
    connection, ("open", None) when nothing ended it within wait."""
    end = time.monotonic() + wait
    while True:
        try:
            fin, rsv1, opcode, data = conn.recv_frame(end)
        except TimeoutError:
            return "open", None
        except (Closed, OSError):
            return "closed", None
        if opcode == 0x8:
            return "close", (struct.unpack("!H", data[:2])[0] if len(data) >= 2 else None)


FRAMING_CASES = [
    # name, frame builder (mask=whether the sender is a client), expect
    ("close-echo", lambda m: raw_frame(opcode=0x8, data=struct.pack("!H", 1000) + b"bye", mask=m), "close"),
    ("close-reason-123", lambda m: raw_frame(opcode=0x8, data=struct.pack("!H", 1000) + b"r" * 123, mask=m), "close"),
    ("close-empty", lambda m: raw_frame(opcode=0x8, data=b"", mask=m), "close"),
    ("close-1001", lambda m: raw_frame(opcode=0x8, data=struct.pack("!H", 1001), mask=m), "close"),
    ("close-code-999", lambda m: raw_frame(opcode=0x8, data=struct.pack("!H", 999), mask=m), "record"),
    ("close-one-byte", lambda m: raw_frame(opcode=0x8, data=b"\x03", mask=m), "record"),
    ("wrong-masking", lambda m: raw_frame(data=b'[2,"otf-mask","Heartbeat",{}]', mask=not m), "fail"),
    ("rsv2-set", lambda m: raw_frame(rsv=0x2, data=b'[2,"otf-rsv","Heartbeat",{}]', mask=m), "fail"),
    ("rsv1-without-deflate", lambda m: raw_frame(rsv=0x4, data=b'[2,"otf-rsv1","Heartbeat",{}]', mask=m), "fail"),
    ("opcode-3", lambda m: raw_frame(opcode=0x3, data=b"x", mask=m), "fail"),
    ("opcode-11", lambda m: raw_frame(opcode=0xB, data=b"x", mask=m), "fail"),
    ("continuation-first", lambda m: raw_frame(opcode=0x0, data=b"x", mask=m), "record"),
    ("ping-126", lambda m: raw_frame(opcode=0x9, data=b"p" * 126, mask=m), "record"),
    ("ping-fragmented", lambda m: raw_frame(fin=False, opcode=0x9, data=b"p", mask=m), "record"),
    ("text-in-fragmented-text", lambda m: raw_frame(fin=False, data=b'[2,"otf-a",', mask=m) + raw_frame(data=b'"x"', mask=m), "record"),
    ("empty-text", lambda m: raw_frame(data=b"", mask=m), "record"),
]


def judge_framing(name, expect, reaction, code):
    got = {"close": f"answered with a close frame ({code})", "closed": "dropped the connection",
           "open": "kept the connection open"}[reaction]
    if expect == "close":
        out(name, reaction == "close", got + (" (RFC 6455 §5.5.1: a Close is answered with a Close)" if reaction != "close" else ""))
    elif expect == "fail":
        out(name, reaction in ("close", "closed"), got + (" (RFC 6455 §5.1/§5.2: the connection must be failed)" if reaction == "open" else ""))
    else:
        out(name, None, got)


def unavailable(name, expect, why):
    """A case that could not be run: a failure where the case is judged
    (close, fail), so that the battery cannot pass without running them."""
    out(name, False if expect in ("close", "fail") else None, why)


def framing_csms(args, connect):
    for name, build, expect in FRAMING_CASES:
        # A CSMS may hold the identity for a moment after the previous
        # case's connection ended without a close handshake.
        conn, err, until = None, None, time.monotonic() + 15
        while conn is None:
            try:
                conn = connect()
            except (TimeoutError, Closed, OSError) as e:
                err = e
                if time.monotonic() >= until:
                    break
                time.sleep(1)
        if conn is None:
            unavailable(name, expect, f"could not connect within 15 s: {err}")
            continue
        try:
            conn.sock.sendall(build(True))
            reaction, code = peer_reaction(conn)
        except OSError:
            reaction, code = "closed", None
        judge_framing(name, expect, reaction, code)
        try:
            conn.sock.close()
        except OSError:
            pass
        time.sleep(0.2)


def framing_station(args):
    """Accept the station's connections, one per case: after its first CALL,
    send the case's frame and judge how the station reacts."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.port))
    args.port = srv.getsockname()[1]  # --port 0: a free one
    srv.listen(4)
    srv.settimeout(args.accept_timeout)
    print(json.dumps({"event": "listening", "port": args.port}), flush=True)
    for i, (name, build, expect) in enumerate(FRAMING_CASES):
        try:
            sock, _ = srv.accept()
        except socket.timeout:
            # This case and the ones after it cannot run.
            for left, _, left_expect in FRAMING_CASES[i:]:
                unavailable(left, left_expect, "no connection from the station")
            break
        sock.settimeout(TIMEOUT)
        try:
            conn = ws_accept(sock, args.subprotocol)
            print(json.dumps({"event": "connected", "case": name}), flush=True)
            end = time.monotonic() + 15
            while True:
                kind, data = conn.recv(end)
                if kind == "text" and json.loads(data)[0] == 2:
                    break
            sock.sendall(build(False))
            reaction, code = peer_reaction(conn)
        except (TimeoutError, Closed, OSError, ValueError, IndexError, TypeError) as e:
            unavailable(name, expect, f"no CALL from the station ({type(e).__name__})")
            sock.close()
            continue
        judge_framing(name, expect, reaction, code)
        try:
            sock.close()
        except OSError:
            pass
    srv.close()
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="mode_of_probe", required=True)
    c = sub.add_parser("csms")
    c.add_argument("--url", required=True)
    c.add_argument("--subprotocol", required=True)
    c.add_argument("--boot", required=True)
    c.add_argument("--user")
    c.add_argument("--password")
    c.add_argument("--checks", default="ping,size,compression")
    c.add_argument("--large-messages", action="store_true")
    c.add_argument("--version", default="2.0.1")
    s = sub.add_parser("station")
    s.add_argument("--port", type=int, required=True)
    s.add_argument("--subprotocol", required=True)
    s.add_argument("--mode", required=True, choices=["ping", "ext-unoffered", "ext-unknown", "no-context-takeover", "ordering", "errors"])
    s.add_argument("--reconnect-wait", type=float, default=0,
                   help="errors: seconds to wait for the station's next connection after a close (client run --reconnect); 0: none")
    s.add_argument("--version", default="2.0.1")
    s.add_argument("--accept-timeout", type=float, default=60)
    s.add_argument("--large-messages", action="store_true")
    t = sub.add_parser("tls-csms")
    t.add_argument("--port", type=int, required=True)
    t.add_argument("--subprotocol", required=True)
    t.add_argument("--version", default="2.0.1")
    t.add_argument("--phase", action="append", required=True)
    t.add_argument("--hold", type=float, default=3)
    t.add_argument("--final-hold", type=float, default=30)
    t.add_argument("--phase-timeout", type=float, default=150)
    o = sub.add_parser("offline-csms")
    o.add_argument("--port", type=int, required=True)
    o.add_argument("--subprotocol", required=True)
    o.add_argument("--version", default="2.0.1")
    o.add_argument("--down", type=float, default=8)
    o.add_argument("--grace", type=float, default=8)
    o.add_argument("--total", type=float, default=240)
    n = sub.add_parser("offline-station")
    n.add_argument("--url", required=True)
    n.add_argument("--subprotocol", required=True)
    n.add_argument("--boot", required=True)
    n.add_argument("--user")
    n.add_argument("--password")
    n.add_argument("--down", type=float, default=6)
    n.add_argument("--grace", type=float, default=8)
    n.add_argument("--total", type=float, default=180)
    a = sub.add_parser("auth-csms")
    a.add_argument("--url", required=True)
    a.add_argument("--subprotocol", required=True)
    a.add_argument("--user", required=True)
    a.add_argument("--password", required=True)
    a.add_argument("--other-user", required=True)
    a.add_argument("--other-password", required=True)
    a.add_argument("--ca")
    b = sub.add_parser("auth-station")
    b.add_argument("--port", type=int, required=True)
    b.add_argument("--subprotocol", required=True)
    b.add_argument("--version", default="2.0.1")
    b.add_argument("--password")
    b.add_argument("--respond", choices=["101", "401"], default="101")
    b.add_argument("--connections", type=int, default=1)
    b.add_argument("--accept-timeout", type=float, default=60)
    b.add_argument("--hold", type=float, default=3)
    b.add_argument("--tls-dir")
    h = sub.add_parser("handshake-csms")
    h.add_argument("--url", required=True)
    h.add_argument("--subprotocol", required=True)
    h.add_argument("--user")
    h.add_argument("--password")
    h.add_argument("--ca")
    k = sub.add_parser("handshake-station")
    k.add_argument("--port", type=int, required=True)
    k.add_argument("--subprotocol", required=True)
    k.add_argument("--version", default="2.0.1")
    k.add_argument("--identity")
    k.add_argument("--respond", default="ok", choices=["ok", "wrong-accept", "no-upgrade", "other-subprotocol",
                                                       "no-subprotocol", "status-200", "status-302"])
    k.add_argument("--accept-timeout", type=float, default=20)
    k.add_argument("--hold", type=float, default=3)
    f = sub.add_parser("framing-station")
    f.add_argument("--port", type=int, required=True)
    f.add_argument("--subprotocol", required=True)
    f.add_argument("--accept-timeout", type=float, default=30)
    args = ap.parse_args()
    try:
        if args.mode_of_probe == "framing-station":
            return framing_station(args)
        if args.mode_of_probe == "handshake-csms":
            return handshake_csms(args)
        if args.mode_of_probe == "handshake-station":
            return handshake_station(args)
        if args.mode_of_probe == "auth-csms":
            return auth_csms(args)
        if args.mode_of_probe == "auth-station":
            return auth_station(args)
        if args.mode_of_probe == "offline-csms":
            return offline_csms(args)
        if args.mode_of_probe == "offline-station":
            return offline_station(args)
        if args.mode_of_probe == "tls-csms":
            return tls_csms(args)
        return csms(args) if args.mode_of_probe == "csms" else station(args)
    except OSError as e:
        print(f"ws-probe: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
