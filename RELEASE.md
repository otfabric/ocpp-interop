# ocpp-interop Releases

## How a release is made

1. `make release-prep VERSION=vX.Y.Z` turns "## Unreleased" into
   "## vX.Y.Z" with today's date and sets `interop_version` in versions.yaml.
   Commit it through a pull request.
2. `make release-check VERSION=vX.Y.Z` on the merged `main` runs the checks
   the Release workflow will run on the tag.
3. Run the `Release` workflow on `main` from the Actions tab and pick the
   bump (`patch` by default, `minor` or `major`) that gives `vX.Y.Z`, or tag
   that commit `vX.Y.Z` and push the tag. The workflow
   validates the repository, runs the same checks (including the notes of
   the tag), and creates the GitHub release with `manifest.json` and
   `checksums.txt`.

The notes are the body of the GitHub release, followed by the image digests:
everything after the heading `## vX.Y.Z` up to the next line that is exactly
`---` (`scripts/release-notes.sh vX.Y.Z` prints it). This is the format of
every otfabric repository and the rule of the shared release workflow, so:
one section per version, newest first, each ending with a `---` line, and no
`---` line inside a section. Close "## Unreleased" with `---` as well, so
that it is ready when release-prep renames it. `make validate`, CI and the
release workflow fail when the section of `interop_version` (or of the tag)
is missing, empty or not closed.

The release also builds and self-tests the images natively on amd64 and
arm64, with the same jobs as CI (.github/workflows/selftest.yml: a build and
a smoke job per adapter, an interop job per CSMS and OCPP version). It then
pushes exactly the tested images as per-architecture tags, joins them into a
multi-arch index on GHCR, and lists the index digests in the release. Consumers pin the
digests. Every adapter with a Dockerfile must be in the Makefile's
`ADAPTERS`, or the release fails.

The `Upstream` workflow runs daily. It compares each pin with the latest
upstream release, self-tests a built adapter at that release, and keeps an
issue open while a pin is behind. It never changes a pin.

The `ocpp-interop-otfabric` image is not part of these releases. It has its own
manual workflow and no releases (`own/go-ocpp/README.md`).

---

## v0.11.0

**Date:** 2026-12-24
**Previous release:** v0.10.4

### Changed

