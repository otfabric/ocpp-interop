# Capabilities

`ocpp-interop print-capabilities` prints one JSON line, which validates
against [schemas/capabilities.schema.json](../schemas/capabilities.schema.json).
A consumer reads it to decide which scenarios to run against an image, and
reports the rest as `SKIP_UNSUPPORTED`.

## Rules

1. A capability is `true`, or an action is listed, only when the self-tests
   of this repository exercise it (REQUIREMENTS.md R4.2). An upstream's
   documentation alone is not enough.
2. Capabilities are declared per OCPP version and per role. Support for a
   feature in 1.6 says nothing about 2.0.1.
3. `sends` lists the actions the adapter can send in that role, and
   `handles` the actions it answers. An action missing from these lists is
   unsupported.
4. `notes` explains limitations in plain words, with a link to evidence
   where there is one.

## Declared now

`mobilityhouse`, `chargetime` and `lorenzodonini` declare OCPP 1.6 and
2.0.1 in both roles, `mobilityhouse` also OCPP 2.1, `everest` OCPP 1.6,
2.0.1 and 2.1 as a station only, `citrineos` the same three as a CSMS only,
and `cbsigma`, `ocppkit` and `seanlee` all three in both roles, exactly what
[scripts/smoke.sh](../scripts/smoke.sh) and
[scripts/interop.sh](../scripts/interop.sh) exercise. Each role sends every
action of the version that the specification gives to it (the direction
tables of [scripts/validate-fixtures.py](../scripts/validate-fixtures.py):
OCPP 1.6 with the Security Whitepaper messages, 2.0.1 Part 2, 2.1 Edition 2
Part 2), and handles every action the other role sends. The baseline
fixtures have a sample and an answer for each, so the self-tests send every
declared action and check its answer.

| Declared actions | OCPP 1.6 (39) | OCPP 2.0.1 (64) | OCPP 2.1 (91) |
|---|---|---|---|
| Station sends | 14, all seven stations | 25, all seven stations | 37, cbsigma and ocppkit; 36, seanlee; 35, mobilityhouse and everest |
| Station handles | 26, all seven stations | 40, all seven stations | 55, mobilityhouse, cbsigma, ocppkit and seanlee; 54, everest |
| CSMS sends | 26, all six CSMSs but citrineos | 40, all six CSMSs but citrineos | 55, mobilityhouse, cbsigma, ocppkit and seanlee |
| CSMS handles | 14, all six CSMSs but citrineos | 25, all six CSMSs but citrineos | 37, cbsigma and ocppkit; 36, mobilityhouse and seanlee |

The 2.1 station lists differ: mobilityhouse does not send BatterySwap
(below), everest does not send GetCertificateChainStatus nor answer
NotifyWebPaymentStarted (libocpp's message queue does not know them,
[adapters/everest/README.md](../adapters/everest/README.md)); neither
sends NotifyPeriodicEventStream (a SEND). cbsigma and ocppkit send every
station action of 2.1, the SEND NotifyPeriodicEventStream included (the
feature `send`), and their CSMSs receive it. seanlee
sends every station action of 2.1 but the SEND (its CSMS receives one)
([adapters/seanlee/README.md](../adapters/seanlee/README.md)); since
seanlee0923/ocpp v0.7.0 its `v16` package has the Security Whitepaper
messages too. citrineos is
counted apart (below).

DataTransfer goes both ways and is counted in each direction. The pinned
releases of Java-OCA-OCPP (v2.0) and ocpp-go (v0.19.0) have a request and a
response type for every 1.6 and 2.0.1 action; ocpp 2.2.0 has one for every
action of the three versions except NotifyPeriodicEventStream.

Not declared by mobilityhouse, in OCPP 2.1 (the station's 37 actions less
these two):

- BatterySwap, by the station: ocpp 2.2.0 cannot send it (it writes the
  battery fields `soC` and `soH` as `SoC` and `soh`). The CSMS handles it
  (since v0.4.1): the everest station sends it.
