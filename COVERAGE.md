# Coverage

What the self-tests exercise, by category and version. Kept in step with
[scripts/smoke.sh](scripts/smoke.sh) and [scripts/interop.sh](scripts/interop.sh);
the results are in [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md). OCPP 2.1 is
tested with `mobilityhouse`, `cbsigma`, `ocppkit` and `seanlee` (both roles), `everest`
(a station) and `citrineos` (a CSMS), the adapters whose pinned upstream
releases have it.
`citrineos` answers as CitrineOS does: it takes part in a category only
with the actions it declares
([adapters/citrineos/README.md](adapters/citrineos/README.md)).

| Category | 1.6J | 2.0.1 | 2.1 |
|---|---|---|---|
| Connectivity: identity in the path, unknown identity refused, `client run` and one-shot clients, close seen by the CSMS, lost connection, handshake that fails | tested | tested | tested |
| Provisioning: BootNotification, Heartbeat, StatusNotification | tested | tested | tested |
| Authorization: accepted, blocked and unknown tokens (derived answers) | tested | tested | tested |
| Transactions: StartTransaction (derived), StopTransaction (1.6); TransactionEvent Started, Updated, Ended (2.x) | tested | tested | tested |
| Meter values | tested | tested | tested |
| Remote commands, from the CSMS: RemoteStart/StopTransaction (1.6) or RequestStart/StopTransaction (2.x), Reset, UnlockConnector, ChangeAvailability, TriggerMessage, ClearCache | tested | tested | tested |
| Configuration (1.6): GetConfiguration (derived, known and unknown keys), ChangeConfiguration | tested | — | — |
| Device model (2.x): GetVariables and SetVariables (derived: unknown component, unknown variable, case-insensitive names, read-only), GetBaseReport, NotifyReport, NotifyEvent | — | tested | tested |
| Smart charging: SetChargingProfile (TxDefaultProfile), ClearChargingProfile, GetCompositeSchedule; GetChargingProfiles, ReportChargingProfiles, NotifyChargingLimit, ClearedChargingLimit, NotifyEVChargingNeeds, NotifyEVChargingSchedule (2.x) | tested | tested (GetCompositeSchedule with lorenzodonini: known upstream bug) | tested |
| Reservations, local authorization list: ReserveNow, CancelReservation, ReservationStatusUpdate (2.x), GetLocalListVersion, SendLocalList | tested | tested | tested |
| Firmware and diagnostics: UpdateFirmware, GetDiagnostics and their status notifications (1.6); FirmwareStatusNotification, LogStatusNotification (2.x) | tested | tested | tested |
| Security events: SecurityEventNotification | tested | tested | tested |
| Certificates: SignCertificate, CertificateSigned, InstallCertificate, DeleteCertificate, GetInstalledCertificateIds (1.6 Security Whitepaper, 2.x); GetCertificateStatus, Get15118EVCertificate (2.x); GetCertificateChainStatus (2.1) | tested | tested | tested |
| Logs and secure firmware: GetLog, LogStatusNotification, SignedUpdateFirmware, SignedFirmwareStatusNotification, ExtendedTriggerMessage (1.6); GetLog, UpdateFirmware, PublishFirmware, UnpublishFirmware, PublishFirmwareStatusNotification (2.x) | tested | tested | tested |
| Monitoring (2.x): SetVariableMonitoring, ClearVariableMonitoring, SetMonitoringBase, SetMonitoringLevel, GetMonitoringReport, NotifyMonitoringReport | — | tested | tested |
| Display messages and customer information (2.x): SetDisplayMessage, GetDisplayMessages, ClearDisplayMessage, NotifyDisplayMessages, CustomerInformation, NotifyCustomerInformation | — | tested | tested |
| Provisioning beyond the basics (2.x): GetReport, SetNetworkProfile, GetTransactionStatus, CostUpdated | — | tested | tested |
| Data transfer, from both ends | tested | tested | tested |
| Identities at the edges: 48 characters, and every other character of the identifierString set (`*-_=+\|@.`, `\|` percent-encoded in the URL), with and without HTTP Basic authentication | tested | tested | tested |
| Reconnection under the same identity, after a close and after a connection lost without one (station process killed); the CSMS reports the loss | tested | tested | tested |
| A station that re-dials by itself (`client.reconnect`), its process kept: after a CSMS restart and after a 20 s network partition (packets dropped), CALLs from both ends within 90 s | tested where the upstream reconnects | tested where the upstream reconnects | tested where the upstream reconnects |
| Duplicate identities (robustness, not conformance: OCPP leaves the policy open): the server's declared policy (`replace`, `reject-new`, `allow-both`) with a second connection, also while the first is cut off without a close; the cleanup of a replaced connection does not take the new one down; a wrong password under the identity never evicts the authenticated station | tested where declared | tested where declared | tested where declared |
| Authorization and local list edges (fixtures, both roles): the longest id token of each version (20, 36, 255 characters) in Authorize and in the local list; a differential update with every idTagInfo/idTokenInfo field at its maximum length and a removal (an entry without info); a full update with no entries; list version 2147483647. Answers by the idTokens table | tested | tested | tested |
| Transaction and meter value edges (fixtures, both roles): 1.6 StartTransaction and StopTransaction at integer bounds, StopTransaction without its optional fields and with transactionData; 2.x TransactionEvent Started/Updated/Ended offline, at `seqNo` 0 and 2147483647, with the longest transaction id and token; MeterValues for connector or EVSE 0; sampled values of 0, negative, six decimals and 2147483647, multipliers below and above zero, signed meter values at their maximum lengths; timestamps with fractional seconds | tested | tested | tested |
| Smart charging edges (fixtures, both roles): TxProfile, recurring station maximum and relative TxDefaultProfile; profile id and stack level 2147483647; 1024 periods (2.x, the schemas' maximum; one schedule, Part 2 K01.FR.34), limits of 0 and of 0.1 A (1.6 `multipleOf`); ClearChargingProfile without and with criteria; GetCompositeSchedule for EVSE or connector 0; GetChargingProfiles with all limit sources; in 2.1 phases, discharge limits, V2X curves and limitAtSoC at their schema bounds | tested | tested | tested |
| Firmware and diagnostics edges (fixtures, both roles): locations at the schema's maximum length and URIs with an IPv6 literal, port, percent-encoding and query; signed firmware updates with `signingCertificate` (5500) and `signature` (800) at their maxima; GetLog minimal and longest; retries and intervals of 0; request ids of 0 and 2147483647; PublishFirmware and its status with several locations (2.x); `statusInfo` at its maxima (2.1). Not covered: downloading, installing or uploading anything | tested | tested | tested |
| Reservation and availability edges (fixtures, both roles): ReserveNow for any connector or EVSE with reservation id 2147483647 and the longest tokens; CancelReservation and ReservationStatusUpdate at that id; ChangeAvailability of the whole station and of one connector; StatusNotification for connector 0 with every 1.6 string at its maximum length, and for EVSE and connector 2147483647 in 2.x. Not covered: what a station does with a reservation or an availability change | tested | tested | tested |
| Boot and heartbeat edges (fixtures, both roles): BootNotification with every field at its maximum length in characters, outside ASCII (byte-counted limits fail), and with only the required fields; in 2.x `customData` at every level with vendor properties of every JSON type, in BootNotification and Heartbeat. Not covered: heartbeat intervals, and what a CSMS does before a boot is accepted | tested | tested | tested |
| DataTransfer and TriggerMessage edges (fixtures, both roles): DataTransfer from both ends with `vendorId` and `messageId` at their maxima, only a `vendorId`, `data` as a string with every JSON escape, NUL and a character outside the BMP, and in 2.x as an object, array, number and null; TriggerMessage for connector or EVSE 0, ids 2147483647, an EVSE alone, and the 2.1 CustomTrigger | tested | tested | tested |
| Remote start and stop edges (fixtures, both roles): a start with only the token and no connector or EVSE; a start with the longest tokens and a TxProfile; an empty NoAuthorization token (2.x); `remoteStartId` 0 and 2147483647; EVSE 1, the 2.1 minimum; stops for transaction id 2147483647 (1.6) and of 36 characters (2.x). Not covered: whether a transaction starts or stops | tested | tested | tested |
| Reset and configuration edges (fixtures, both roles): GetConfiguration of every key and of keys in other case, read-only and unknown (50 characters); ChangeConfiguration with key and value at their maxima; GetVariables and SetVariables with an item for every status of the fixture derivation (case-insensitive names, Actual, Target and MinSet attributes, read-only, unknown variable and component, maximum lengths, an empty value); Reset OnIdle of one EVSE. Not covered: whether a station resets | tested | tested | tested |
| Certificate management and ISO 15118 edges (fixtures, both roles): CertificateSigned, InstallCertificate and SignCertificate at their maximum lengths; DeleteCertificate with SHA512 hashes and the longest and shortest serial numbers; in 2.x GetInstalledCertificateIds without a type, GetCertificateStatus with the longest responder URL, Get15118EVCertificate at its maxima, Authorize with a contract certificate and four certificate hashes, NotifyEVChargingNeeds at the SoC bounds; in 2.1 GetCertificateChainStatus at its maxima and SignCertificate with `hashRootCertificate`. Not covered: certificate validation, OCSP and EXI | tested | tested | tested |
| 2.1 bidirectional and DER edges (fixtures, both roles): SetDERControl with every control object and 10-point curves, ReportDERControl with 24 curves, NotifyDERStartStop superseding 24 controls, NotifyDERAlarm at its maxima, ClearDERControl and GetDERControl without filters, NotifyAllowedEnergyTransfer with every mode including the BPT ones; charging profile discharge limits and V2X curves (above). Not covered: any power flow | — | — | tested |
| Local controller edges (2.x, `ocppkit`): every fixture sample through the controller; messages of 60, 66 and 120 KiB from both ends; CALLs crossing; the edge identities connected beside the first, each with its own upstream connection; CALLs routed by identity | — | tested | tested |
| Offline and retry (smoke, both roles): a connection lost with a CALL in flight, a CALL with no connection, three CALLs while away, a CALL answered with a CALLERROR. Judged: every `call` returns within its timeout and reports only answers the peer gave; a CSMS's CALL to a station that is away answers `not-connected`; a CALLERROR comes back as `call-error` with its code; no CALL ID reused on a connection (OCPP-J 1.6 §4.1.3, 2.x Part 4 §4.1.4); a station declaring `client.reconnect` comes back. Recorded: whether a lost or offline CALL is sent again or queued, in what order, retries after a CALLERROR, the reconnect delay. Not judged: transaction message attempts and intervals (2.x Part 2) | tested | tested | tested |
| Error handling and malformed frames (smoke, both roles). Judged: every CALLERROR code of the version comes back through `call` with its description (non-ASCII) and nested details, and one with an empty description and details; an unknown action is answered NotImplemented (OCPP-J 1.6 §4.2.3, 2.x Part 4 §4.3); a corrupt CALL whose ID can be read (no payload, an action that is not a string) gets a CALLERROR with that ID; in 2.x a frame whose ID cannot be read (not JSON, not an array, an empty array) gets a CALLERROR with ID `-1` and one of an unknown message type is ignored (Part 4 §4.2.3, errata 1161 and 1163); every CALLERROR sent has one of the version's codes, spelled as that version spells it (1.6 FormationViolation and OccurenceConstraintViolation, 2.x FormatViolation and OccurrenceConstraintViolation), a description and an object of details; text that is not UTF-8 fails the connection (RFC 6455 §8.1). A peer that closes the connection where a response is required fails that case; the next case runs on a new connection (the station's with `client run --reconnect`), and without one every case left fails as not run where it is judged; every case reports a result. Recorded: the code for schema violations (a payload that is not an object, a missing required field, a wrong type, an unknown property), an ID of 37 characters or not a string, a binary frame, a CALLERROR code the version does not define, a CALLRESULT whose payload is an array, and whether the connection stays usable (robustness) | tested | tested | tested |
| Security profile and authentication edges (smoke). CSMS, at profiles 1 and 2 where declared, judged: valid credentials accepted, also with the scheme in lower case (RFC 7235 §2.1); refused: none, a wrong password, the password in other case, one character short or long, empty, no colon, another station's credentials or password (the user name is the identity and both are checked, A00.FR.204, .207), not base64, a Bearer token. Recorded: the user name in other case, two spaces after the scheme, two Authorization headers, valid credentials after failed attempts, and the HTTP status of every refusal. Station, judged: no Authorization header at profile 0; at profile 1 Basic with the identity and the fixture's password, also for the identity with every special character (sent as it is, percent-encoded in the URL) and its 16-character password, the minimum for profile 2; HTTP 401 ends `client` with connect-failed. Existing: unknown identity, profile 2 wrong password, profile 3 identity, CA, missing, expired, intermediate and renewed client certificates, TLS versions and suites, rotation | tested | tested | tested |
| WebSocket handshake and subprotocol selection (smoke). CSMS, judged: a valid handshake is upgraded with the right Sec-WebSocket-Accept, Upgrade and Connection and the version's subprotocol, also from a list, from two header lines, after an unknown one, with Upgrade and Connection in other case, a Connection token list and an unknown header (RFC 6455 §4.2); not upgraded: Sec-WebSocket-Version 8 or none, no or a short key, no Upgrade or Connection, POST, HTTP/1.0 (§4.2.1); offered only another version, an unknown or no subprotocol: never a subprotocol that was not offered, and no connection kept without one (OCPP-J 1.6 §3.1.2, 2.x Part 4 §3.2). Recorded: the subprotocol in upper case, Origin, no Host, a trailing slash, a query string, a percent-encoded identity, the status and Sec-WebSocket-Version of a version refusal. Station, judged: the request (GET, HTTP/1.1, Host, Upgrade, Connection, version 13, a 16-byte key), the version's subprotocol offered, the identity last in the path; a wrong Sec-WebSocket-Accept, no Upgrade, a subprotocol it did not offer or HTTP 200 fail the connection (§4.1). Recorded: a 101 without a subprotocol, a redirect | tested | tested | tested |
| WebSocket framing and the close handshake (smoke, both roles): a Close (with a code, a 123-byte reason, empty, 1001) is answered with a Close (§5.5.1); a frame masked the wrong way, RSV1 without permessage-deflate, RSV2 and reserved opcodes fail the connection (§5.1, §5.2). Recorded: close code 999 and a one-byte close payload, a continuation without a start, a Ping of 126 bytes, a fragmented Ping, a text frame inside a fragmented one, an empty text frame | tested | tested | tested |
| Certificate rotation (RFC 5280 §6; contract 0.9): one station process with `client run --reconnect` against a TLS CSMS on the host that, connection after connection, presents its certificate, an expired one, one of an untrusted CA, TLS 1.1 at most (refused), a renewed certificate and one of a new CA beside the old in `ca.crt` (accepted); the connections it completes are the controls. With profile 3: a renewed client certificate, and a CSMS with two station CAs (rollover) accepting a client certificate of each | tested | tested | tested |
| Security events: the SecurityEventNotifications a station sends after refusing an expired or untrusted CSMS certificate and TLS 1.1 (A00.FR.315 has it trigger InvalidTLSVersion; reporting it is in the Part 2 appendices, which the test does not have): recorded, not judged. Fixtures: SecurityEventNotification with InvalidTLSVersion, InvalidTLSCipherSuite, InvalidCsmsCertificate, and the longest type (50) and techInfo (255) | recorded | recorded | recorded |
| CALL ordering and timeouts (OCPP-J 1.6 §4.1.1, 2.x Part 4 §4.1.1), both roles, against a scripted peer (`scripts/ws-probe.py`): one CALL outstanding at a time with two concurrent `call`s (judged in 2.x, recorded in 1.6), each `call` with its own answer; after a timeout the next CALL is sent and answered; a late answer is not taken for the next CALL's; a CALLRESULT for an id never sent is ignored; crossing CALLs answered; two CALLs from the peer back to back (recorded). Between implementations: CALLs crossing, five rounds | tested | tested | tested |
| WebSocket edges, raw frames from the host (`scripts/ws-probe.py`, RFC 6455): Ping with data, empty and of 125 bytes answered with the same Pong, an unsolicited Pong ignored, a Ping between the frames of a fragmented CALL, masking, at both ends | tested | tested | tested |
| Message sizes: DataTransfer of 60, 66 and 120 KiB from both ends between implementations (16-bit and 64-bit WebSocket payload lengths); a CALL frame of exactly 131072 bytes (the 128 KiB of contract 0.9) to each end, raw and compressed | tested | tested | tested |
| Errors: NotImplemented from both ends (a copy of the fixture without one answer per side), the fixture's CALLERROR answers, a request the upstream refuses, timeouts from both ends | tested | tested | tested (NotImplemented: known upstream bug) |
| Tariffs (2.1): SetDefaultTariff, GetTariffs, ClearTariffs | — | — | tested |
| DER control (2.1): SetDERControl, GetDERControl, ClearDERControl, NotifyDERAlarm, NotifyDERStartStop, ReportDERControl | — | — | tested |
| Periodic event streams (2.1): OpenPeriodicEventStream, ClosePeriodicEventStream, GetPeriodicEventStream, AdjustPeriodicEventStream | — | — | tested |
| Battery swap (2.1): RequestBatterySwap; BatterySwap | — | — | tested (BatterySwap from the everest station; the mobilityhouse station cannot send it, upstream defect) |
| Payment and settlement (2.1): NotifySettlement, VatNumberValidation, NotifyWebPaymentStarted, ChangeTransactionTariff | — | — | tested |
| Priority and dynamic charging (2.1): UsePriorityCharging, NotifyPriorityCharging, UpdateDynamicSchedule, PullDynamicScheduleUpdate, NotifyAllowedEnergyTransfer, AFRRSignal | — | — | tested |
| Security profile 1 (Basic): accepted, no credentials, wrong password | tested | tested | tested (no credentials: not with the ocppkit station, which always sends them) |
| Security profiles 2 and 3 (TLS, RSA and ECDSA keys): accepted, CALLs from both ends; refused: wrong password, client certificate of another identity, from another CA, or none, server certificate from another CA or for another host name, `ws://` to a TLS server; certificate paths and periods: server and client certificates from an intermediate CA (accepted with the intermediate, the server's refused without it), expired and not yet valid certificates refused; TLS 1.0 and 1.1 refused by the server and by the station, each beside a TLS 1.2 control; cipher suites, each offered alone with TLS 1.2: A00.FR.318 for the CSMS (ECDSA and RSA certificates), A00.FR.319 for the station, the "[New]" ECDHE_RSA suites recorded (2.x; 1.6 recorded only, see docs/CONTAINER_CONTRACT.md) | tested | tested | tested |
| Compression (permessage-deflate): the CSMS accepts it, the station offers it only with `--compression`, CALLs from both ends; RFC 7692 negotiation with raw offers: plain, `client_max_window_bits`, no context takeover, `server_max_window_bits=10` (then inflated with that window), an unknown parameter (declined), a fallback offer; compressed CALLs with context takeover and an uncompressed one between; the station fails a response with an extension it did not offer or an unknown parameter, and honours `client_no_context_takeover` | tested | tested (chargetime: known upstream defects) | tested |
| SEND and CALLRESULTERROR (NotifyPeriodicEventStream as a SEND; an invalid CALLRESULT answered with a CALLRESULTERROR, from each end) | — | — | tested between cbsigma and ocppkit, in both roles and with themselves; the other references know the message types 2 to 4 only, or have no 2.1 |
| Local Controller (Part 4 chapter 6, contract 0.8): every sample of both ends relayed, the station's identity at the CSMS, close propagation in both directions, no CSMS (refused); each station through the controller to one CSMS, each CSMS behind it from one station; profiles 2 and 3 on both legs (smoke) | — | tested (ocpp-kit's controller) | tested (ocpp-kit's controller) |
| Every optional field (the full fixtures: every field of the OCA schema in every sample and fixed answer, strings at their maximum length), from both ends | tested | tested | tested |
| Every enumeration value (the enums fixtures: every value of every enumeration of the OCA schemas, in requests and fixed answers), from both ends | tested | tested | tested |
| Container contract: usage errors, exit codes, fixture validation, readiness, events, SIGTERM, health check, uid, licences | tested | tested | tested |

## Actions

Every action of every version has at least one sample in the baseline
fixture, and an answer from the role that receives it (docs/FIXTURES.md).
Actions that appear in a sample, and the actions each adapter declares
(mobilityhouse; the same for chargetime, lorenzodonini and the everest
station in 1.6 and 2.0.1; in 2.1 the everest station sends 35 and handles
54, docs/CAPABILITIES.md):

| | 1.6 | 2.0.1 | 2.1 |
|---|---|---|---|
| Actions of the version | 39 | 64 | 91 |
| In a sample (before: v0.2.0) | 39 (30) | 64 (27) | 91 (43) |
| Station sends / handles | 14 / 26 (11 / 19) | 25 / 40 (13 / 14) | 35 / 55 (18 / 23) |
| CSMS sends / handles | 26 / 14 (20 / 10) | 40 / 25 (15 / 12) | 55 / 36 (24 / 17) |
| Exchanged with a PASS between at least one pairing | 39 | 64 | 91 |

Every action is exchanged by at least one pairing; NotifyPeriodicEventStream,
a SEND, since v0.7.0 (cbsigma) and between two independent implementations
since v0.8.0 (cbsigma and ocppkit).

Exchanged, but not with every adapter: 2.0.1 GetCompositeSchedule fails
with lorenzodonini in either role (ocpp-go's response type does not have the
OCA structure; tests/known-bugs.tsv), and passes between mobilityhouse and
chargetime.

Every CALL is checked at both ends: the result document of the sender
against the fixture's answer, and the events of both (`call-sent`,
`call-received`, `call-answered`, `call-result`), with matching message
ids where both adapters expose them.

