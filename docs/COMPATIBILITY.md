# Compatibility

Results of the reference-to-reference self-tests
([scripts/interop.sh](../scripts/interop.sh)): every station (`client`)
against every CSMS (`server`), for OCPP 1.6J, 2.0.1 and 2.1, with CALLs sent by
the station and by the CSMS. The matrix below is the output of `make matrix` (from
`reports/report-interop.json`, written by `make documents`); CI writes the
same matrix for each architecture into its job summary.

Run: 2026-12-15, CI run 49631925627 of pull request #44 (commit 5bf6b4f),
on linux/amd64 and linux/arm64 natively, the eight adapters built from this
repository at their pins in [versions.yaml](../versions.yaml): cbsigma
v0.2.0, chargetime v2.0, citrineos v2.1.0, everest 2026.10.1, lorenzodonini
v0.19.0, mobilityhouse 2.2.0, ocppkit 0.9.0 and seanlee v0.9.1. Twenty shards
(`INTEROP_PAIRS=<CSMS>@<version>`) merged with `scripts/merge-reports.py`:
79530 results per architecture, the same on both: 70623 PASS, 4964
KNOWN_ISSUE, 3943 SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR. Every
known-bug entry that applies was reproduced, and none was stale (the Report
job fails on a stale one).

`everest` (EVerest libocpp) is a station only, and `citrineos` (CitrineOS
core) a CSMS only: every pairing with `everest` as the CSMS or `citrineos`
as the station is one `pairing` SKIP_UNSUPPORTED. chargetime and
lorenzodonini do not have OCPP 2.1. The other skips are what one end does
not declare (its README says why): compression, the OCPP 1.6 Security
Whitepaper messages of seanlee, the actions CitrineOS answers by itself,
SEND and CALLRESULTERROR where an end has neither. Most KNOWN_ISSUE results
come from the `full` and `enums-*` fixtures, which send every optional field
and every enumeration value: a defect in one generated type fails every
sample that carries it.

Earlier runs, for comparison (linux/arm64, before the full and enums
fixtures): contract 0.7, eight adapters: 9010 PASS, 56 KNOWN_ISSUE, 836
SKIP_UNSUPPORTED; v0.8.0, seven adapters: 6425 PASS, 47 KNOWN_ISSUE, 559
SKIP_UNSUPPORTED.

Each cell: results of the CALLs and checks initiated by the station / by
the CSMS. A pairing runs every sample of the baseline, `full` and `enums-*`
fixtures of its version that both ends declare (each `enums-<r>` fixture on
a session of its own), the derived answers, connectivity, security profile
1, the fixture's CALLERROR answers and NotImplemented, the edge scenarios
(ordering, reconnects, duplicate identities, large messages) and, in 2.1,
SEND and CALLRESULTERROR. [COVERAGE.md](../COVERAGE.md) lists the actions
exchanged with a PASS.