- NotifyPeriodicEventStream: a SEND
  ([CONTAINER_CONTRACT.md](CONTAINER_CONTRACT.md#ocpp-21-send-and-callresulterror)),
  neither sent nor handled: the ocpp package has no SEND (`send` false).

A declared action can still fail with a particular peer, or with any peer,
because of an upstream defect; those are in
[tests/known-bugs.tsv](../tests/known-bugs.tsv) and
[COMPATIBILITY.md](COMPATIBILITY.md) (for example GetCompositeSchedule with
ocpp-go 2.0.1, whose response type does not have the OCA structure).

Before the baseline fixtures covered every action (contract 0.4, v0.2.0),
the adapters declared 11, 19, 20 and 10 actions in 1.6 (station sends,
station handles, CSMS sends, CSMS handles), 13, 14, 15 and 12 in 2.0.1, and
18, 23, 24 and 17 in 2.1.

`citrineos` (CitrineOS) is a CSMS only, for 1.6, 2.0.1 and 2.1: its
`client` is `supported: false` with empty lists. CitrineOS is an
application that answers every CALL itself, so its lists are what the
self-tests found, not the whole of each direction: the CSMS sends 17
actions in 1.6, 37 in 2.0.1 and 38 in 2.1 (those its REST message API has
an endpoint for, whose baseline sample it sends), and handles 8 in 1.6 and
17 in 2.0.1 and 2.1 (those whose answer is the fixture's).
[adapters/citrineos/README.md](../adapters/citrineos/README.md) says why each
other action is left out.

`everest` (EVerest libocpp) is a station only: it declares `client` for
1.6, 2.0.1 and 2.1 with the station lists above (in 2.1 less
GetCertificateChainStatus and NotifyWebPaymentStarted); its `server` is
`supported: false` with empty lists. It sends BatterySwap (libocpp writes
the battery fields `soC` and `soH` as the schema names them), which the
mobilityhouse CSMS answers. Up to v0.4.0 it declared only 11 and 19, 13
and 14, 18 and 23 actions (sends and handles in 1.6, 2.0.1, 2.1).

The features differ per adapter; they are the same in every version it
declares, except `compression` for chargetime:

| | mobilityhouse | chargetime | lorenzodonini | everest | citrineos | cbsigma | ocppkit | seanlee |
|---|---|---|---|---|---|---|---|---|
| `securityProfiles` | 0, 1, 2, 3 | 0, 1, 2, 3 | 0, 1, 2, 3 | 0, 1, 2, 3 | 0, 1, 2, 3 | 0, 1, 2, 3 | 0, 1, 2, 3; the station 1, 2, 3 (`client.securityProfiles`) | 0, 1, 2, 3 |
| `compression` | true (1.6, 2.0.1, 2.1) | 2.0.1: true, with known upstream defects in both roles; 1.6: false | false: the CSMS cannot accept it | false: libocpp cannot offer it | true: the CSMS accepts it (no station role) | false: the station cannot offer it | true | false: the station cannot offer it (the CSMS accepts it in 2.x) |
| `fixtureCallErrors` | true | false | true | true | false | true | true | true |
| `fixtureAnswers` | (not declared: true) | (true) | (true) | (true) | false | (true) | (true) | (true) |
| `messageIds` | true | false | true | true | true | true | false | false |
| `send`, `callResultError` | false | false | false | false | false | true in 2.1 | true in 2.1 | false |
| `localController` (contract 0.8) | — | — | — | — | — | — | 2.0.1 and 2.1, profiles 0 to 3 | — |
| `server.duplicateIdentity` (contract 0.9) | allow-both, newest (the adapter's own server loop) | allow-both, newest (sessions by UUID; the adapter maps an identity to its newest) | reject-new (ocpp-go closes the new connection with 1008) | — (no server role) | reject-new (CitrineOS refuses with 401 while it holds the identity) | replace | replace | reject-new (HTTP 409) |
| `client.reconnect` (contract 0.9) | true (websockets' own reconnection) | — (Java-OCA-OCPP does not reconnect) | true (ocpp-go's ws client) | true (libocpp; the adapter sets RetryBackOff 10 s + up to 5 s) | — (no station role) | true (chargepoint.Client.Run; the adapter enables its 10 s ping) | true (ocpp-kit; the adapter sets its back-off to 10 s + up to 5 s) | true (the upstream's ReconnectPolicy defaults) |
| `largeMessages` (contract 0.9) | (true: max_size 1 MiB) | (true) | (true: no read limit) | (true: 4 MiB) | (true: ws default) | (true: 1 MiB) | (true: 1 MiB) | (true: 1 MiB) |

Each adapter explains its limitations in `notes`, per version. Known
upstream defects that the self-tests show are in
[tests/known-bugs.tsv](../tests/known-bugs.tsv) and
[COMPATIBILITY.md](COMPATIBILITY.md); a declared action or feature can
still fail against a particular peer because of one (for example,
compression with the chargetime 2.0.1 CSMS or station).

## Example

```json
{
  "schemaVersion": "1.0",
  "adapter": "mobilityhouse",
  "adapterVersion": "v0.1.0",
  "contractVersion": "0.5",
  "upstream": {
    "name": "The Mobility House ocpp",
    "repository": "https://github.com/mobilityhouse/ocpp",
    "version": "2.1.0",
    "revision": "91f4f89140a2198dc5a300cfea88d947ac91ae28",
    "license": "MIT",
    "language": "Python",
    "independentEngine": true
  },
  "versions": {
    "1.6": {
      "client": {"supported": true, "sends": ["BootNotification", "Heartbeat"], "handles": ["Reset"]},
      "server": {"supported": true, "sends": ["Reset"], "handles": ["BootNotification", "Heartbeat"]},
      "features": {"securityProfiles": [0, 1, 2, 3], "compression": true, "send": false, "callResultError": false,
                   "fixtureCallErrors": true, "messageIds": true},
      "notes": ["..."]
    }
  }
}
```

(Shortened: `docker run --rm <image> print-capabilities` prints the full
document.) `upstream.revision` is the commit of the upstream release; for a
package installed from a registry (PyPI, Maven Central) it is the commit of
the release's git tag, which the build records but cannot verify from the
artifact. `upstream.independentEngine` is `false` for OT Fabric's own stack
(`otfabric`, built from `own/`): results with it do not count as an
independent implementation, and `scripts/interop.sh` then runs only the
pairings with it.

## Feature keys

| Key | Meaning |
|---|---|
| `securityProfiles` | Profiles exercised: 0 (none), 1 (Basic over `ws://`), 2 (TLS + Basic), 3 (mutual TLS); see [Transport security](CONTAINER_CONTRACT.md#transport-security). In both roles, unless a role lists its own (`client.securityProfiles`, `server.securityProfiles`, contract 0.7): then this is every profile of either role |
| `compression` | `permessage-deflate`: the station offers it with `--compression` and the CSMS accepts it, and it is used; both roles ([Compression](CONTAINER_CONTRACT.md#compression)) |
| `send` | OCPP 2.1 SEND frames (message type 6) sent and received ([CONTAINER_CONTRACT.md](CONTAINER_CONTRACT.md#ocpp-21-send-and-callresulterror)): `client <Action>` and `call` send a SEND action as a SEND, the receiver reports it and never answers. With it, the SEND actions are in `sends` and, for the receiving role, in `handles`. `true` in 2.1 for `cbsigma`, `ocppkit` and the own image (`otfabric`); the other references know the message types 2 to 4 only, or have no 2.1 |
| `callResultError` | OCPP 2.1 CALLRESULTERROR frames (message type 5) sent and received: an invalid CALLRESULT is answered with one, and one received is reported. With it, a fixture's `invalidAnswers` are sent as they are. `true` in 2.1 for `cbsigma`, `ocppkit` and `otfabric` |
| `fixtureCallErrors` | The adapter answers with the CALLERROR a fixture's `callError` answer names. Without it, such a fixture exits 5 |
| `fixtureAnswers` | Every answer is the fixture's, and an action the fixture does not answer is answered with `NotImplemented`. Not declared means `true`. `false` (citrineos): the upstream is an application that answers by itself; `handles` then lists only the actions whose answer the self-tests found equal to the fixture's, and the `NotImplemented` test against it is `SKIP_UNSUPPORTED` |
| `messageIds` | Result documents and the `call-sent` and `call-result` events carry the message id of the CALL the upstream sent |
| `largeMessages` | Contract 0.9: a message of at least 128 KiB is received in both roles. Not declared means `true`; `false` names the upstream limit in `notes` and the test then sends nothing over 63 KiB |

Role keys of contract 0.9 ([Identities, reconnection and message
sizes](CONTAINER_CONTRACT.md#identities-reconnection-and-message-sizes)):
`server.duplicateIdentity` (`replace`, `reject-new` or `allow-both`, with
`server.duplicateRouting` `newest` or `oldest` for the last) is the
upstream's documented policy for a second connection under an identity
that has an open one, with the evidence in `notes`; `client.reconnect`
`true` when `client run --reconnect` re-dials with the upstream's own
reconnection. Absent: not tested.

Not a feature key but an object of the version, beside `client` and
`server`: `localController` (contract 0.8), `{"supported": true,
"securityProfiles": [...]}` for an adapter with the `local-controller`
command in that version ([CONTAINER_CONTRACT.md](CONTAINER_CONTRACT.md#local-controller)).

Further boolean keys may be added in a minor version of the contract.
