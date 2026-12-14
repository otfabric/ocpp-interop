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
| Errors: NotImplemented from both ends (a copy of the fixture without one answer per side), the fixture's CALLERROR answers, a request the upstream refuses, timeouts from both ends | tested | tested | tested (NotImplemented: known upstream bug) |
| Tariffs (2.1): SetDefaultTariff, GetTariffs, ClearTariffs | — | — | tested |
| DER control (2.1): SetDERControl, GetDERControl, ClearDERControl, NotifyDERAlarm, NotifyDERStartStop, ReportDERControl | — | — | tested |
| Periodic event streams (2.1): OpenPeriodicEventStream, ClosePeriodicEventStream, GetPeriodicEventStream, AdjustPeriodicEventStream | — | — | tested |
| Battery swap (2.1): RequestBatterySwap; BatterySwap | — | — | tested (BatterySwap from the everest station; the mobilityhouse station cannot send it, upstream defect) |
| Payment and settlement (2.1): NotifySettlement, VatNumberValidation, NotifyWebPaymentStarted, ChangeTransactionTariff | — | — | tested |
| Priority and dynamic charging (2.1): UsePriorityCharging, NotifyPriorityCharging, UpdateDynamicSchedule, PullDynamicScheduleUpdate, NotifyAllowedEnergyTransfer, AFRRSignal | — | — | tested |
| Security profile 1 (Basic): accepted, no credentials, wrong password | tested | tested | tested (no credentials: not with the ocppkit station, which always sends them) |
| Security profiles 2 and 3 (TLS, RSA and ECDSA keys): accepted, CALLs from both ends; refused: wrong password, client certificate of another identity, from another CA, or none, server certificate from another CA or for another host name, `ws://` to a TLS server | tested | tested | tested |
| Compression (permessage-deflate): the CSMS accepts it, the station offers it only with `--compression`, CALLs from both ends | tested | tested (chargetime: known upstream defects) | tested |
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
| in the baseline | 104 (61 %) | 303 (47 %) | 407 (20 %) |
| with the full fixture | 169 (100 %) | 640 (100 %) | 1954 (100 %) |
| Request enumeration values | 254 | 532 | 977 |
| in the baseline | 25 (9 %) | 67 (12 %) | 69 (7 %) |
| with the full fixture | 41 (16 %) | 110 (20 %) | 169 (17 %) |
| with the enums fixtures | 254 (100 %) | 532 (100 %) | 977 (100 %) |
| Response fields | 65 | 281 | 583 |
| decided by a derived answer (below) | 13 | 48 | 48 |
| in the baseline | 35 (53 %) | 77 (27 %) | 125 (21 %) |
| with the full fixture | 52 (all but the derived ones) | 233 (all but the derived ones) | 535 (all but the derived ones) |
| Response enumeration values | 89 | 213 | 348 |
| in the baseline | 25 (28 %) | 45 (21 %) | 65 (18 %) |
| with the enums fixtures | 79 (all but those of derived fields) | 172 (all but those of derived fields) | 314 (all but those of derived fields) |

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
