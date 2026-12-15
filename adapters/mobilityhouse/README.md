# mobilityhouse adapter

OCPP 1.6J, 2.0.1 and 2.1 reference CSMS and station built on
[The Mobility House ocpp](https://github.com/mobilityhouse/ocpp), behind the
[container contract](../../docs/CONTAINER_CONTRACT.md).

| | |
|---|---|
| Upstream | The Mobility House ocpp (Python), its own protocol engine |
| Version | 2.2.0, released 2026-11-28 (git tag `2.2.0`, commit `b141ce5e6ab8cac949f2304238d29805ed110e87`) |
| Artifact | `ocpp-2.2.0-py3-none-any.whl` from PyPI, `sha256:af7c0c0cb9f47abd1e343a92c44daa11a307f169de368cd3ec613c33968f1997`. Its `ocpp/` tree is identical to the git tag |
| Transport | [websockets](https://github.com/python-websockets/websockets) 17.2: the ocpp package has none of its own; its documentation and examples use websockets |
| Other dependencies | jsonschema 4.26.0 (the upstream's only dependency) with attrs, jsonschema-specifications, referencing and rpds-py |
| Licences | ocpp MIT; websockets BSD-3-Clause; jsonschema and its dependencies MIT; Python PSF-2.0. The OCA JSON schemas inside the ocpp package are CC BY-ND 4.0 and are used unmodified |
| Base image | `python:3.14.8-slim-trixie`, pinned by digest in the [Dockerfile](Dockerfile) |
| OCPP | 1.6J, 2.0.1 and 2.1, both roles, security profiles 0 to 3, compression |

The adapter code is MIT. `/licenses` in the image holds the licence of every
installed package, of Python and of this repository, and
THIRD_PARTY_NOTICES.md.

## Build

[requirements.txt](requirements.txt) pins every package by version and by
the sha256 of its wheels, and the build installs it with `--require-hashes`.
`UPSTREAM_VERSION` must equal the ocpp pin for a release build. A candidate
build (`make candidate-mobilityhouse CANDIDATE_VERSION=x.y.z
CANDIDATE_SHA=<commit of its tag>`) installs that ocpp release and its
dependencies from PyPI without hashes, keeps websockets at the pin, and
fails if the installed version is not the requested one. `UPSTREAM_SHA` is
recorded as `upstream.revision`; PyPI cannot prove it.

`OCPP_INTEROP_LOG_LEVEL=DEBUG` shows the upstream's frame log on stderr
(INFO up to ocpp 2.1.0; DEBUG since 2.2.0).

## How the upstream is used

`ocpp.v16.ChargePoint` (`ocpp.v201.ChargePoint` for 2.0.1, `ocpp.v21.ChargePoint`
for 2.1) is one class for
both ends of a connection. The adapter
([ocpp_interop/endpoint.py](ocpp_interop/endpoint.py)) subclasses it only
to:

- register a handler for every action the fixture answers, in the upstream's
  route map (what its `@on()` decorator builds). The handler builds the
  answer as the upstream's `call_result` dataclass of the version, with the
  upstream's `camel_to_snake_case`; a `callError` answer raises the
  upstream's `OCPPError` subclass of that code (a fixture with a code that
  has none exits 5). Schema validation of the request and of the answer,
  serialisation, and the CALLERRORs for unknown actions (`NotImplemented`,
  `NotSupported`) or invalid payloads are the upstream's;
- observe the frames the upstream sends (`_send`) and receives
  (`route_message`), for the events;
- keep the raw response of a CALL (`_get_specific_response`), so that a
  CALLERROR can be told apart from a response the upstream rejects.

Sending: the payload becomes the upstream's `call` dataclass of the version
(keys converted with the upstream's `camel_to_snake_case`, then matched to
the dataclass's own field names: ocpp 2.2.0 names one 2.1 field
`iso_15118_schema_version`, which `camel_to_snake_case` writes
`iso15118_schema_version`) and goes
out with `ChargePoint.call(..., suppress=False)`, which validates
it against the OCA schema first (`invalid-request` when that fails). The
response is the upstream's `call_result` dataclass, written back with the
upstream's own serialisation. Message ids are the upstream's (UUID 4),
passed explicitly so that they can be reported.

Server: `websockets.asyncio.server.serve` with the subprotocol of the
version; `process_request` refuses unknown identities (404) and, with
profile 1, wrong Basic credentials (401). websockets itself refuses a
handshake without the subprotocol (400). Client:
`websockets.asyncio.client.connect`.

## Transport security and compression

Security profiles 2 and 3: `serve` and `connect` take an `ssl.SSLContext`
([ocpp_interop/tls.py](ocpp_interop/tls.py)), TLS 1.2 or later. The server's
context holds `server.crt` and `server.key`, and with profile 3 requires a
client certificate that verifies against `ca.crt` (`CERT_REQUIRED`);
`process_request` then compares the certificate's subject CommonName with
the identity (401 when it differs). The station's context is
`ssl.create_default_context` with `ca.crt` as its only trust anchor, so
Python checks the server's host name, and holds `client.crt` and
`client.key` with profile 3. A client certificate that does not verify fails
in the TLS handshake, before websockets sees a request: no
`connection-rejected` event.

Compression: websockets' permessage-deflate (`compression="deflate"`). The
server accepts it whenever a station offers it, in every OCPP version; the
station offers it only with `--compression` (`compression=None` otherwise).
`connection-opened` reports whether it was negotiated
(`connection.protocol.extensions`), at both ends.

## Identities, duplicates, reconnection and message sizes

Contract 0.9.

- **Identities.** The station percent-encodes the identity in the URL where
  RFC 3986 needs it (`|` becomes `%7C`; the other characters a path segment
  allows, `+` included, stay as they are); the server decodes the last path
  segment (`urllib.parse.unquote`).
- **Duplicate identities** (`server.duplicateIdentity` `allow-both`,
  `duplicateRouting` `newest`). The ocpp package keeps no registry of
  connections; the CSMS is the adapter's own loop around the upstream
  `ChargePoint`, as the upstream's examples have it
  ([ocpp_interop/server.py](ocpp_interop/server.py), `run.handler`). A
  second connection under an identity gets a `ChargePoint` of its own; the
  first stays open, and both answer. `call` sends on the newest open
  connection of the identity. Each identity keeps a list of its open
  connections, and a connection's cleanup removes only its own entry, so the
  close of an older connection never takes the newer one off, and when the
  newest closes `call` goes to the one before it (up to v0.10.0 one entry
  per identity: the older connection, still open, could no longer be sent to).
  A connection with a wrong password is refused in `process_request`, before
  it has an entry.
- **Reconnection** (`client.reconnect`). `client run --reconnect` re-dials
  with websockets' own reconnection, `async for connection in connect(...)`
  (websockets 17.2): the first attempt after a lost connection is immediate;
  after a failed attempt websockets waits a random 0 to 5 s, then 3.1 s,
  growing by a factor of 1.618 up to 90 s (`websockets.client.backoff`:
  3.1, 5.0, 8.1, 13.1, 21.3, 34.5, 55.8, 90 s), and each attempt is bounded
  by `--connect-timeout-ms`. It retries network errors, timeouts and HTTP
  500, 502, 503 and 504 (`websockets.client.process_exception`); any other
  refusal, for example HTTP 401 from a CSMS that still holds the old
  connection, ends the run with `connection-failed` and exit 3. websockets'
  keepalive (a ping every 20 s, 20 s for the pong) finds a connection that
  was lost without a close. Each connection reports `connection-opened` and
  `connection-closed`; `call` sends on the connection of the moment
  (`not-connected` between connections). Without `--reconnect` nothing
  changes: a lost connection ends the run with exit 1.
- **Message sizes** (`features.largeMessages`). websockets' `max_size`,
  1 MiB, at both ends: passed explicitly, and websockets' default too.

## Actions

`ocpp.v16`, `ocpp.v201` and `ocpp.v21` have a request and a response
dataclass for every action of their version (39, 64 and 90 of 91: not
NotifyPeriodicEventStream), and the upstream routes any action to a
handler. The adapter therefore declares every action in the direction the
specification gives it, both roles, all three versions, except in 2.1
NotifyPeriodicEventStream (a SEND, below), and BatterySwap, which the
station does not send (below) but the CSMS handles. The baseline fixtures
have a sample and an answer for each.

## OCPP 2.1

`ocpp.v21` (since ocpp 2.1.0) has a request and a response type for every
OCPP 2.1 action except NotifyPeriodicEventStream, and validates against the
OCA 2.1 schemas it bundles (identical to those of OCPP 2.1 Edition 2). Its
engine knows the OCPP-J message types CALL, CALLRESULT and CALLERROR only
([`ocpp.messages.MessageType`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/messages.py#L73-L83)):

- it cannot send a SEND, so NotifyPeriodicEventStream is unsupported (exit 5);
- a received SEND (6) or CALLRESULTERROR (5) does not unpack
  ([`unpack`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/messages.py#L86-L125)):
  the upstream logs and drops it, and the adapter reports a `protocol-error`;
- it never sends a CALLRESULTERROR.

The features `send` and `callResultError` are therefore `false`.

## Known upstream defects

- `ocpp.v16.call.SecurityEventNotification` declares `tech_info` without a
  default, so a SecurityEventNotification without the optional `techInfo`
  cannot be built. Recorded in
  [tests/known-bugs.tsv](../../tests/known-bugs.tsv); the station sends it
  fine with `techInfo`.
- OCPP 2.1: a CALL whose action has no handler is answered with
  NotImplemented only if the action is also an OCPP 2.0.1 action:
  [`_raise_key_error`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/charge_point.py#L274-L306)
  checks a 2.1 action against `ocpp.v201.enums.Action`, so an unhandled
  2.1-only action (BatterySwap, the DER messages and the like) gets
  NotSupported, the answer the upstream gives in 1.6 and 2.0.1 to an
  action that is not part of the version, where the container contract
  wants NotImplemented. Up to 2.1.0 it gave no answer at all for 2.1 (fixed by ae716a1,
  #744, in 2.2.0). The self-tests leave LogStatusNotification and
  ClearChargingProfile unanswered, which are 2.0.1 actions too, so no
  self-test runs into it, and it is not in known-bugs.tsv.
- OCPP 2.1: BatterySwap cannot be sent.
  [`snake_to_camel_case`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/charge_point.py#L159-L170)
  writes the fields `soc` and `soh` of
  [`BatteryDataType`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/v21/datatypes.py#L129-L133)
  as `SoC` and `soh`, where the schema wants `soC` and `soH`, and the
  upstream's own validation refuses the request (`invalid-request`). The
  baseline sample is right: it has `soC` and `soH`, as the OCA 2.1 schema
  (`urn:OCPP:Cp:2:2025:1:BatterySwapRequest`) that the upstream bundles,
  identical to the OCA's, names them. The adapter reads it with the
  upstream's `camel_to_snake_case` (`soC` becomes `soc`, `soH` `soh`, the
  dataclass's names), and `ChargePoint.call` writes it with
  `snake_to_camel_case`
  ([L534](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/charge_point.py#L534))
  and validates the result
  ([L549](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/charge_point.py#L549)):
  "Additional properties are not allowed ('SoC', 'soh' were unexpected)".
  Still so in 2.2.0. The station therefore does not declare BatterySwap. The CSMS
  answers one: the everest station sends it in the self-tests (since
  v0.4.1; before, no adapter declared sending it, so the CSMS did not
  declare handling it).
- OCPP 2.1: more field names that `snake_to_camel_case` does not write as
  the OCA schema spells them, so a payload with one of them fails the
  upstream's own validation, whichever end builds it: the per-phase fields
  `limit_L2`, `setpoint_L3` and the like of `ChargingSchedulePeriodType`,
  `ChargingScheduleUpdateType` (UpdateDynamicSchedule,
  PullDynamicScheduleUpdate), `V2XChargingParametersType` and
  `DERChargingParametersType` (written `limitL2`), `fixedPF...`
  (`fixedPf...`) of the DER control messages, `prioritizedEMAIDs`
  (`prioritizedEmaids`) of Get15118EVCertificate, `taxRuleID`, `soC` of
  `LimitAtSoCType`, and others
  ([`snake_to_camel_case`](https://github.com/mobilityhouse/ocpp/blob/b141ce5e6ab8cac949f2304238d29805ed110e87/ocpp/charge_point.py#L147-L184)).
  The baseline's 2.1 samples and answers use none of these optional fields,
  so no self-test runs into them, and they are not in known-bugs.tsv.
  `receiptUrl` of NotifySettlement, written `receiptURL` up to 2.1.0, is
  right since 2.2.0 (#780).