- **Upstreams:** EVerest everest-core 2026.10.1, The Mobility House ocpp 2.2.0, ocpp-kit 0.13.0, seanlee0923/ocpp v0.11.1; base images debian:trixie-slim and rust:1.99.1-slim-trixie at their current digests.
- **Engineering policy:** otfabric/engineering policy 1.11.
- `ocppkit`: ocpp-kit 0.13.0. TLS uses the aws-lc-rs provider instead of ring and offers X25519MLKEM768 first; the adapter needs Rust 1.87. Fixed upstream since 0.9.0, their known-bug entries removed: the station took an unoffered permessage-deflate (hupe1980/ocpp-kit#14, #79); DataTransfer `"data": null` was dropped in both roles (hupe1980/ocpp-kit#16, #96); the CSMS upgraded HTTP/1.0 requests and keys that are not 16 bytes, and a CALL without payload was answered with id "-1" (hupe1980/ocpp-kit#20, #117). The TLS_RSA suites of A00.FR.318 stay a known bug (#70): rustls has no RSA key exchange.
- `seanlee`: seanlee0923/ocpp v0.11.1.
  - Its CSMS now accepts permessage-deflate in 2.0.1 and 2.1, so the server's `connection-opened` has `compression` `null` when a 2.x station offered it (the library does not say what it negotiated). The feature `compression` stays `false`: the station cannot offer it.
  - It answers an invalid CALLRESULT with a CALLRESULTERROR. The feature `callResultError` stays `false`: its handlers validate every answer, so the adapter cannot send the invalid one of a fixture.
  - Fixed upstream since v0.9.1, their known-bug entries removed or narrowed: subprotocols on several header lines (seanlee0923/ocpp#44, #52), an upgrade over HTTP/1.0 (seanlee0923/ocpp#45, #53), a subprotocol the station did not offer (seanlee0923/ocpp#46, #54), a CALL that is not valid but has a readable message id (seanlee0923/ocpp#43, #51), special characters in an identity (seanlee0923/ocpp#50, #84) and empty optional arrays in 1.6 (seanlee0923/ocpp#53, #98). A frame whose message id cannot be read still closes the connection (#51), and DataTransfer `"data": null` is still dropped (#97).
- `own/go-ocpp` (the adapter of OT Fabric's own stack) builds against go-ocpp v0.10.0 (was v0.8.1 in v0.10.4). It declares `callTimeoutSeconds` 30, go-ocpp's default response timeout, which is per connection and not per CALL; it had set one hour, so a CALL that timed out held back every later one of its connection. As before, the `ocpp-interop-otfabric` image is not part of this release (`own/go-ocpp/README.md`); its workflow builds it from the latest go-ocpp release.
- **Container contract 0.9:** concurrent `call`s, timeouts and late answers; `client run --reconnect` (`client.reconnect`); `server.duplicateIdentity`; `largeMessages`; a CALLERROR passes through `call` as the peer sent it; a lost or offline CALL is reported within `--timeout-ms` (docs/CONTAINER_CONTRACT.md).
- **TLS cipher suites:** the adapters that build their own TLS server (lorenzodonini, cbsigma, seanlee, otfabric, mobilityhouse, chargetime) offer the two TLS_RSA AES-GCM suites that OCPP 2.x requires of a CSMS (A00.FR.318), which their platforms leave out by default.
- `mobilityhouse` CSMS: two `Authorization` headers are refused with HTTP 401 and `connection-rejected` (was HTTP 500 with no event).
- `lorenzodonini` station: a re-dial back-off of at most 115 s (5 s plus 0 to 5 s, doubled three times); ocpp-go's defaults reach 305 s, past the 150 s of a certificate-rotation phase.

### Added

- **Fixtures:** `full` (every optional field of the OCA schemas) and `enums-*` (every value of every enumeration) for 1.6, 2.0.1 and 2.1; edge samples in the baseline for identities, message sizes, security events, authorization and local lists, transactions and meter values, smart charging, firmware and diagnostics, reservations and availability, boot and heartbeat, DataTransfer and TriggerMessage, remote start and stop, reset and configuration, certificate management and ISO 15118, 2.1 bidirectional and DER control; the special-character station's password is 16 characters, the profile 2 minimum (docs/FIXTURES.md).
- **Smoke and interop checks** (COVERAGE.md lists what is judged and what only recorded): CALL ordering and timeouts; offline and retry; error handling and malformed frames; HTTP Basic authentication; the WebSocket opening handshake and subprotocol selection; framing and the close handshake; TLS versions, cipher suites per role and certificate type, certificate rotation and CA rollover, recorded security events; compression and ping/pong edges; message sizes up to 128 KiB; duplicate identities per declared policy (robustness); local controller sizes, crossing CALLs, identities and routing.
- **Known upstream defects** with source evidence in tests/known-bugs.tsv, each scoped to its version and role. Every defect is reported upstream (an issue, and a pull request where a fix is feasible) and tracked here in its own issue, indexed in #45; each known-bugs line names its upstream issue and tracking issue.
- **Rules of the specification text** the OCA schemas do not express (connector and EVSE ids > 0, the exclusive choices of ClearChargingProfile and GetChargingProfiles, 1.6 TxProfile rules, the 2.x transactionId and ClearChargingProfile purpose rules, 2.0.1 one-digit fractions, ranges and formats given in schema descriptions, Base64 fields, an empty idToken only of type NoAuthorization) are kept by every sample and checked by `make validate` (docs/FIXTURES.md).
- **Malformed-frame checks:** every case reports a result; a peer that closes where a response is required fails that case, and the next case runs on a new connection (the station's with `client run --reconnect`); error codes are checked as the version spells them; in 2.x an unknown message type must be ignored (errata 1161/1163 to Part 4).

### Fixed

- Smoke test, error handling: after a CALLRESULT with an array payload that let the CALL time out, the next CALL waits for the role's `callTimeoutSeconds`, as after every other timeout.
- Sample payloads read from the fixture with jq `@tsv` had their backslashes doubled, so escaped strings reached the peer altered; samples are now read with `join("\t")`.
- Date-times are compared without trailing zeros of the fraction of a second (`.500Z` and `.5Z` are the same instant).
- A server that does not answer from the fixture (`fixtureAnswers false`) is given the baseline fixture in the full and enums passes, whose answers it is held to.
- No full sample exceeds the 128 KiB of a `docker exec` argument (the 2.1 `setChargingProfileTx` was 532 KB).
- `citrineos`: a station identity longer than CitrineOS's 36 characters is left out of the seed with a message, instead of failing it (tracked in #83).
- `citrineos`: event lines over 64 KiB are written whole, and none is lost on EAGAIN; a request CitrineOS refuses before sending (HTTP 200, `success: false`) reports `invalid-request`; the fixture's EVSEs and connectors are seeded (2.x), so ReserveNow is sent; a restart with its database does not seed again.
- `everest`: a CALL without a payload is answered with FormationViolation instead of ending the process; a 2.x frame that cannot be read is answered, with message id "-1" when the id cannot be read; a CALLERROR description that is not valid UTF-8 no longer ends the process.
- `ocppkit`: the station keeps the subscription that saw its connection open (a second connection of the same identity hung).
- `seanlee`: the station reports a request as the library writes it on the wire.
- `lorenzodonini`: date-times keep their fraction of a second (RFC 3339 with nanoseconds).
- Full and enums samples: a generated `evseId` or `connectorId` is an EVSE and connector of the fixture's station; a reported TxProfile has a sample of its own (`reportChargingProfilesTx`).
- Charging profiles the CSMS sends keep the rules of Part 2 that the schemas do not express: the profile of RequestStartTransaction is a TxProfile (F01.FR.09); SetChargingProfile sets no ChargingStationExternalConstraints (K01.FR.22), a TxProfile only for an EVSE > 0 and a transaction (K01.FR.16, K01.FR.03), one schedule (K01.FR.34; the 2.x `setChargingProfileTx` had three), no Relative station maximum (K01.FR.38) and no `startSchedule` in a Relative profile (K01.FR.41). A period with `phaseToUse` has `numberPhases` 1 ("Used if numberPhases=1"), a SetChargingProfile carries no `phaseToUse`, as no station reports `ACPhaseSwitchingSupported` (K01.FR.20), and a generated `evse.id` is 1, as `evseId`. Generated profiles are valid until 2035 instead of an expired 2026-01-02. `validate-fixtures` checks the rules.
- `ws-probe`: every upgraded connection ends with the closing handshake, and the next one of the same identity waits 0.3 s (a CSMS that only sees the TCP close may hold the identity; CitrineOS refused the next checks with 401); a second Pong to an earlier Ping is recorded, not taken for the next Ping's.
- Contract 0.9: a role declares `callTimeoutSeconds` when its upstream gives up a CALL only after a fixed timeout of its own; the smoke test waits for it before the CALL after a timeout. `citrineos` declares 20 (timeouts.maxCallLengthSeconds). `ocppkit` declares 30, ocpp-kit's default: from ocpp-kit 0.9 a CALL the adapter stopped waiting for keeps its slot until ocpp-kit's own timeout, and the adapter's one hour held every later CALL (the smoke test ran into the job's time limit).
- The citrineos adapter keeps a station connected when the close of an earlier connection of the station comes after its re-dial; it answered the CSMS's CALLs `not-connected` after a reconnect.
- Contract 0.9: with `client run --reconnect`, a re-dial that failed may be reported as `connection-failed`, the process kept; `seanlee` reports them, and a failed `reconnect.loop-*` lists the station's connection events.
- Enums fixtures: the first sample of an action in each direction is varied, so the CSMS's DataTransfer exchanges its enumerated answers too (184, 338 and 615 samples).
- Smoke checks:
  - the probes on the host bind a free port and report it, instead of a random one that may be taken;
  - a successful probe check goes through the known-bug list, so an entry that no longer reproduces fails as stale;
  - the offline check after the reconnect (a CALLERROR comes back as call-error) runs: a zero wait never looked;
  - an offline CALL's `ok` must carry the answer the probe gave, and a missing result document fails;
  - a judged framing case that cannot run (no connection after 15 s, no CALL) fails instead of being recorded.
- The citrineos adapter reports the close of every connection it reported open, also of an earlier one that closes after the re-dial.
- Full and enums fixtures (2.1): a period with `phaseToUse` gets `numberPhases` 1 instead of losing `phaseToUse` (K01.FR.19), so NotifyChargingLimit, NotifyEVChargingSchedule and ReportChargingProfiles send it again. The fixture rules (generation and validate-fixtures) leave vendor content alone (`customData`, the data of a DataTransfer).
- More smoke and self-test checks:
  - `reconnect.loop-*` holds to its 90 s after the CSMS or the network is back, measured, not counted in attempts;
  - the CSMS Basic-authentication cases fail when the probe cannot connect, or when the CSMS keeps the connection open without answering for 10 s, instead of counting that as a refusal; the same holds for the judged handshake cases (`upgrade`, `refuse`, `no-agreement`);
  - the station's handshake must be HTTP/1.1 or later (RFC 6455 §4.1), compared as numbers.
  - The citrineos README says why an Authorize with a contract `certificate` gets `InternalError`: CitrineOS validates it through a V2G client the adapter does not configure.
  - `handshake.csms.websocket-version-8` is recorded, not judged: RFC 6455 §4.4 lets a server speak more versions than 13 (its example names 13, 8 and 7). The new `websocket-version-unknown` sends version 25 (the example of §4.4), which a CSMS must refuse, and the `version-refusal-names-13` observation uses that refusal. The known-bug entry of ws (#116) no longer names version 8.

---

## v0.10.4

**Date:** 2026-12-05
**Previous release:** v0.10.3

### Changed

- `own/go-ocpp` (the adapter for OT Fabric's own stack) now builds against go-ocpp v0.8.1 instead of v0.7.1. This fixes [GHSA-wfm2-h5ch-8ph7](https://github.com/otfabric/go-ocpp/security/advisories/GHSA-wfm2-h5ch-8ph7), which was fixed in go-ocpp v0.8.0.
  - go-ocpp v0.8.0 (its `### Breaking`) delivers the frame observer, metrics and log records from a bounded queue instead of on the connection's goroutine. The adapter's frame tracker turns frames into events (`call-received`, `call-result` and the like), so these events can now come slightly after the call or close that caused them. The result documents do not depend on the queue: they take the payload as sent from the call interceptor, which still runs on the caller's goroutine.
  - On the CSMS side, go-ocpp's `Shutdown` now waits for the session handlers within its context. The adapter's handlers report `connection-opened` and `connection-closed` and return at once.
  - The adapter does not use the message authorizer or `AfterResponse`, which v0.8.1 and v0.8.0 also change.
  - The own image was validated against the references of v0.10.3 by the `Own stack (go-ocpp)` workflow on the bump branch.
  - As before, the `ocpp-interop-otfabric` image is not part of this release (`own/go-ocpp/README.md`). Its workflow builds it from the latest go-ocpp release.

The container contract (0.8), the schemas, the fixtures, the reference adapters and their pins do not change.

---

## v0.10.3

**Date:** 2026-12-04
**Previous release:** v0.10.2

### Changed

- **`lorenzodonini` adapter on Go 1.26:** its `go.mod` declares `go 1.26.0` (was `go 1.23`), the organisation's minimum since otfabric/engineering policy 1.9. The image is built with the same `golang:1.27.2-trixie` as before and the ocpp-go pin (v0.19.0) is unchanged, but the binary no longer carries the Go 1.23 compatibility defaults of `GODEBUG`. It now runs with the toolchain's current defaults, for example: its TLS offers the hybrid key exchanges X25519MLKEM768 (`tlsmlkem`), SecP256r1MLKEM768 and SecP384r1MLKEM1024 (`tlssecpmlkem`), refuses SHA-1 signature algorithms in TLS 1.2 (`tlssha1`) and RSA keys below 1024 bits (`rsa1024min`), and x509 verification applies certificate policies (`x509usepolicies`). The adapter's tests, TLS included, pass.
- The engineering policy pin moves to otfabric/engineering policy 1.9.
- `own/go-ocpp`, the adapter of OT Fabric's own stack, builds against go-ocpp v0.7.1 (was v0.6.0), which fixes [GHSA-vhgf-h95f-9v25](https://github.com/otfabric/go-ocpp/security/advisories/GHSA-vhgf-h95f-9v25). go-ocpp v0.7.0 reports the client's `Metrics.OnConnect` after the client's lock is released, possibly after `Connect` returned (its `### Breaking`); the adapter's station took `connection-opened`'s `compression` from it, and now waits for it after `Connect`, within `--connect-timeout-ms`, so that the value cannot be reported before go-ocpp has given it. The adapter's CSMS counts the stations being authenticated, and runs the TLS handshakes of security profiles 2 and 3 itself, against go-ocpp's default limit of 10000 stations (an eighth of it per source address); the adapter's authenticator answers at once. Its events are unchanged. As before, the `ocpp-interop-otfabric` image is not part of this release (`own/go-ocpp/README.md`); its workflow builds it from the latest go-ocpp release.

The container contract (0.8), the schemas, the fixtures and the reference adapters other than `lorenzodonini`, and their pins, do not change.

---

## v0.10.2

**Date:** 2026-11-30
**Previous release:** v0.10.1

### Changed

- The container contract (0.8), the schemas, the fixtures and the reference adapters and their pins are unchanged; the images of this release are built from the same Dockerfiles as those of v0.10.1.
- `own/go-ocpp`, the adapter of OT Fabric's own stack, builds against go-ocpp v0.6.0 (was v0.4.1 in v0.10.1, then v0.5.0 on `main`). go-ocpp v0.6.0 is its release for otfabric/engineering policy 1.7: a message authorizer and decision observer (not used by the adapter), callback panics recovered by the library, typed errors for refused connections, and a random `SessionID` per client connection (it was empty), which the adapter's frame tracker now keys a client connection's last frame by. Its events are unchanged. The `ocpp-interop-otfabric` image is not part of this release (`own/go-ocpp/README.md`); its workflow builds it from the latest go-ocpp release.

---

## v0.10.1

**Date:** 2026-11-16
**Previous release:** v0.10.0

### Changed

- The container contract (0.8), the schemas and the fixtures are unchanged. The adapters now do what the contract says in the points below.
- lorenzodonini and the own image: the Basic user name and password are compared in constant time.
- seanlee: with security profile 3 the CSMS takes a client certificate as the station's only when its subject CommonName is the station identity (docs/CONTAINER_CONTRACT.md, Transport security); a name of the subjectAltName is not taken.
- Exit codes in the order of the contract's Commands section (usage 2, then what the adapter supports 5, then the fixture 4):
  - cbsigma, lorenzodonini, seanlee and the own image: `client <Action>` refuses an action the station does not send (exit 5) before it reads the fixture;
  - lorenzodonini: a `--bind-address` that is not an IP address is a usage error (exit 2), and every usage check of `server` and `client` comes before OCPP 2.1 and a listen address other than `0.0.0.0` are refused (exit 5).
- lorenzodonini: `client --station ""` exits 5, since ocpp-go's client always appends the identity to the URL; the contract's gap table lists it.
- lorenzodonini: a CALL that waits in ocpp-go's queue behind another keeps its own `--timeout-ms`; the adapter sets ocpp-go's one dispatcher timeout as the CALL is written.
- lorenzodonini: when ocpp-go's `ws.Server` stops serving, the server removes its ready file, writes `stopped` and exits 1, as the other servers do.
- cbsigma and seanlee: `call-answered` reports what is sent. A fixture answer the upstream would refuse (outside the action's schema, or not a valid confirmation of seanlee0923/ocpp's types) is answered with an InternalError CALLERROR, and the event carries that CALLERROR. In seanlee its description is the adapter's and names the action.
- The image builds of cbsigma, lorenzodonini and seanlee run the adapters' Go unit tests, as the own image's build does.
- Release workflow: the digest step runs with pipefail, and `scripts/release-manifest.py` wants exactly one digest for every adapter of `ADAPTERS`.
- The workflows and the Makefile's container fallback install `jsonschema==4.26.0` instead of the newest release.
- Documents: the contract's "Changes" name the release of each contract version; SECURITY.md lists all eight upstreams; lorenzodonini's capability notes say that its server writes `connection-rejected` for another subprotocol and that `--station ""` exits 5; CONTRIBUTING.md says what the release workflow runs.

---

## v0.10.0

**Date:** 2026-11-07
**Previous release:** v0.9.0

### Added

- Contract 0.8 (docs/CONTAINER_CONTRACT.md, `local-controller`): an optional OCPP 2.x Local Controller (Part 4 chapter 6) between stations and a CSMS, the `relayed` event, `localController` in the capabilities of a version, and `relay` in report results. In `ghcr.io/otfabric/ocpp-interop-ocppkit` (ocpp-kit's `transport::LocalController`), OCPP 2.0.1 and 2.1, security profiles 0 to 3.
- `scripts/interop.sh`: every station through the Local Controller to one CSMS, and every CSMS behind it from one station, with every sample of both ends (`v<version>.lc.*`), the station's identity at the CSMS, the relayed events, close propagation in both directions and a station refused without a CSMS. 22 relayed pairings: 1712 PASS, 72 KNOWN_ISSUE, 65 SKIP_UNSUPPORTED, 0 FAIL (docs/COMPATIBILITY.md). `scripts/smoke.sh`: the command's usage, a relayed session and security profiles 2 and 3 on both legs (ocppkit: 289 checks).
- Known bug `chargetime:server@ocppkit`: behind the Local Controller, which offers permessage-deflate as Part 4 §3.4 requires, the chargetime 2.0.1 CSMS's compression defect breaks every message after the first. A relayed test matches an entry for its own id, or for the same test without the controller.

### Changed

- CAPABILITIES.md, COVERAGE.md, PLAN.md, README.md and adapters/ocppkit/README.md describe the Local Controller; PLAN.md lists a second independent controller as open.

---

## v0.9.0

**Date:** 2026-11-07
**Previous release:** v0.8.0

### Added

- `ghcr.io/otfabric/ocpp-interop-seanlee`: a reference CSMS and station built on [seanlee0923/ocpp](https://github.com/seanlee0923/ocpp) v0.3.0 (Go, MIT, its own framing and message types generated from the OCA schemas), OCPP 1.6J, 2.0.1 and 2.1 in both roles, security profiles 0 to 3. No compression, no SEND from either role, no CALLRESULTERROR, and in 1.6 no Security Whitepaper messages (`adapters/seanlee/README.md`). The library's calls and handlers are generic over its payload types: `adapters/seanlee/actions_gen.go`, written by `go run ./gen`, instantiates them for every action (the image build regenerates it and fails when the committed file is stale).
- `scripts/latest-upstream.py seanlee` (git tags) and the Upstream workflow's candidate build of seanlee.
- A seanlee0923/ocpp v0.3.0 defect the self-tests show: its CSMS validates the everest station's NotifyEVChargingNeeds (`"energyAmount": 20000.0`, an integer in the draft-06 OCA schemas) and then cannot decode it into its Go `int` (`FormatViolation`; tests/known-bugs.tsv; seanlee0923/ocpp#2, tracked in #29). The ocpp-go `statusInfo: null` defect also shows with the seanlee CSMS. docs/COMPATIBILITY.md has the eight-adapter run: 9010 PASS, 56 KNOWN_ISSUE, 836 SKIP_UNSUPPORTED, 0 FAIL; seanlee's smoke test 263 checks.

### Changed

- CONTAINER_CONTRACT.md, CAPABILITIES.md, COVERAGE.md, PLAN.md and README.md list seanlee; the contract stays 0.7.

---

## v0.8.0

**Date:** 2026-11-07
**Previous release:** v0.7.0

### Added

- `ghcr.io/otfabric/ocpp-interop-ocppkit`: a reference CSMS and station built on [hupe1980/ocpp-kit](https://github.com/hupe1980/ocpp-kit) 0.3.0 (Rust, MIT OR Apache-2.0, its own engine and WebSocket), OCPP 1.6J, 2.0.1 and 2.1 in both roles. It declares `send` and `callResultError` in 2.1 and `compression` in every version, so SEND and CALLRESULTERROR are now tested between two independent implementations (cbsigma and ocppkit), in both directions. Its station has security profiles 1 to 3 only: ocpp-kit's station always authenticates (`adapters/ocppkit/README.md`).
- Contract 0.7 (docs/CONTAINER_CONTRACT.md, Transport security): the optional `securityProfiles` of `client` and `server` in the capabilities, for a role that has fewer profiles than the other. The self-tests run the pairings of a station without profile 0 with profile 1 at both ends, for every server and station they start without a profile of their own (`BASE_PROFILE` in `scripts/lib.sh`), and skip `profile1.no-credentials` for it. With a `--station` the fixture does not list, a station at profile 1 or 2 may send a password of its own.
- `scripts/latest-upstream.py ocppkit` (crates.io) and the Upstream workflow's candidate build of ocppkit.
- Two ocpp-kit 0.3.0 defects the self-tests show: OCPP 2.1 NotifyWebPaymentStarted is a station message in ocpp-kit (OCPP 2.1 has the CSMS send it), so ocppkit does not declare it (hupe1980/ocpp-kit#1, tracked in #26); integer fields refuse a number with a zero fraction (`20000.0`), which the draft-06 OCA schemas allow (tests/known-bugs.tsv, with the everest station's NotifyEVChargingNeeds; hupe1980/ocpp-kit#2, tracked in #27). docs/COMPATIBILITY.md has the seven-adapter run: 6425 PASS, 47 KNOWN_ISSUE, 559 SKIP_UNSUPPORTED, 0 FAIL.

### Changed

- `ghcr.io/otfabric/ocpp-interop-chargetime`: the CSMS runs the SSL engine's delegated tasks inline. With Java-WebSocket 1.6.0's default (a thread of its own), a station that sends its request right after a TLS 1.3 client-certificate handshake (the ocppkit station) found the connection closed before the 101 about one time in seven at security profile 3 (14 of 104 fresh handshakes hung before, 0 of 60 after).
- The "Own stack (go-ocpp)" workflow and `own/go-ocpp/Makefile` take their references from the Makefile's `ADAPTERS` of the harness release they test against, so a new reference is picked up with the release that adds it.
- PLAN.md and COVERAGE.md: SEND and CALLRESULTERROR are tested (since v0.7.0), every action of 2.1 is exchanged; the Local Controller and seanlee0923/ocpp are open.

---

## v0.7.0

**Date:** 2026-11-06
**Previous release:** v0.6.3

### Added

- `ghcr.io/otfabric/ocpp-interop-cbsigma`: a reference CSMS and station built on [cB-Sigma/ocpp](https://github.com/cB-Sigma/ocpp) v0.2.0 (Go, Apache-2.0, written from the OCPP documents), OCPP 1.6J, 2.0.1 and 2.1 in both roles, security profiles 0 to 3. It is the first reference with the OCPP 2.1 message types SEND and CALLRESULTERROR, and declares `send` and `callResultError` in 2.1. No compression: its station cannot offer it (`adapters/cbsigma/README.md`).
- Contract 0.6 (docs/CONTAINER_CONTRACT.md, OCPP 2.1: SEND and CALLRESULTERROR): with `send`, `client <Action>` and `call` send a SEND action (NotifyPeriodicEventStream) as a SEND, with `response` `null`, and the events `send-sent` and `send-received`; with `callResultError`, the fixture field `invalidAnswers` (2.1) makes the answering end send an invalid CALLRESULT, the receiver answers it with a CALLRESULTERROR (the result field `callResultError`, `error.code` `invalid-response`) and the other end writes `call-result-error`.
- `fixtures/v21/callresulterror`: the baseline with an invalid CSMS answer to Heartbeat and an invalid station answer to GetTransactionStatus. The fixture schema and `scripts/validate-fixtures.py` take `invalidAnswers` (2.1 only, by the receiving role, never for a SEND).
- Self-tests: `scripts/smoke.sh` checks SEND and CALLRESULTERROR between an adapter's own ends, and that an adapter without `callResultError` refuses the `callresulterror` fixture (exit 5); `scripts/interop.sh` runs the SEND samples and CALLRESULTERROR in both directions (`v21.send.*`, `v21.rpc.call-result-error`) where both ends declare the feature, with the fixture at one end of a session at a time.

### Changed

- Every adapter reports contract 0.6. mobilityhouse, everest and citrineos refuse a fixture with `invalidAnswers` (exit 5): their upstreams know the message types 2 to 4 only.
- `ocpp-interop-otfabric` (own image, not in releases): declares `send` and `callResultError` in OCPP 2.1 (go-ocpp's `Send`, `ocpp.SendDispatcher`, and responses that validate themselves, so go-ocpp answers an invalid one with a CALLRESULTERROR), and runs against `cbsigma` too. The "Own stack (go-ocpp)" workflow and `own/go-ocpp/Makefile` include `cbsigma` in the references.

---

## v0.6.3

**Date:** 2026-11-06
**Previous release:** v0.6.2

### Changed

- citrineos: CitrineOS v2.1.0 answers the OCPP 1.6 SecurityEventNotification with `{}`, the fixture's answer (v2.0.1 answered `NotImplemented`), so the adapter lists it in its 1.6 `handles` and the self-tests run it: 7 more scenarios pass (the station-initiated `v16.from-station.security-event` and `-minimal` with every station; The Mobility House's minimal one is its known upstream bug). LogStatusNotification, SignCertificate and SignedFirmwareStatusNotification are still `NotImplemented`. The adapter README and docs/COMPATIBILITY.md say so.

The container contract and the fixtures do not change.

---

## v0.6.2

**Date:** 2026-11-06
**Previous release:** v0.6.1

### Changed

- `ocpp-interop-otfabric` (own image, not in releases): `connection-opened` reports `compression` as go-ocpp negotiated it (`ocpp.ConnInfo.Compression`, `server.Session.Compression`, go-ocpp v0.3.0), not `null`. The harness's compression checks, which accepted `null`, now check a real value in both roles. `own/go-ocpp/README.md` says why `send` and `callResultError` stay `false`: no reference implements SEND or CALLRESULTERROR.

The reference images, the container contract and the fixtures do not change.

---

## v0.6.1

**Date:** 2026-11-06
**Previous release:** v0.6.0

### Changed

- citrineos: CitrineOS core v2.0.1 → v2.1.0 (`4fd7599b`). The adapter turns off the authentication v2.1.0 adds to CitrineOS's REST API (`auth.mode` `localBypass`): the API listens on 127.0.0.1 in the container and only the adapter calls it, and the default mode, `localDev`, refuses the `production` environment, so the CSMS did not start. The adapter now takes the device model repository by the name v2.1.0 registers it under (`variableAttributeRepository`).
- everest: everest-core 2026.02.1 → 2026.02.2 (`45dba2c0`), a release of its `stable/2026.02` branch; libocpp is still 0.31.1, with the same dependencies.
- Base images to the current digests of their tags: `debian:trixie-slim`, `eclipse-temurin:25.0.4.1_1-jre-noble`, `golang:1.27.2-trixie`, `python:3.14.8-slim-trixie`. The own image (`own/go-ocpp`) takes the new golang and debian digests too.

### Fixed

- CitrineOS v2.1.0 gives its TLS server a key and certificate of its own, so the chargetime station, which sends no SNI, connects with security profiles 2 and 3 (1.6 and 2.0.1): four tests pass that were known upstream bugs. The known-bugs entry is removed.

The known-bugs entry of everest's ReportDERControl defect moves to 2026.02.2: `ocpp::v2::MessageType` is unchanged in that release. The container contract and the fixtures do not change. docs/COMPATIBILITY.md has the new run: 2448 PASS, 27 KNOWN_ISSUE, 308 SKIP_UNSUPPORTED, 0 FAIL.

---

## v0.6.0

**Date:** 2026-11-06
**Previous release:** v0.5.3

### Added

- `ghcr.io/otfabric/ocpp-interop-otfabric`: OT Fabric's own OCPP stack, go-ocpp, behind the container contract, so that other stacks can test against it. A CSMS and a station for OCPP 1.6J, 2.0.1 and 2.1, security profiles 0 to 3 and compression. It declares `upstream.independentEngine: false`, is built by hand from the latest go-ocpp release with the manual workflow "Own stack (go-ocpp)", is tagged with go-ocpp versions and `latest`, and is not in this or any release or `manifest.json` (`own/go-ocpp/README.md`, ADR-0012 of otfabric/engineering).
- The scripts take an image outside the release set through `ADAPTER_IMAGE_<adapter>`.

### Changed

- `results.json` records `independent` as the image says of itself (`upstream.independentEngine`), and reports carry it per implementation. The smoke test accepts either value.
- `scripts/interop.sh` runs only the pairings with an adapter that declares `upstream.independentEngine: false`, when one is in the run: the own stack against the references, not the references again. A run of the reference adapters is unchanged.

The reference images, the container contract and the fixtures do not change.

---

## v0.5.3

**Date:** 2026-11-01
**Previous release:** v0.5.2

### Fixed

- The citrineos adapter could exit during startup: it asked the kernel for two ports by opening and closing a socket twice, and the kernel can hand out the same port twice, about 1 start in 6700 measured in the container. The callback server then failed with `EADDRINUSE`, and it had no error handler, so Node.js ended the container with exit code 1. The callback server now keeps the port the kernel gives it, and CitrineOS's API uses a fixed port below the ephemeral range. A callback server that cannot listen now fails startup with the adapter's own exit code 3.

---

## v0.5.2

**Date:** 2026-11-01
**Previous release:** v0.5.1

### Changed

- Interop diagnostics only: a container that exits before it is ready now shows its error output. The adapters, the container contract and the fixtures do not change.

---

## v0.5.1

**Date:** 2026-11-01
**Previous release:** v0.5.0

### Changed

- Policy 1.2: build output in `bin/` and `release/`, and shared CI at v3.3.0.

---

## v0.5.0

**Date:** 2026-10-31
**Previous release:** v0.4.1

### Added

- Adds `results.json` in the interop-result-v1 format.
- Policy 1.2: build output in `bin/` and `release/`, and shared CI at v3.3.0.

---

## v0.4.1

**Date:** 2026-10-19

**Previous release:** v0.4.0

### Summary

The everest station declares every action libocpp can exchange, so the
self-tests now run them: 2444 PASS, 31 KNOWN_ISSUE, 308 SKIP_UNSUPPORTED,
0 FAIL (v0.4.0: 2196, 29, 558). BatterySwap is exchanged for the first time
(everest station, mobilityhouse CSMS): 90 of the 91 OCPP 2.1 actions pass
in at least one pairing. No upstream pin changes: there is no later release
of any pinned upstream (ocpp-go v0.19.0, ocpp 2.1.0, everest-core 2026.02.1
are the latest, checked 2026-10-19).

This release follows the findings of an interoperability run of another
OCPP implementation against the v0.3.1 images. Each was traced to its root
cause; the ones in the upstreams are documented with their evidence, and
the adapters do not work around them.

### Changed

- `everest`: `print-capabilities` declares every action of the version in
  the station's direction (`sends`) and in the CSMS's (`handles`), less
  NotifyPeriodicEventStream (a SEND), GetCertificateChainStatus and
  NotifyWebPaymentStarted (not in libocpp's `ocpp::v2::MessageType`):
  14/26 in 1.6, 25/40 in 2.0.1, 35/54 in 2.1, up from 11/19, 13/14 and
  18/23. The adapter already sent and answered all of them through
  libocpp; it declared the lists the other adapters had before the
  baseline fixtures covered every action (v0.2.0). ReportDERControl stays
  declared, a known upstream bug
- `mobilityhouse`: the CSMS declares BatterySwap in 2.1 (`handles`, 36
  actions). The station still cannot send it (below); the everest station
  sends it, and the mobilityhouse CSMS answers it (PASS)

### Known upstream defects

- New in `tests/known-bugs.tsv`: the mobilityhouse CSMS (ocpp 2.1.0)
  validates the draft-06 OCA 2.0.1 schemas with jsonschema's
  `Draft4Validator`
  ([messages.py](https://github.com/mobilityhouse/ocpp/blob/91f4f89140a2198dc5a300cfea88d947ac91ae28/ocpp/messages.py#L130-L173)),
  so it answers a NotifyEVChargingNeeds whose integer `energyAmount` is
  written `20000.0` (as libocpp's `float` writes it; a valid integer in
  draft-06) with `TypeConstraintViolation`. Shown by the everest station,
  now that it declares NotifyEVChargingNeeds; it passes with the
  chargetime and lorenzodonini CSMSs
- lorenzodonini (ocpp-go v0.19.0), 2.0.1 station: `"statusInfo": null` in
  the Reset and SetNetworkProfile responses comes from ocpp-go's response
  structs
  ([reset.go L61-L64](https://github.com/lorenzodonini/ocpp-go/blob/a1eec917af884db0585752f909a61893aa667480/ocpp2.0.1/provisioning/reset.go#L61-L64),
  [set_network_profile.go L170-L173](https://github.com/lorenzodonini/ocpp-go/blob/a1eec917af884db0585752f909a61893aa667480/ocpp2.0.1/provisioning/set_network_profile.go#L170-L173):
  a `*StatusInfo` without `omitempty`), not from the fixture
  (`{"status": "Accepted"}`) or the adapter; still so on ocpp-go's master
  (b22429c). The top-level `evseId` of GetCompositeScheduleResponse
  ([get_composite_schedule.go L46-L50](https://github.com/lorenzodonini/ocpp-go/blob/a1eec917af884db0585752f909a61893aa667480/ocpp2.0.1/smartcharging/get_composite_schedule.go#L46-L50))
  is removed on master by
  [9356607](https://github.com/lorenzodonini/ocpp-go/commit/9356607e1ec2a128184064317c2ea719b550d003)
  (2025-03-28), unreleased, which keeps the wrong `schedule` type
- mobilityhouse (ocpp 2.1.0), 2.1 station: the BatterySwap sample is right
  (`soC`, `soH`, as in the OCA 2.1 schema, which the upstream bundles
  unchanged). The upstream reads them as `soc`, `soh` and writes them back
  as `SoC`, `soh`
  ([charge_point.py L57](https://github.com/mobilityhouse/ocpp/blob/91f4f89140a2198dc5a300cfea88d947ac91ae28/ocpp/charge_point.py#L57),
  [L399](https://github.com/mobilityhouse/ocpp/blob/91f4f89140a2198dc5a300cfea88d947ac91ae28/ocpp/charge_point.py#L399)),
  and its own validation refuses the request: "Additional properties are
  not allowed ('SoC', 'soh' were unexpected)". Still so on master
- No SEND (OCPP-J message type 6) in mobilityhouse/ocpp (2.1.0 and master,
  `ocpp.messages.MessageType` has 2 to 4) nor in libocpp (2026.02.1 and
  everest-core's main, `ocpp::MessageTypeId` has 2 to 4 and `UNKNOWN`):
  neither has an API an adapter could send NotifyPeriodicEventStream with
- libocpp (everest-core 2026.02.1): no GetCertificateChainStatus,
  ReportDERControl or NotifyWebPaymentStarted in `ocpp::v2::MessageType`,
  which both its message queue and its dispatcher convert every action to;
  no other path for a CALL, and no handler or device-model setting adds
  one. everest-core's main added ReportDERControl
  ([04ebcd2a](https://github.com/EVerest/everest-core/commit/04ebcd2aaaaa4bfa59c5a33ec1f743002b31117c),
  #2100), in no release yet; the other two are still missing on main

---

## v0.4.0

**Date:** 2026-10-19

**Previous release:** v0.3.1

### Summary

A fifth reference: `citrineos`, a CSMS built on CitrineOS core
(TypeScript) for OCPP 1.6J, 2.0.1 and 2.1, the second independent OCPP 2.1
CSMS, with security profiles 0 to 3 and compression (contract 0.5).

### Added

- `citrineos` adapter (JavaScript on Node.js 24.16.0): CitrineOS core
  pinned to release v2.0.1 (`1a83638c31eebdb1dd8d6cdb0f5b8a9f142a1372`),
  built from the tag as its own `deploy.Dockerfile` does (pnpm 10.19.0, the
  release's lockfile). `server` only (CitrineOS has no station; `client`
  exits 5). The image runs PostgreSQL 15 with PostGIS 3 and RabbitMQ 3.10
  (Debian bookworm), which CitrineOS needs, next to CitrineOS; the database
  is migrated at build time. CitrineOS answers every CALL itself: the
  adapter writes the fixture's stations, 1.6 connectors, Basic
  authentication passwords and id tokens into CitrineOS's database with its
  own repositories, and sets its heartbeat interval and boot status from the
  fixture. CSMS CALLs go through CitrineOS's REST message API with a
  callback URL; events come from CitrineOS's router and network connection.
  See adapters/citrineos/README.md
- Capability feature `fixtureAnswers` (contract 0.5): `false` for an
  upstream that answers by itself (citrineos), whose `handles` lists only
  the actions whose answer is the fixture's; not declared means `true`.
  `scripts/interop.sh` reports the from-station `NotImplemented` test
  against such a CSMS as SKIP_UNSUPPORTED
- `scripts/smoke.sh`: an adapter without a client runs its server checks
  (events, unknown identity, security profiles 2 and 3, compression) with the
  client of `SMOKE_PEER`, and the CSMS's CALLs to a `client run` of it
  (answer, `invalid-request`, `timeout`, `not-connected`)
- `scripts/latest-upstream.py citrineos` (git tags of citrineos-core), and
  `citrineos` in the candidate workflow (`ADAPTER_COUNT` 5)
- `compose.yaml`: the `citrineos` CSMS on 127.0.0.1:9003
- `tests/known-bugs.tsv`: CitrineOS's TLS server presents its certificate
  only to a client that sends SNI, which the Java-OCA-OCPP stations do not
  (`v16` and `v201` `tls.profile2`, `tls.profile3`, chargetime with
  citrineos); the ocpp-go `statusInfo: null` defect also with the citrineos
  CSMS, which validates every response

### Changed

- Fixtures (2.0.1 and 2.1 baselines): the blocked and expired id tokens are
  valid ISO14443 UIDs, 7 bytes in hexadecimal as OCPP 2.x defines the type:
  `04BLOCKED00001` is now `04B10C0ED00001`, `04EXPIRED00001` is now
  `04E0B1D0000001` (CitrineOS refused the old ones). The unknown token of the
  2.x `authorize-unknown` test is `04000000000001`. **Consumers** that copied
  these values rather than reading them with `print-fixture` must update
  them. The 1.6 fixture is unchanged
- CI and Release run the self-tests in parallel jobs
  (.github/workflows/selftest.yml, called by both): per architecture, one
  build and one smoke job per adapter, and one interop job per CSMS and OCPP
  version (`scripts/ci-plan.py`), so the time grows with the slowest job,
  not with the number of adapters. The images are passed between the jobs as
  artifacts, and the Release workflow pushes the tested ones.
  `scripts/interop.sh` runs one shard with `INTEROP_PAIRS`
  (`<server>@<version>`); `scripts/merge-reports.py` joins the shards'
  reports and decides over all of them whether a known bug is stale

### Verification

`make ci VERSION=citrineos` with the five adapters on contract 0.5
(2026-10-19, linux/arm64): smoke 268 (mobilityhouse), 188 (chargetime, 1
known upstream bug), 187 (lorenzodonini), 147 (everest) and 242 (citrineos)
checks passed, 0 failed; interop 2196 PASS, 29 KNOWN_ISSUE, 558
SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR. With citrineos as the CSMS: 507
PASS, 9 KNOWN_ISSUE, 301 SKIP_UNSUPPORTED. OCPP 2.1 with citrineos: the
mobilityhouse station 29 / 41 PASS, the everest station 22 / 19 PASS
(station-initiated / CSMS-initiated), security profiles 2 and 3 with both.
The linux/amd64 image has not been built locally.

---

## v0.3.1

**Date:** 2026-10-18
**Previous release:** v0.3.0

### Summary

A fourth reference: `everest`, a station built on EVerest libocpp (C++) for
OCPP 1.6J, 2.0.1 and 2.1, the second independent OCPP 2.1 implementation,
with security profiles 0 to 3 (contract 0.5).

### Added

- `everest` adapter (C++): a station built on EVerest libocpp, pinned to
  everest-core release 2026.02.1 (`b61bb12b8cb89ee9d0fab037b05c3bb8cea9b13e`,
  libocpp 0.31.1 in `lib/everest/ocpp`; the standalone EVerest/libocpp
  repository is archived). OCPP 1.6J, 2.0.1 and 2.1, `client` only (libocpp
  has no CSMS; `server` exits 5), security profiles 0 to 3. It is
  the second independent OCPP 2.1 implementation in the self-tests. The
  adapter uses libocpp's protocol layer (`ocpp::Websocket` on libwebsockets,
  `ocpp::MessageQueue`, and libocpp's message structs for every payload),
  not its `ChargePoint`, which sends BootNotification and StatusNotification
  by itself; see adapters/everest/README.md. Security profiles 2 and 3 use
  libocpp's TLS with the files of `--tls-dir` (contract 0.5);
  `--compression` exits 5 (libocpp cannot offer permessage-deflate)
- `scripts/smoke.sh`: an adapter without a server runs its fixture checks
  with `client run` and its station checks against the server of
  `SMOKE_PEER` (default `mobilityhouse`); `server` and `client run` of an
  undeclared version are checked separately
- `scripts/latest-upstream.py everest` (git tags of everest-core), and
  `everest` in the candidate workflow
- `compose.yaml`: the `everest` station, profile `station`
- `tests/known-bugs.tsv`: libocpp's `ocpp::v2::MessageType` has no
  ReportDERControl (nor GetCertificateChainStatus, NotifyWebPaymentStarted),
  so its message queue cannot send it (`v21.from-station.report-dercontrol`)

### Changed

- CI: the self-test job may take 75 minutes (libocpp is compiled)

### Verification

`make ci` with the four adapters on contract 0.5 (2026-10-18, linux/arm64):
smoke 268 (mobilityhouse), 188 (chargetime, 1 known upstream bug), 187
(lorenzodonini) and 147 (everest) checks passed, 0 failed; interop 1689
PASS, 20 KNOWN_ISSUE, 257 SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR. The
everest station passes security profiles 2 and 3 with every CSMS (1.6,
2.0.1; 2.1 with mobilityhouse).

---

## v0.3.0

**Date:** 2026-10-18
**Previous release:** v0.2.0

### Summary

Transport security and compression (PLAN.md, Phase 5): security profiles 2
and 3 in every adapter and every version it declares, and permessage-deflate
where the upstream can. The container contract is draft 0.5. The self-tests
generate a CA and certificates (RSA and ECDSA P-256) for every run.

Every action in a baseline sample: the adapters declare every action their
pinned upstream can exchange, so 39 of 39 OCPP 1.6 actions, 64 of 64 2.0.1
actions and 89 of 91 2.1 actions are now exchanged between the references
(before: 30, 27 and 43).

### Added

- Security profiles 2 (TLS and Basic authentication) and 3 (mutual TLS, the
  identity is the client certificate's CommonName) in `mobilityhouse`
  (websockets over Python's ssl), `chargetime` (the upstream's `enableWSS`,
  Java-WebSocket's `SSLParametersWebSocketServerFactory`) and
  `lorenzodonini` (ocpp-go's `ws.NewTLSServer` and `ws.NewTLSClient`), in
  both roles
- Compression: the client switch `--compression`; a CSMS accepts
  permessage-deflate whenever it is offered. Declared by `mobilityhouse`
  (1.6, 2.0.1, 2.1) and `chargetime` (2.0.1); `lorenzodonini`'s CSMS cannot
  accept it (ocpp-go does not expose its upgrader), and the chargetime 1.6
  classes have no extensions
- `connection-opened` reports `compression` (true, false, or null where the
  upstream does not expose it)
- `scripts/lib.sh`: `make_pki`, a throwaway CA, server and client
  certificates and the wrong ones (another identity, another CA) with
  OpenSSL; nothing is committed or baked into an image
- `scripts/smoke.sh`: per adapter and version, profiles 2 and 3 with RSA and
  ECDSA keys, what must not connect (wrong password, a client certificate of
  another identity or from another CA, none, a server certificate from
  another CA or for another host name, `ws://` to a TLS server), `client
  run` over TLS with CALLs from both ends, the CSMS's answer to a
  permessage-deflate offer, and a compressed session; usage errors of
  `--tls-dir`, `wss://` and `--compression`. Known upstream bugs of an
  adapter with itself are reported as such, and fail when they do not show
- `scripts/interop.sh`: the scenarios `<v>.tls.profile2`,
  `<v>.tls.profile3` and `<v>.compression` for every station and CSMS pair
- Every action the pinned upstreams support, declared from the direction
  tables in both roles (`NOT_SENT` / `notSent` for the exceptions), with an
  answer and a sample in the baseline fixtures of 1.6, 2.0.1 and 2.1;
  certificate data from a throwaway P-256 test PKI (no private keys)
- `validate-fixtures.py`: a fixture named `baseline` must have a sample of
  every action and an answer to every non-SEND action
- `scripts/interop.sh`: NotImplemented tested from both ends
  (`<v>.not-implemented.from-station`, `.from-csms`) with a fixture copy
  that leaves one action per side unanswered
- `tests/known-bugs.tsv`: ocpp-go v0.19.0 GetCompositeScheduleResponse does
  not have the OCA structure; its SetNetworkProfileResponse sends
  `"statusInfo": null`
- mobilityhouse: payload keys mapped to the dataclass's own field names
  (`iso_15118_*`), which fixes Get15118EVCertificate in 2.1
- `tests/known-bugs.tsv`: the chargetime 2.0.1 station keeps its
  compression context although it offers `client_no_context_takeover`
  (Java-WebSocket 1.6.0)

### Changed

- Container contract 0.5: the sections "Transport security" and
  "Compression"; `--tls-dir` is required with profiles 2 and 3; `wss://`
  with profiles 2 and 3 only; flags other than `--compression` keep the
  form `--name value`; the gaps before 1.0 for compression and for
  chargetime's HTTP 404 on refused handshakes
- The mobilityhouse station no longer offers permessage-deflate unless
  asked (`--compression`), so the chargetime 2.0.1 CSMS's context takeover
  defect now shows in `v201.compression` only, with any station that offers
  compression; its tests/known-bugs.tsv entry is no longer limited to the
  mobilityhouse station
- versions.yaml: `interop_version` 0.3.0, the next planned release;
  `contract_version` 0.5

---

## v0.2.0

**Date:** 2026-10-18
**Previous release:** v0.1.0

### Summary

OCPP 2.1 (PLAN.md, Phase 6) in `mobilityhouse`, the one adapter whose pinned
upstream release has it, with a 2.1 baseline fixture and self-tests. The
container contract is draft 0.4. Java-OCA-OCPP has 2.1 on its master only,
after the pinned v2.0 release; ocpp-go v0.19.0 has none. No pinned upstream
release implements the 2.1 SEND and CALLRESULTERROR frames, so no adapter
declares them.

### Added

- OCPP 2.1 in `mobilityhouse` (ocpp.v21 of ocpp 2.1.0), CSMS and station,
  security profiles 0 and 1, subprotocol `ocpp2.1`
- `fixtures/v21/baseline`: every 2.0.1 baseline sample and answer, and the
  2.1 additions tariffs (SetDefaultTariff, GetTariffs, ClearTariffs), DER
  control (SetDERControl, GetDERControl, ClearDERControl, NotifyDERAlarm,
  NotifyDERStartStop, ReportDERControl), periodic event streams
  (OpenPeriodicEventStream, ClosePeriodicEventStream, GetPeriodicEventStream,
  AdjustPeriodicEventStream, and NotifyPeriodicEventStream as a SEND) and
  battery swap (BatterySwap, RequestBatterySwap). Every payload validates
  against the OCA OCPP 2.1 Edition 2 JSON schemas
- `scripts/validate-fixtures.py`: the 2.1 action directions from OCPP 2.1
  Edition 2 Part 2; an answer to a SEND action is an error; id tokens of
  2.1 may have 255 characters
- `scripts/validate-payloads.py`: the schema of a SEND (`<Action>.json`)
- Self-tests for 2.1: `scripts/smoke.sh` runs its version checks for 2.1
  (new: a fixture that answers a SEND, a SEND action refused with exit 5,
  `print-fixture --version 2.1`); `scripts/interop.sh` runs 2.1 by default
  (`OCPP_VERSIONS` default `1.6 2.0.1 2.1`), with the test ids
  `v21.send.*` and `v21.rpc.call-result-error`, which run only where both
  ends declare `send` or `callResultError`
- `tests/known-bugs.tsv`: ocpp 2.1.0 does not answer a 2.1 CALL whose
  action has no handler (no NotImplemented; fixed on its master)

### Changed

- Container contract 0.4: `--version 2.1`; the section "OCPP 2.1: SEND and
  CALLRESULTERROR" (a SEND action is refused without the `send` feature,
  never sent as a CALL; frames of type 5 and 6 an upstream cannot read are
  `protocol-error`); a fixture answer to a SEND is invalid; the gaps for
  2.1 per adapter
- The fixture schema allows id tokens of up to 255 characters (the limit
  per version is a cross-field rule) and limits a token type to 20
- versions.yaml: `interop_version` 0.2.0, the next planned release;
  `mobilityhouse` verifies 2.1; the `chargetime` note says where its 2.1 is

---

## v0.1.0

**Date:** 2026-10-18

### Summary

OCPP 2.0.1 in every adapter, and the third adapter, `lorenzodonini` (Go,
lorenzodonini/ocpp-go v0.19.0), for 1.6J and 2.0.1 (PLAN.md, Phase 5). The
container contract is draft 0.3.

### Added

- Adapter `lorenzodonini`: ocpp-go v0.19.0 (Go module, pinned with go.mod
  and go.sum), OCPP 1.6J and 2.0.1, CSMS and station, security profiles 0
  and 1. It uses ocpp-go's high-level API on its ocppj endpoints and ws
  transport; compose.yaml runs its CSMS on 127.0.0.1:9002
- OCPP 2.0.1 in `mobilityhouse` (ocpp.v201) and `chargetime` (artifact
  `eu.chargetime.ocpp:ocpp2:2.0`, MultiProtocolJSONServer and
  MultiProtocolJSONClient; the dependency lock adds ocpp2 and jsr305)
- The derived answers of 2.0.1: `idTokenInfo` (a token matches by value
  and type) and `variables` for GetVariables and SetVariables, in every
  adapter
- The 2.0.1 baseline fixture: samples for every action it answers in both
  directions (NotifyReport, NotifyEvent, SecurityEventNotification,
  FirmwareStatusNotification, LogStatusNotification, DataTransfer,
  GetBaseReport, ChangeAvailability, ClearCache, UnlockConnector,
  ClearChargingProfile, GetLocalListVersion are new), and two it does not
  answer (ReservationStatusUpdate, CancelReservation)
- `scripts/validate-payloads.py`: checks the fixtures' samples and answers
  against a copy of the OCA JSON schemas (not in `make ci`, because the
  schemas are not in the repository)
- Self-tests per OCPP version: `scripts/smoke.sh` runs its version
  dependent checks for every version an image declares (new: an id token
  without a type, a CALLERROR code that is not an OCPP-J error code);
  `scripts/interop.sh` runs every station against every CSMS for 1.6 and
  2.0.1 (new for 2.0.1: unknown device model component and variable,
  case-insensitive names, a read-only variable). `OCPP_VERSIONS` limits a
  run to some versions
- `tests/known-bugs.tsv`: an entry may name the peer a defect shows with
  (`adapter:role@peer`). New entries: the chargetime 2.0.1 CSMS with a
  station that offers permessage-deflate (Java-WebSocket 1.6.0), and the
  lorenzodonini 2.0.1 station's `"statusInfo": null` in ResetResponse
- `make run-<adapter> RUN_OCPP=2.0.1`

### Changed

- Container contract 0.3: the `variables` derived answer is part of the
  answers; a `callError` answer whose code the upstream cannot send is
  refused with exit 5; the gaps before 1.0 are listed per adapter
- The capability documents declare 2.0.1 next to 1.6, in both roles
- `scripts/interop.sh`: a station of the CALLERROR test starts only once
  its CSMS listens (the Go station connected before the server was ready)
- smoke.sh compares the CSMS's Reset answer as interop.sh compares answers
  (every field of the fixture's answer), not for equality
- versions.yaml: `interop_version` 0.1.0, the next planned release;
  `lorenzodonini` built, with its base images

---

## v0.0.1

**Date:** 2026-10-18

### Summary

The first release: design, foundations, and the first two adapters for
OCPP 1.6J (Phases 0, 1 and the first slice of Phase 4). The container
contract is still a draft (0.2), so consumers should expect it to change
before 1.0.

### Added

- Container contract, draft 0.2: first implemented. Adds `--control-socket`,
  the `connection-failed` event, the error codes `invalid-request` and
  `not-connected`, the rules for answers, and lists the gaps before 1.0
- JSON schemas for capabilities, result documents, test reports and
  fixtures
- `baseline` fixtures for OCPP 1.6J and 2.0.1, with cross-field validation.
  The 1.6 fixture has a sample for every action it answers, in both
  directions, and two for actions it does not answer; every 1.6 sample and
  answer validates against the OCA 1.6 schemas
- Adapter `mobilityhouse`: The Mobility House ocpp 2.1.0 over websockets
  17.2, OCPP 1.6J, CSMS and station, security profiles 0 and 1
- Adapter `chargetime`: ChargeTimeEU Java-OCA-OCPP v2.0 from Maven Central,
  OCPP 1.6J, CSMS and station, security profiles 0 and 1
- Self-tests: `scripts/smoke.sh` (the contract, per image) and
  `scripts/interop.sh` (every station against every CSMS, CALLs from both
  ends), report documents, `scripts/compat-matrix.py`
- `tests/known-bugs.tsv`: SecurityEventNotification without `techInfo` in
  mobilityhouse 2.1.0. An entry may name the role it applies to
- Makefile targets for images, smoke, interop, documents, candidates and
  multi-arch publishing; compose.yaml with both CSMSs on 127.0.0.1
- versions.yaml, listing the pins of the built adapters and the candidate
  upstreams
- CI: validation, and a native self-test job per architecture (amd64,
  arm64)
- Release workflow (tag `vX.Y.Z`): native per-architecture build, self-test
  and GHCR push, a multi-arch manifest, `manifest.json`, GitHub release
- Upstream candidate workflow (weekly): pin-versus-latest table, a tracking
  issue, and a candidate build with self-tests for built adapters

### Changed

- The station password of the baseline fixtures is now
  `OTFabricTestPass0001` (20 characters): Java-OCA-OCPP's 1.6 server
  accepts Basic passwords of 16 to 20 bytes only

---