## Fields and enumeration values

The baseline samples send what an action needs. The full fixtures send
every field it may carry, and the enums fixtures, together, every value of
every enumeration (docs/FIXTURES.md); both are exchanged between every
pairing as the baseline is (test ids `<version>.full.…` and
`<version>.enums-<r>.…`). Fields of the OCA schemas, without `customData`,
counted by path with
[scripts/fixture-coverage.py](scripts/fixture-coverage.py):

| | 1.6 | 2.0.1 | 2.1 |
|---|---|---|---|
| Request fields | 169 | 640 | 1954 |
| in the baseline | 158 (93 %) | 421 (65 %) | 762 (38 %) |
| with the full fixture | 167 (all but 2, below) | 638 (all but 2, below) | 1952 (all but 2, below) |
| Request enumeration values | 254 | 532 | 977 |
| in the baseline | 64 (25 %) | 137 (25 %) | 152 (15 %) |
| with the full fixture | 92 (36 %) | 199 (37 %) | 273 (27 %) |
| with the enums fixtures | 252 (all but 2, below) | 527 (all but 5, below) | 969 (all but 8, below) |
| Response fields | 65 | 281 | 583 |
| decided by a derived answer (below) | 13 | 48 | 48 |
| in the baseline | 35 (53 %) | 77 (27 %) | 125 (21 %) |
| with the full fixture | 52 (all but the derived ones) | 233 (all but the derived ones) | 535 (all but the derived ones) |
| Response enumeration values | 89 | 213 | 348 |
| in the baseline | 25 (28 %) | 45 (21 %) | 65 (18 %) |
| with the enums fixtures | 79 (all but those of derived fields) | 172 (all but those of derived fields) | 314 (all but those of derived fields) |