Each pairing also runs the transport scenarios `tls.profile2`,
`tls.profile3` and `compression` (counted with the station's).
The transport scenarios keep a station connected over security profile 2
(TLS with RSA keys and Basic authentication), security profile 3 (mutual
TLS with ECDSA P-256 keys) or permessage-deflate, and send two CALLs from
each end; the CA and the certificates are generated for the run. They run
where both ends declare the profile or `compression`.

## OCPP 1.6J

| Station ↓ / CSMS → | cbsigma v0.2.0 | chargetime v2.0 | citrineos v2.1.0 | everest 2026.10.1 | lorenzodonini v0.19.0 | mobilityhouse 2.2.0 | ocppkit 0.9.0 | seanlee v0.9.1 |
|---|---|---|---|---|---|---|---|---|
| cbsigma v0.2.0 | 194 pass 1 skip / 202 pass | 193 pass 2 skip / 202 pass | 139 pass 54 skip 2 known / 121 pass 71 skip 10 known | 1 skip / — | 192 pass 3 skip / 198 pass 4 known | 194 pass 1 skip / 202 pass | 194 pass 1 skip / 202 pass | 190 pass 3 skip 2 known / 198 pass 4 known |
| chargetime v2.0 | 192 pass 3 skip / 201 pass 1 skip | 191 pass 4 skip / 201 pass 1 skip | 138 pass 55 skip 2 known / 120 pass 72 skip 10 known | 1 skip / — | 191 pass 4 skip / 197 pass 1 skip 4 known | 192 pass 3 skip / 201 pass 1 skip | 192 pass 3 skip / 201 pass 1 skip | 189 pass 4 skip 2 known / 197 pass 1 skip 4 known |
| citrineos v2.1.0 | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — |
| everest 2026.10.1 | 192 pass 1 skip 2 known / 202 pass | 191 pass 2 skip 2 known / 202 pass | 137 pass 54 skip 4 known / 121 pass 71 skip 10 known | 1 skip / — | 190 pass 3 skip 2 known / 198 pass 4 known | 192 pass 1 skip 2 known / 202 pass | 192 pass 1 skip 2 known / 202 pass | 188 pass 3 skip 4 known / 198 pass 4 known |
| lorenzodonini v0.19.0 | 194 pass 1 skip / 200 pass 2 known | 193 pass 2 skip / 200 pass 2 known | 139 pass 54 skip 2 known / 119 pass 71 skip 12 known | 1 skip / — | 192 pass 3 skip / 198 pass 4 known | 194 pass 1 skip / 200 pass 2 known | 194 pass 1 skip / 200 pass 2 known | 190 pass 3 skip 2 known / 198 pass 4 known |
| mobilityhouse 2.2.0 | 193 pass 1 skip 1 known / 202 pass | 192 pass 2 skip 1 known / 202 pass | 139 pass 53 skip 3 known / 121 pass 71 skip 10 known | 1 skip / — | 191 pass 3 skip 1 known / 198 pass 4 known | 194 pass 1 known / 202 pass | 194 pass 1 known / 202 pass | 189 pass 3 skip 3 known / 198 pass 4 known |
| ocppkit 0.9.0 | 194 pass 1 skip / 202 pass | 193 pass 2 skip / 202 pass | 140 pass 53 skip 2 known / 121 pass 71 skip 10 known | 1 skip / — | 192 pass 3 skip / 198 pass 4 known | 195 pass / 202 pass | 195 pass / 202 pass | 190 pass 3 skip 2 known / 198 pass 4 known |
| seanlee v0.9.1 | 194 pass 1 skip / 198 pass 4 known | 193 pass 2 skip / 198 pass 4 known | 139 pass 54 skip 2 known / 116 pass 71 skip 15 known | 1 skip / — | 192 pass 3 skip / 198 pass 4 known | 194 pass 1 skip / 198 pass 4 known | 194 pass 1 skip / 198 pass 4 known | 190 pass 3 skip 2 known / 198 pass 4 known |
Totals: 18283 PASS, 206 KNOWN_ISSUE, 979 SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR.
Security profiles 2 and 3 pass in all 49 pairings (every station, everest
included, with every CSMS).

Every result other than PASS, with the evidence of each known issue, is listed per version in the CI job summary of the run (`make matrix`) and in `reports/results.json`; the known upstream defects behind the KNOWN_ISSUE results are in [tests/known-bugs.tsv](../tests/known-bugs.tsv), each tracked in an issue (index #45).

## OCPP 2.0.1

| Station ↓ / CSMS → | cbsigma v0.2.0 | chargetime v2.0 | citrineos v2.1.0 | everest 2026.10.1 | lorenzodonini v0.19.0 | mobilityhouse 2.2.0 | ocppkit 0.9.0 | seanlee v0.9.1 |
|---|---|---|---|---|---|---|---|---|
| cbsigma v0.2.0 | 299 pass 1 skip / 342 pass | 289 pass 2 skip 9 known / 338 pass 4 known | 185 pass 79 skip 36 known / 295 pass 20 skip 27 known | 1 skip / — | 236 pass 3 skip 61 known / 269 pass 73 known | 299 pass 1 skip / 336 pass 6 known | 365 pass 1 skip / 421 pass 3 known | 293 pass 3 skip 4 known / 340 pass 2 known |
| chargetime v2.0 | 288 pass 3 skip 9 known / 337 pass 1 skip 4 known | 287 pass 3 skip 10 known / 337 pass 1 skip 4 known | 179 pass 79 skip 42 known / 294 pass 21 skip 27 known | 1 skip / — | 226 pass 4 skip 70 known / 266 pass 1 skip 75 known | 288 pass 2 skip 10 known / 335 pass 1 skip 6 known | 350 pass 2 skip 14 known / 417 pass 1 skip 6 known | 285 pass 4 skip 11 known / 337 pass 1 skip 4 known |
| citrineos v2.1.0 | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — |
| everest 2026.10.1 | 268 pass 1 skip 31 known / 342 pass | 258 pass 2 skip 40 known / 338 pass 4 known | 182 pass 79 skip 39 known / 295 pass 20 skip 27 known | 1 skip / — | 234 pass 3 skip 63 known / 270 pass 72 known | 260 pass 1 skip 39 known / 336 pass 6 known | 331 pass 1 skip 34 known / 421 pass 3 known | 262 pass 3 skip 35 known / 340 pass 2 known |
| lorenzodonini v0.19.0 | 206 pass 1 skip 93 known / 295 pass 47 known | 203 pass 2 skip 95 known / 294 pass 48 known | 154 pass 79 skip 67 known / 254 pass 20 skip 68 known | 1 skip / — | 204 pass 3 skip 93 known / 270 pass 72 known | 206 pass 1 skip 93 known / 289 pass 53 known | 266 pass 1 skip 99 known / 373 pass 51 known | 202 pass 3 skip 95 known / 293 pass 49 known |
| mobilityhouse 2.2.0 | 288 pass 1 skip 11 known / 342 pass | 287 pass 1 skip 12 known / 338 pass 4 known | 181 pass 78 skip 41 known / 295 pass 20 skip 27 known | 1 skip / — | 225 pass 3 skip 72 known / 269 pass 73 known | 289 pass 11 known / 336 pass 6 known | 350 pass 16 known / 421 pass 3 known | 284 pass 3 skip 13 known / 340 pass 2 known |
| ocppkit 0.9.0 | 359 pass 2 skip 3 known / 424 pass | 293 pass 2 skip 69 known / 338 pass 86 known | 223 pass 103 skip 38 known / 363 pass 26 skip 35 known | 1 skip / — | 294 pass 4 skip 66 known / 346 pass 78 known | 360 pass 1 skip 3 known / 415 pass 9 known | 360 pass 1 skip 3 known / 421 pass 3 known | 355 pass 4 skip 5 known / 420 pass 4 known |
| seanlee v0.9.1 | 297 pass 1 skip 2 known / 340 pass 2 known | 289 pass 2 skip 9 known / 338 pass 4 known | 185 pass 79 skip 36 known / 295 pass 20 skip 27 known | 1 skip / — | 234 pass 3 skip 63 known / 269 pass 73 known | 297 pass 1 skip 2 known / 336 pass 6 known | 362 pass 1 skip 3 known / 421 pass 3 known | 293 pass 3 skip 4 known / 340 pass 2 known |
Totals: 29691 PASS, 2864 KNOWN_ISSUE, 828 SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR.
Security profiles 2 and 3 pass in all 49 pairings.

Every result other than PASS, with the evidence of each known issue, is listed per version in the CI job summary of the run (`make matrix`) and in `reports/results.json`; the known upstream defects behind the KNOWN_ISSUE results are in [tests/known-bugs.tsv](../tests/known-bugs.tsv), each tracked in an issue (index #45).

With compression, the first CALL of a connection to or from the chargetime
2.0.1 adapter works (BootNotification passes); the second message in the
direction of the defect cannot be decompressed and the connection closes.
Without `--compression` no station offers it, so every other 2.0.1 test is
unaffected (before contract 0.5 the mobilityhouse station always offered
it, and 34 tests against the chargetime CSMS were KNOWN_ISSUE).

## OCPP 2.1

`mobilityhouse`, `cbsigma`, `ocppkit` and `seanlee` declare 2.1 in both roles,
`everest` as a station and `citrineos` as a CSMS: the pinned releases of
Java-OCA-OCPP (v2.0) and ocpp-go (v0.19.0) have no 2.1, so every pairing
with them is one `v21.pairing` SKIP_UNSUPPORTED. Every 2.1 pairing of two
different adapters joins two independent 2.1 implementations: 5 stations
with 5 CSMSs.

| Station ↓ / CSMS → | cbsigma v0.2.0 | chargetime v2.0 | citrineos v2.1.0 | everest 2026.10.1 | lorenzodonini v0.19.0 | mobilityhouse 2.2.0 | ocppkit 0.9.0 | seanlee v0.9.1 |
|---|---|---|---|---|---|---|---|---|
| cbsigma v0.2.0 | 502 pass 1 skip / 496 pass | 1 skip / — | 234 pass 203 skip 66 known / 245 pass 167 skip 84 known | 1 skip / — | 1 skip / — | 495 pass 5 skip 3 known / 427 pass 1 skip 68 known | 587 pass 1 skip / 595 pass 3 known | 492 pass 7 skip 4 known / 493 pass 1 skip 2 known |
| chargetime v2.0 | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — |
| citrineos v2.1.0 | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — |
| everest 2026.10.1 | 426 pass 13 skip 62 known / 492 pass 4 skip | 1 skip / — | 231 pass 203 skip 69 known / 245 pass 167 skip 84 known | 1 skip / — | 1 skip / — | 423 pass 13 skip 65 known / 424 pass 4 skip 68 known | 504 pass 16 skip 66 known / 590 pass 5 skip 3 known | 420 pass 15 skip 66 known / 490 pass 4 skip 2 known |
| lorenzodonini v0.19.0 | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — | 1 skip / — |
| mobilityhouse 2.2.0 | 397 pass 10 skip 96 known / 485 pass 1 skip 10 known | 1 skip / — | 202 pass 202 skip 99 known / 245 pass 167 skip 84 known | 1 skip / — | 1 skip / — | 398 pass 9 skip 96 known / 427 pass 1 skip 68 known | 474 pass 11 skip 103 known / 584 pass 1 skip 13 known | 393 pass 12 skip 98 known / 483 pass 1 skip 12 known |
| ocppkit 0.9.0 | 581 pass 2 skip 3 known / 598 pass | 1 skip / — | 274 pass 244 skip 68 known / 311 pass 191 skip 96 known | 1 skip / — | 1 skip / — | 574 pass 6 skip 6 known / 524 pass 1 skip 73 known | 582 pass 1 skip 3 known / 595 pass 3 known | 572 pass 9 skip 5 known / 593 pass 1 skip 4 known |
| seanlee v0.9.1 | 496 pass 5 skip 2 known / 493 pass 1 skip 2 known | 1 skip / — | 234 pass 203 skip 66 known / 245 pass 167 skip 84 known | 1 skip / — | 1 skip / — | 493 pass 5 skip 5 known / 427 pass 1 skip 68 known | 579 pass 6 skip 3 known / 594 pass 1 skip 3 known | 492 pass 7 skip 4 known / 493 pass 1 skip 2 known |
Totals: 22649 PASS, 1894 KNOWN_ISSUE, 2136 SKIP_UNSUPPORTED, 0 FAIL, 0 INFRA_ERROR.
`v21.tls.profile2` and `v21.tls.profile3` pass for the five stations with
the five CSMSs (mobilityhouse, citrineos, cbsigma, ocppkit, seanlee);
`v21.compression` passes for the mobilityhouse and ocppkit stations with the
mobilityhouse, citrineos and ocppkit CSMSs (everest and cbsigma cannot offer
compression, seanlee negotiates none). `v21.send.notify-periodic-event-stream` and
`v21.rpc.call-result-error` (from each end) pass in the four pairings of
cbsigma and ocppkit: between two independent implementations in both
directions, and each with itself.

Every result other than PASS, with the evidence of each known issue, is listed per version in the CI job summary of the run (`make matrix`) and in `reports/results.json`; the known upstream defects behind the KNOWN_ISSUE results are in [tests/known-bugs.tsv](../tests/known-bugs.tsv), each tracked in an issue (index #45).

Every smoke test ([scripts/smoke.sh](../scripts/smoke.sh)) passes in the
same CI run, for the eight adapters on both architectures: the container
contract, security profiles 2 and 3 with RSA and ECDSA keys and what must
not connect, compression, the opening and closing handshakes, framing,
error handling, CALL ordering and timeouts, offline behaviour, reconnects,
certificate rotation and, for ocppkit, the Local Controller. A listed
upstream defect is reported as known; one that no longer shows fails.

### What a PASS means

The sender's result document is the answer the fixture defines (every field
of the fixture's answer is there with an equal value; `"${now}"` is a date
and time), the request on the wire keeps every field of the sample, and
both ends report the CALL in their events: `call-sent` and `call-result` at
the sender, `call-received` with the request and `call-answered` with the
fixture's answer at the receiver, with the same message id where both
adapters expose it. Interoperability between two references says nothing
about conformance to the specification.

### Observations that are not failures

- Java-OCA-OCPP writes date-times with milliseconds
  (`2026-01-01T10:00:00.000Z`), decimals as `11000.0`, and adds
  `numberPhases: 3`, the default of the field, to a charging schedule
  period that has none. The other end reads all of them; the tests compare
  date-times and numbers by value.
- mobilityhouse writes the decimals of the SetChargingProfile and
  RemoteStartTransaction requests and of the GetCompositeSchedule response
  it sends with one fraction digit (`ocpp.messages._DecimalEncoder`). The
  fixture's limits are whole numbers, so the tests do not exercise it.

## Local Controller (contract 0.8)

`ocppkit` is the only reference with a Local Controller (ocpp-kit's
`transport::LocalController`, OCPP 2.0.1 and 2.1 Part 4 chapter 6), so the
self-tests run it as a star: each station through it to the ocppkit CSMS,
and each CSMS behind it with the ocppkit station (13 relayed pairings in
2.0.1, 9 in 2.1; 1.6 has no Local Controller). Each runs every sample of
both ends (`v<version>.lc.from-station.*`, `.lc.from-csms.*`, in 2.1 the
SEND where both ends declare it), and checks that the CSMS sees the
station's identity (`lc.connect`), that every CALL that passed was relayed
in its direction (`lc.relayed`), that a close propagates from the station to
the CSMS and from the CSMS to the station (`lc.close-from-station`,
`lc.close-from-csms`), and that a station is refused when there is no CSMS
(`lc.no-upstream`). Same run as the tables above: 3607 relayed results, 3257 PASS, 246 KNOWN_ISSUE, 104
SKIP_UNSUPPORTED, 0 FAIL; the connect, relayed, close and no-upstream
tests pass in all 22 pairings, and `v21.lc.send.notify-periodic-event-stream`
passes between cbsigma and ocppkit and with ocppkit itself. The smoke test
adds security profiles 2 and 3 on both legs. One controller is one
implementation: the role is tested against every station and CSMS, not yet
between two controllers (PLAN.md).

| OCPP 2.0.1 | Station → | CSMS | Station-initiated | CSMS-initiated |
|---|---|---|---|---|
| | cbsigma | ocppkit | 66 pass | 81 pass 1 known |
| | chargetime | ocppkit | 62 pass 4 known | 80 pass 2 known |
| | everest | ocppkit | 63 pass 3 known | 81 pass 1 known |
| | lorenzodonini | ocppkit | 60 pass 6 known | 77 pass 5 known |
| | mobilityhouse | ocppkit | 61 pass 5 known | 81 pass 1 known |
| | ocppkit | ocppkit | 65 pass 1 known | 81 pass 1 known |
| | seanlee | ocppkit | 65 pass 1 known | 81 pass 1 known |
| | ocppkit | cbsigma | 65 pass 1 known | 82 pass |
| | ocppkit | chargetime | 7 pass 59 known | 82 known |
| | ocppkit | citrineos | 39 pass 24 skip 3 known | 68 pass 6 skip 8 known |
| | ocppkit | lorenzodonini | 63 pass 3 known | 76 pass 6 known |
| | ocppkit | mobilityhouse | 65 pass 1 known | 79 pass 3 known |
| | ocppkit | seanlee | 64 pass 2 known | 80 pass 2 known |

| OCPP 2.1 | Station → | CSMS | Station-initiated | CSMS-initiated |
|---|---|---|---|---|
| | cbsigma | ocppkit | 85 pass | 101 pass 1 known |
| | everest | ocppkit | 78 pass 3 skip 4 known | 100 pass 1 skip 1 known |
| | mobilityhouse | ocppkit | 76 pass 2 skip 7 known | 101 pass 1 known |
| | ocppkit | ocppkit | 84 pass 1 known | 101 pass 1 known |
| | seanlee | ocppkit | 83 pass 1 skip 1 known | 101 pass 1 known |
| | ocppkit | cbsigma | 84 pass 1 known | 102 pass |
| | ocppkit | citrineos | 41 pass 41 skip 3 known | 66 pass 24 skip 12 known |
| | ocppkit | mobilityhouse | 83 pass 1 skip 1 known | 97 pass 5 known |
| | ocppkit | seanlee | 82 pass 1 skip 2 known | 100 pass 2 known |

The known issues are the defects of the direct pairings (below), and one
that only the controller shows: OCPP 2.x Part 4 §3.4 requires a Local
Controller to support permessage-deflate, and ocpp-kit's offers it on the
CSMS leg, which the chargetime 2.0.1 CSMS accepts with its compression
defect (it keeps its compression context although it announces
`server_no_context_takeover`): the first CALL through the controller passes,
and every later message from that CSMS cannot be decompressed
(`chargetime:server@ocppkit` in tests/known-bugs.tsv). The citrineos skips
are the actions it does not declare.

## Known upstream defects

The upstream defects behind every KNOWN_ISSUE result are in
[tests/known-bugs.tsv](../tests/known-bugs.tsv): the adapter, role and
upstream version it applies to, the tests it explains, a permalink to the
upstream source as evidence, and the issue that tracks it here (index
#45, with the upstream issue and pull request where filed). The self-tests
and the smoke tests fail on an entry that no longer reproduces.

