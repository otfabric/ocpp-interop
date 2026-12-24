# seanlee adapter

OCPP 1.6J, 2.0.1 and 2.1 reference CSMS and station built on
[seanlee0923/ocpp](https://github.com/seanlee0923/ocpp), behind the
[container contract](../../docs/CONTAINER_CONTRACT.md).

| | |
|---|---|
| Upstream | seanlee0923/ocpp (Go): its own OCPP-J framing (package `protocol`), message types and validation code generated from the OCA JSON schemas (`v16`, `v201`, `v21`), the CSMS (`csms`) and the station (`station`) |
| Version | v0.11.1, released 2026-12-19 (git tag `v0.11.1`, commit `4157743d56d3d74167b27a09b8fd84b647f553da`), the Go module `github.com/seanlee0923/ocpp@v0.11.1` |
| Independence | Its own engine; the message types are generated from the OCA schemas by its own generator ([seanlee0923/ocpp-schema-gen](https://github.com/seanlee0923/ocpp-schema-gen)). No code of another reference here |
| Transport | [gorilla/websocket](https://github.com/gorilla/websocket) 1.5.3 |
| Other modules in the binary | google/uuid 1.6.0 (message ids). These are the versions seanlee0923/ocpp's go.mod requires |
| Licences | seanlee0923/ocpp MIT; gorilla/websocket BSD-2-Clause; google/uuid and the Go standard library BSD-3-Clause |
| Base images | `golang:1.27.2-trixie` (build), `debian:trixie-slim` (runtime), pinned by digest in the [Dockerfile](Dockerfile) |
| OCPP | 1.6J (with the Security Whitepaper messages), 2.0.1 and 2.1, both roles, security profiles 0 to 3. The CSMS accepts compression in 2.x, the station cannot offer it; no SEND from either role (see below) |

The adapter code is MIT. `/licenses` in the image holds the licence files of
every module in the binary (listed in `/licenses/BUNDLED-MODULES.txt`), Go's
licence, this repository's licence and THIRD_PARTY_NOTICES.md. The OCA JSON
schemas are not in the binary: seanlee0923/ocpp ships the Go types and
validation code generated from them.

## Build

[go.mod](go.mod) pins seanlee0923/ocpp and, at the versions its go.mod
requires, every other module; [go.sum](go.sum) holds their checksums. A
release build runs `go mod download` and `go mod verify` and checks that the
commit the Go module proxy records for the version (`Origin.Hash`) is
`UPSTREAM_SHA`. It then regenerates [actions_gen.go](actions_gen.go)
(`go run ./gen`) and, at the pin, fails if the committed file differs; then
`gofmt`, `go vet` and `go build` with `CGO_ENABLED=0`. A candidate build
(`make candidate-seanlee CANDIDATE_VERSION=... CANDIDATE_SHA=...`) moves
the module to that version and builds with a fresh actions_gen.go.

```bash
docker build -f adapters/seanlee/Dockerfile -t ghcr.io/otfabric/ocpp-interop-seanlee:dev .
docker run --rm -p 127.0.0.1:9000:9000 ghcr.io/otfabric/ocpp-interop-seanlee:dev server --version 2.1
```

## How seanlee0923/ocpp is used

- **Typed calls and handlers**: the library's `csms.Call`, `station.Call`,
  `csms.Handle`, `csms.HandleSend` and `station.Handle` are generic over its
  generated payload types. The fixtures and the contract are JSON, so
  [actions_gen.go](actions_gen.go), written by [gen](gen/main.go) from the
  library's `v16`, `v201` and `v21` packages, instantiates them for every
  action it has types for (39, 64 and 91), and [ops.go](ops.go) turns a JSON
  request into the action's request type and the confirmation back into
  JSON. Every request and answer goes through those types and the generated
  validation; a JSON request is checked and decoded with
  `protocol.DecodePayload`, as the library's handlers do. The request a
  result document and `call-sent` report is the one `csms.Call` and
  `station.Call` send, `json.Marshal` of the decoded request: a member the
  type omits (a null `data`) is not in it.
- **`server`**: `csms.Server` (an `http.Handler`) for the one version of
  `--version`, served by the adapter's `http.Server` (TLS for profiles 2 and
  3). `csms.SecurityConfig` has the profile and an `Authenticator` that
  admits the stations of the fixture: an identity it does not list is
  refused, profiles 1 and 2 compare the Basic password (the library checks
  that the user name is the identity), profile 3 compares the CommonName of
  the verified client certificate with the identity. A router middleware
  gives the handlers the session's identity. `OnConnect` and `OnDisconnect`
  give `connection-opened` and `-closed`; the adapter writes
  `connection-rejected` for a refused handshake from the HTTP status.
- **`client`**: `station.Station` with one connection attempt (no
  `ReconnectPolicy`), `BasicCredentials` for profiles 1 and 2 and a
  `tls.Config` for 2 and 3. `call` and `client <Action>` use `station.Call`.
  `Station.Stop` sends the close frame 1000 "station stopped", which `client
  run` reports in `connection-closed` when it ends the connection itself.
- **Answers**: a typed handler for every action the role receives answers
  from the fixture, a `callError` answer as a `csms.CallError` or
  `station.CallError` with the fixture's code. `NotImplemented` for an
  action without an answer. An action the role does not receive has no
  handler: the library answers it `NotImplemented`.
- **Events** come from the handlers and the calls the adapter makes. The
  library gives the message id of a CALL neither to its handler nor to the
  caller: `messageIds` is `false` and `messageId` is `null`.

## Identities, reconnection and message sizes (contract 0.9)

- **Duplicate identities: `reject-new`.** `csms.Server.reserveIdentity`
  ([csms/server.go](https://github.com/seanlee0923/ocpp/blob/4157743d56d3d74167b27a09b8fd84b647f553da/csms/server.go#L624-L686))
  refuses a connection under an identity that has one open with HTTP 409
  when `csms.Config.OnDuplicateSession` is not set (`RejectNewSession`),
  and the adapter does not set it. Authentication runs before, so a wrong
  password gets 401. The adapter writes no `connection-rejected` for a 409:
  no reason of the contract names it.
- **Reconnect.** `client run --reconnect` sets
  `station.Config.ReconnectPolicy` to `&station.ReconnectPolicy{}`, whose
  defaults
  ([station/station.go](https://github.com/seanlee0923/ocpp/blob/4157743d56d3d74167b27a09b8fd84b647f553da/station/station.go#L111-L174))
  wait 1 s plus 0 to 1 s before a re-dial, doubling per further failed
  attempt up to 60 s. Each connection reports `connection-opened` and
  `connection-closed`, and each failed re-dial (`OnConnectError`)
  `connection-failed`; `call` uses the current one. Without the flag the
  policy stays nil and `Run` returns when the connection drops.
- **Large messages.** `csms.Config.ReadLimit` and `station.Config.ReadLimit`
  default to 1 MiB, in both roles.

## What it cannot do

- **Compression**: since v0.11.0 the CSMS accepts permessage-deflate in
  OCPP 2.0.1 and 2.1 (not in 1.6) when a station offers it. The station
  cannot offer it: `client --compression` exits 5, and `compression`, which
  needs both roles, is `false`. The library does not say what it
  negotiated: the server's `connection-opened` has `compression` `null` when
  a 2.x station offered it.
- **SEND**: the CSMS takes the OCPP 2.1 SEND NotifyPeriodicEventStream
  (`csms.HandleSend`), but neither role can send one, and the station
  ignores one it receives. `send` is `false`.
- **CALLRESULTERROR**: the library takes one (`OnCallResultError`, since
  v0.5.0) and since v0.11.0 answers an invalid CALLRESULT with one. The
  contract's `callResultError` also asks for the other half: an endpoint
  that sends the invalid answer of the fixture's `invalidAnswers`. The
  library's handlers (`csms.Handle`, `station.Handle`) validate every
  confirmation before they send it, so the adapter refuses such a fixture
  (exit 5) and `callResultError` is `false`.
- **A frame whose message id cannot be read** (not JSON, not an array)
  closes the connection with 1002, the library's default
  (`IgnoreInvalidMessages` is not set); a CALL that is not valid but has a
  readable id is answered with a CALLERROR (since v0.10.0).
- **An unknown identity** is refused with HTTP 401 (403 at profile 3), not
  the 404 the contract asks for; the event has the right reason.
- **`--station ""`**: `station.Config` requires an identity and appends it
  to the URL; exits 5.
- **`protocol-error` events**: the library shows every raw frame
  (`OnFrame`, since v0.5.0) but does not say which inbound frame it could
  not read, and the adapter does not parse frames itself.
- **Station keepalive**: since v0.8.0 the station pings every 30 s and
  closes the connection after 90 s without any frame from the CSMS (the
  library's default, kept).