In 1.6 the chargingProfile of RemoteStartTransaction is a TxProfile
(OCPP 1.6 §6.33) without `validFrom` and `validTo` (§7.8): the schema
allows the two fields and the purposes ChargePointMaxProfile and
TxDefaultProfile there, the specification does not, and no sample sends
them (docs/FIXTURES.md, "Rules of the specification text").
In 2.x the profile of RequestStartTransaction has no `transactionId`
(F01.FR.11), so no sample sends that field, and a ClearChargingProfile
does not name the purpose ChargingStationExternalConstraints (2.0.1 and
2.1) or LocalGeneration (2.1) (K10.FR.06), so no sample sends those
values. The profile of RequestStartTransaction is a TxProfile (F01.FR.09), so
the enums fixtures send no other purpose there (three values in 2.0.1,
five in 2.1), and a SetChargingProfile sets no
ChargingStationExternalConstraints profile (K01.FR.22) and no `phaseToUse`
(K01.FR.20: only for an EVSE with ACPhaseSwitchingSupported, which no
station of the self-tests reports); elsewhere a period with `phaseToUse`
has `numberPhases` 1 (K01.FR.19). A TxProfile needs
an EVSE > 0 and a transaction (K01.FR.16, K01.FR.03): the enums variants
of SetChargingProfile do not have both, and the TxProfile of
SetChargingProfile is in the baseline and full fixtures
(`setChargingProfileTx`).

A derived answer (docs/FIXTURES.md, "Answers") is computed by the adapter
from its request and the fixture's tables: `idTagInfo`/`idTokenInfo` of
Authorize and 1.6 StartTransaction, GetConfiguration, GetVariables and
SetVariables. Their other fields are in the payload the full and enums
fixtures merge into the derived answer. What a derivation decides beyond
`status` (the optional fields of `idTokenInfo`, for example) is not
exercised: a fixture cannot give it today.

## Not provided on purpose

- Grading conformance to the specification. That is the purpose of OCTT.
- Charging behaviour beyond the fixture's deterministic answers: a station
  that accepts a RemoteStartTransaction or a TriggerMessage does not then
  start a transaction or send the triggered message.
- Tests that need real charging hardware.
