# Fixtures

A fixture describes, for one OCPP version:

- the stations a CSMS accepts and the identity a station uses;
- how either end answers the CALLs it receives;
- named sample requests that tests can send.

Fixtures contain no assertions. Consumers decide what to check, using the
values in the fixture, which they read from the image with `print-fixture`.

## Location and validation

```text
fixtures/schema/ocpp-fixture.schema.json   the schema (draft 2020-12)
fixtures/v16/<name>/fixture.json           OCPP 1.6J
fixtures/v201/<name>/fixture.json          OCPP 2.0.1
fixtures/v21/<name>/fixture.json           OCPP 2.1
```

`make fixtures` validates each fixture against the schema, then checks the
cross-field rules (scripts/validate-fixtures.py):

- the name matches the directory, and the version directory matches
  `ocppVersion`;
- identities, id tokens, configuration keys, variables and EVSE IDs are
  unique;
- id tokens are at most 20 characters in 1.6, 36 in 2.0.1 and 255 in 2.1,
  and every 2.x token has a type;
- every answer is for an action the answering role actually receives in
  that version (for 2.1, the directions of OCPP 2.1 Edition 2, Part 2), and
  an action the version sends as a SEND (2.1: NotifyPeriodicEventStream) has
  no answer;
- an invalid answer (`invalidAnswers`) is in a 2.1 fixture, by the role
  that receives the action, and not for a SEND;
- every sample is sent by the role that sends that action;
- a derived answer names a table that fits the action and is not empty;
- a `baseline` fixture has a sample of every action of its version and an
  answer to every action that is not a SEND (a rule for this repository's
  baselines, which the adapters do not apply to the fixtures they load).

The adapters check a fixture when they load it, and exit 4 on a violation:
`mobilityhouse` with the schema and the code of scripts/validate-fixtures.py
itself, `chargetime` and `lorenzodonini` with a hand-written equivalent of
the rules for the versions they support (1.6 and 2.0.1; neither supports
2.1), and `citrineos` with the schema (Ajv, a dependency of CitrineOS) and
the rules of scripts/validate-fixtures.py written out in JavaScript. A
fixture with an answer the adapter cannot give (`callError` without the `fixtureCallErrors`
capability, or with a code that is not an OCPP-J error code) exits 5.

## Answers

`answers.csms` holds what a CSMS answers to station CALLs, and
`answers.station` holds what a station answers to CSMS CALLs. Each entry
takes one of three forms:

| Form | Meaning |
|---|---|
| `{"payload": {...}}` | Answer with this payload |
| `{"derived": "idTokens"}` | Authorize, StartTransaction: `idTagInfo` (1.6) or `idTokenInfo` (2.x) with the status the `idTokens` table gives. In 2.x a token matches by `idToken` and `type`. An unknown token is `Invalid`. A `payload` alongside it is merged in |
| `{"derived": "configuration"}` | GetConfiguration: the requested keys from `configuration`, or every key when none is requested. Keys compare case-insensitively (CiString50Type). Unknown keys go in `unknownKey`, which is left out when empty |
| `{"derived": "variables"}` | GetVariables and SetVariables: one result per requested component and variable, in the order of the request, from `variables` (see below) |
| `{"callError": {"code": ..., "description": ...}}` | Answer with this CALLERROR |

An action without an entry is answered with the CALLERROR `NotImplemented`.

The `citrineos` CSMS is the exception: CitrineOS answers every CALL itself.
It takes the stations, their passwords and 1.6 connectors, the id tokens and
the BootNotification answer's `interval` and `status` from the fixture, and
declares `fixtureAnswers: false`
([CAPABILITIES.md](CAPABILITIES.md#feature-keys)).

The string `"${now}"` in a payload is replaced with the current UTC time in
RFC 3339 format, in whole seconds (`2026-10-18T10:00:00Z`). It is the only
placeholder. An upstream may write it with milliseconds on the wire.

ChangeConfiguration does not change what GetConfiguration reports: 1.6
answers are fixed, apart from the derived ones.

### Invalid answers

`invalidAnswers` (OCPP 2.1 only) has the same two tables as `answers`, each
entry `{"payload": {...}}`: an answer that does not validate against the
action's response schema. An endpoint sends it as it is, in place of the
action's entry in `answers`, so that the peer answers it with a
CALLRESULTERROR ([CONTAINER_CONTRACT.md](CONTAINER_CONTRACT.md#ocpp-21-send-and-callresulterror)).
`make fixtures` cannot check that the payload is invalid (the OCA schemas
are not in this repository); the self-tests do. An adapter without the
feature `callResultError` refuses a fixture with `invalidAnswers` (exit 5).

`fixtures/v21/callresulterror` is the baseline with two: the CSMS answers
Heartbeat with `{"currentTime": 1}` and the station answers
GetTransactionStatus with `{"messagesInQueue": "yes"}`, both a
TypeConstraintViolation.

### Device model variables (2.x)

A `variables` entry is a component (`name`, optional `instance`), a
variable (`name`, optional `instance`), the `value` of its `Actual`
attribute and its `mutability`. Names and instances compare
case-insensitively. For each item of `getVariableData` or
`setVariableData`, the result echoes `component`, `variable` and, if the
request has one, `attributeType`, with `attributeStatus`:

| Status | When |
|---|---|
| `UnknownComponent` | no entry has that component |
| `UnknownVariable` | the component exists, but not with that variable |
| `NotSupportedAttributeType` | the request names an `attributeType` other than `Actual` |
| `Rejected` | GetVariables of a `WriteOnly` variable, SetVariables of a `ReadOnly` one |
| `Accepted` | otherwise; GetVariables adds `attributeValue`, the current value |

An accepted SetVariables changes the value that GetVariables reports, for
the lifetime of the process. Nothing else changes values.

## Baseline fixtures

`fixtures/v16/baseline`, `fixtures/v201/baseline` and `fixtures/v21/baseline`
describe the station `OT-FABRIC-TEST-001`, vendor `OTFabric`, model
`TestStation`. It has two connectors in 1.6, and two EVSEs with one connector
each in 2.x. Two copies of it, with passwords of their own, have identities
at the edges of what OCPP allows (CONTAINER_CONTRACT.md, "Identities, reconnection and
message sizes"): `OT-FABRIC-TEST-48-000000000000000000000000000048`, of 48
characters, and `OT-FABRIC-TEST*_=+|@.003`, whose password has 16
characters, the minimum OCPP requires for security profile 2 (as the OCA
*Security Operations Guide* v1.0, 5.3, reproduces it); the first station stays the
default identity. The id
tokens are one accepted, one blocked and one expired. In 2.x they are of type
ISO14443 and, as OCPP 2.x defines that type, a 7 byte UID in hexadecimal
(14 characters: `04A1B2C3D4E5F6`, `04B10C0ED00001`, `04E0B1D0000001`); before
v0.4.0 the blocked and expired tokens were not hexadecimal. A fourth,
accepted token is as long as the schema allows (20 characters in 1.6, 36
in 2.0.1, 255 in 2.1; in 2.x of type Central, with `additionalInfo` of the
maximum lengths). Authorization and the local list have edge samples:
`authorizeLongest` (that token), `sendLocalListDifferential` (an update of
it with every `idTagInfo`/`idTokenInfo` field, the longest `parentIdTag`,
`groupIdToken` and `personalMessage` content, and a removal: an entry
without `idTagInfo`/`idTokenInfo`), `sendLocalListFullEmpty` (a full update
with no entries: `[]` in 1.6, the list left out in 2.x, whose schema needs
at least one item when it is present) and `sendLocalListHighestVersion`
(version 2147483647, the largest 32-bit integer; the schemas set no bound).
Transactions and meter values have edge samples too. In 1.6:
`startTransactionEdges` (the longest token, `meterStart` 2147483647,
`reservationId` 0), `stopTransactionMinimal` (no `idTag`, no `reason`,
`meterStop` 0), `stopTransactionData` (`transactionData` with
Transaction.Begin and Transaction.End values) and `meterValuesEdges`
(connector 0, two meter values, a value of every shape: 0, negative, six
decimals, 2147483647, and SignedData). In 2.x: `transactionStartedEdges`
(offline, `seqNo` 0, a transaction id of 36 characters, the longest token,
`reservationId` and `remoteStartId` 0), `transactionUpdatedEdges` (`seqNo`
and `timeSpentCharging` 2147483647), `transactionEndedEdges` (offline,
EVCommunicationLost, Transaction.End values) and `meterValuesEdges` (EVSE
0). Their sampled values are 0, negative, 0.000001, 123456789.123456 and
2147483647, with negative and positive `multiplier`s, a `unit` of 20
characters and a `signedMeterValue` with every string at its maximum
length (`signedMeterData` 2500 characters in 2.0.1, 32768 in 2.1). In 2.1
`numberOfPhasesUsed` 0 and a `transactionLimit` at the bounds of `maxSoC`.
Timestamps carry fractional seconds. Smart charging has edge samples
too: `setChargingProfileTx` (a TxProfile for a transaction, profile id
2147483647, in 2.x `validFrom` and `validTo`, a `minChargingRate`, 48 periods in
1.6 and 1024 in 2.x, the schema's maximum, with a limit of 0 and with one
and three phases; in 2.x one schedule, as K01.FR.34 requires without a
NotifyEVChargingNeeds for the transaction),
`setChargingProfileRecurring` (the station maximum, Weekly in 1.6 and
Daily in 2.x, stack level 2147483647, in amperes, 0.1 A in 1.6, the
schema's `multipleOf`), `setChargingProfileRelative` (a relative
TxDefaultProfile without `startSchedule`), in 1.6 `clearChargingProfileAll` (no
criteria), `clearChargingProfileCriteria` (EVSE or connector 0, purpose
and stack level), `getCompositeScheduleEdges` (EVSE or connector 0, a week,
no rate unit) and, in 2.x, `getChargingProfilesEdges` (request id 0, three
profile ids) and `getChargingProfilesCriteriaEdges` (stack level 0 and all
four `chargingLimitSource`s, the maximum). In 2.1 the periods also reach
the schema's bounds: `numberPhases` 0 and 3,
discharge limits of 0 and below, V2X curves of 20 points, `limitAtSoC` at
0 and 100 and a `digestValue` of 88 characters. Firmware and diagnostics
have edge samples: locations of the schema's maximum length (512, 2000 in
2.1) and URIs with an IPv6 literal, a port, a percent-encoded path and a
query (`updateFirmwareEdges` and `getDiagnosticsEdges` in 1.6,
`updateFirmwareMinimal`, `getLogMinimal`); a signed firmware update with a
`signingCertificate` of 5500 characters (the test certificate repeated as a
PEM bundle, padded with newlines) and a `signature` of 800, the maxima
(`signedUpdateFirmwareLongest` in 1.6, `updateFirmwareLongest`);
`getLogLongest` (DiagnosticsLog, a window of one millisecond); retries and
intervals of 0 and request ids of 0 and 2147483647; in 2.x
`publishFirmwareLongest` (a checksum of 32 characters) and
`publishFirmwareStatusLocations` (three locations); in 2.1
`firmwareStatusInfo` and `logStatusInfo` with `statusInfo` at its maximum
lengths. Reservations and availability have edge samples: `reserveNowEdges`
(reservation id 2147483647, the longest token and parent or group token; in
1.6 connector 0, in 2.x no EVSE: any), `cancelReservationEdges`,
`reservationStatusUpdateEdges` (2.x, Removed), `changeAvailabilityStation`
(the whole station: connector 0 in 1.6, no EVSE in 2.x),
`changeAvailabilityConnector` (2.x, one connector of an EVSE) and a status
notification at the edges (1.6 `statusNotificationFault`: connector 0,
Faulted with OtherError, `info`, `vendorId` and `vendorErrorCode` at their
maximum lengths; 2.x `statusNotificationEdges`: EVSE and connector
2147483647, Unavailable). BootNotification has `bootLongest` (every field
at its maximum length, counted in characters: the values hold characters
outside ASCII, so a limit counted in bytes cuts them) and `bootMinimal`
(only the required fields, of one character); in 2.x also
`bootCustomData` and `heartbeatCustomData`: `customData` at every level
it is allowed, with a `vendorId` of 255 characters and vendor properties
of every JSON type, null included (the schemas allow any further property
in `customData`). DataTransfer has edge samples from both ends (the
CSMS's end with `FromCsms`): `dataTransferLongest` (`vendorId` 255 and
`messageId` 50 characters, and `data` a string with every JSON escape, a
NUL, a character outside the Basic Multilingual Plane and JSON text in
it), `dataTransferMinimal` (only a `vendorId` of one character) and, in
2.x, where `data` is untyped, `dataTransferObject` (nested, with every
JSON type, -2147483647, 1.5e300 and empty containers),
`dataTransferArray`, `dataTransferNumber` (0) and `dataTransferNull`
(`data` null, which the full fixture keeps). TriggerMessage: in 1.6 a status
notification of every connector (`triggerStatusAll`,
`extendedTriggerStatusAll`: no `connectorId`), ids 2147483647 (`triggerMeterValuesHighest`,
`triggerStatusConnector`), an EVSE without a connector
(`triggerMeterValuesEvse`) and in 2.1 `triggerCustom` (CustomTrigger with
a `customTrigger` of 50 characters). Remote start and stop: in 1.6
`remoteStartMinimal` (an `idTag` alone, no connector),
`remoteStartWithProfile` (the longest `idTag` and a relative TxProfile for
the transaction it starts, profile id 2147483647) and `remoteStopHighest`
(transaction id 2147483647); in 2.x `requestStartMinimal` (no EVSE,
`remoteStartId` 0, an empty `idToken` of type NoAuthorization: the schema
sets no minimum length), `requestStartWithProfile` (EVSE 1, the 2.1
schema's minimum, `remoteStartId` 2147483647, the longest token and group
token, a relative TxProfile) and `requestStopLongest` (a transaction id of
36 characters). Reset and configuration: in 1.6 `getConfigurationAll` (no
key: every key), `getConfigurationEdges` (a key in other case, a read-only
key and an unknown key of 50 characters, which goes in `unknownKey`) and
`changeConfigurationLongest` (a key of 50 and a value of 500 characters);
in 2.x `getVariablesEdges` and `setVariablesEdges`, one item for every
status of the derivation above (names in other case, an explicit Actual,
a Target or MinSet attribute, a read-only variable, an unknown variable and
an unknown component with an instance and an EVSE, names and instances of
50 characters, an `attributeValue` of 1000 characters, 2500 in 2.1, and an
empty one) and `resetOnIdleEvse` (OnIdle for one EVSE). No accepted
SetVariables among them: they change no value. Certificate management: `certificateSignedLongest`
(a `certificateChain` of 10000 characters), `installCertificateLongest`
(5500, 10000 in 2.1) and `signCertificateLongest` (a `csr` of 5500), each
the test certificate or CSR, repeated as a PEM bundle where it is a chain
and padded with newlines to the schema's maximum; `deleteCertificateLongest`
(SHA512 hashes of 128 and a serial number of 40 characters) and
`deleteCertificateShortSerial` (serial number `1`). In 2.x also
`getInstalledCertificateIdsAll` (no type: all), `getCertificateStatusLongest`
(an OCSP responder URL of 512, 2000 in 2.1, with an IPv6 literal and a
port), and ISO 15118: `get15118EVCertificateLongest` (Update, the
`iso15118SchemaVersion` of 50 and an `exiRequest` of 5600, 11000 in 2.1,
characters; in 2.1 eight `prioritizedEMAIDs` of 255 and
`maximumContractCertificateChains` 0), `authorizeIso15118` (an eMAID with
the contract certificate and four `iso15118CertificateHashData`, the
maximum) and `notifyEVChargingNeedsSoC` (DC, state of charge 0 and full
and bulk SoC 100, the bounds). In 2.1 `getCertificateChainStatusLongest`
(four requests of five URLs of 2000 characters, the maxima) and
`signCertificateHashRoot` (`hashRootCertificate`, `requestId` 0). The
bundles and padding are no certificates a strict parser takes as one.
OCPP 2.1 bidirectional charging and DER control: `setDERControlEdges` (a
default VoltVar control, `controlId` of 36 characters, curves of 10
points, the maximum, with negative values, priority 0, every control
object of the schema), `reportDERControlEdges` (24 curves, the maximum,
`tbc`, request id 0), `notifyDERStartStopSuperseded` (a stop superseding
24 controls), `notifyDERAlarmEdges` (an ended alarm with `extraInfo` of
200 characters), `clearDERControlDefaults` (all defaults),
`getDERControlAll` (no filter) and `notifyAllowedEnergyTransferAll` (every
energy transfer mode, the bidirectional ones included). Samples cover
provisioning, authorization, the transaction lifecycle, meter values,
remote start and stop, configuration or the device model, reset, triggers
and a TxDefault charging profile.

Each baseline fixture answers every action of its version that the
receiving role receives (the direction tables of
scripts/validate-fixtures.py), except a SEND, and has at least one sample of
every action, sent by the role that sends it: 39 actions in 1.6 (with the
Security Whitepaper messages), 64 in 2.0.1, 91 in 2.1 (one of them,
NotifyPeriodicEventStream, a SEND). Two actions have two samples in 1.6:
`securityEvent`/`securityEventMinimal` (SecurityEventNotification, with and
without the optional `techInfo`). SecurityEventNotification has four more
samples in every version: the events the OCA *Security Operations Guide*
names for TLS and certificates (`securityEventTlsVersion` InvalidTLSVersion,
`securityEventCipherSuite` InvalidTLSCipherSuite,
`securityEventCsmsCertificate` InvalidCsmsCertificate), and
`securityEventLongest`, a `type` of 50 and a `techInfo` of 255 characters,
the schemas' maximum lengths. To check the `NotImplemented` CALLERROR
from both ends, the self-tests use a copy of the baseline without one answer
on each side ([scripts/interop.sh](../scripts/interop.sh), `not_implemented`).

The certificate data is a throwaway test PKI, made once for these fixtures
with OpenSSL (EC P-256): a root CA `OTFabric Test Root CA` (serial 1001), a
station certificate `OT-FABRIC-TEST-001` it signed (serial 2001) and its
certificate signing request, a self-signed firmware signing certificate
(serial 3001), the base64 ECDSA signature of a test firmware image, an OCSP
response of the root CA for the station certificate (`good`), and the
`certificateHashData` of the certificates (SHA-256 of the issuer's name and
of its public key). The private keys were deleted after use and are in no
fixture. The EXI streams of Get15118EVCertificate are opaque base64 test
bytes, not ISO 15118 messages.

Every sample, every fixed answer and every derived answer for a sample
validates against the OCA JSON schemas of its version (1.6 including the
Security Whitepaper messages, 2.0.1, 2.1), as bundled with The Mobility
House ocpp 2.2.0. Its 2.1 schemas are identical to the OCA's
`OCPP-2.1_part3_JSON_schemas` of OCPP 2.1 Edition 2. The schemas are not part of this repository;
[scripts/validate-payloads.py](../scripts/validate-payloads.py) checks a
fixture against a copy of them:

```bash
python3 -m venv /tmp/oca && /tmp/oca/bin/pip install --index-url https://pypi.org/simple ocpp==2.2.0 jsonschema==4.26.0
schemas="$(/tmp/oca/bin/python -c 'import ocpp, os; print(os.path.dirname(ocpp.__file__))')"
/tmp/oca/bin/python scripts/validate-payloads.py "$schemas/v16/schemas" fixtures/v16/baseline/fixture.json
/tmp/oca/bin/python scripts/validate-payloads.py "$schemas/v201/schemas" fixtures/v201/baseline/fixture.json
/tmp/oca/bin/python scripts/validate-payloads.py "$schemas/v21/schemas" fixtures/v21/baseline/fixture.json
```

The 2.0.1 samples cover every action of the version: provisioning
(BootNotification, Heartbeat, StatusNotification, SetNetworkProfile),
authorization and the local list, the TransactionEvent lifecycle (Started,
Updated, Ended) and GetTransactionStatus, MeterValues, the device model
(NotifyReport, NotifyEvent, GetBaseReport, GetReport, GetVariables,
SetVariables) and monitoring, smart charging (including the EV's charging
needs and schedule, charging limits and reported profiles), reservations,
display messages, customer information, firmware and logs (including
publishing firmware), certificates (security and ISO 15118), CostUpdated,
DataTransfer from both ends and the remote commands.

The 2.1 baseline has every 2.0.1 sample and answer (all of them valid 2.1
payloads, except that a 2.1 monitor of NotifyMonitoringReport also has the
required `eventNotificationType`), and these OCPP 2.1 additions:

| Area | Station sends (CSMS answers) | CSMS sends (station answers) |
|---|---|---|
| Tariffs and cost | — | SetDefaultTariff, GetTariffs, ClearTariffs |
| DER control | NotifyDERAlarm, NotifyDERStartStop, ReportDERControl | SetDERControl, GetDERControl, ClearDERControl |
| Periodic event streams | OpenPeriodicEventStream, ClosePeriodicEventStream; NotifyPeriodicEventStream as a SEND (no answer) | GetPeriodicEventStream, AdjustPeriodicEventStream |
| Battery swap | BatterySwap | RequestBatterySwap |
| Payment and settlement | NotifySettlement, VatNumberValidation | NotifyWebPaymentStarted, ChangeTransactionTariff |
| Smart charging | NotifyPriorityCharging, PullDynamicScheduleUpdate | UsePriorityCharging, UpdateDynamicSchedule, NotifyAllowedEnergyTransfer, AFRRSignal |
| Certificates | GetCertificateChainStatus | — |

The answers are fixed: GetTariffs reports the tariff that SetDefaultTariff
installs, and GetPeriodicEventStream the stream that OpenPeriodicEventStream
opens, whatever happened before.

The station passwords (`OTFabricTestPass0001`, `OTFabricTestPass0002`,
`OTFabricPass0003`) are public test values. They exist so that security
profile 1 and 2 scenarios can run, and must never be used anywhere else.
They have 16 to 20 characters: Java-OCA-OCPP's 1.6 server accepts Basic
passwords of 16 to 20 bytes only.

## Rules of the specification text

The OCA JSON schemas do not express every rule of the specification on a
request. A sample that breaks one tests a peer on a message the
specification does not allow, so a refusal would be the right answer, and
the test would judge a correct peer wrong. Every request sample keeps them,
and [scripts/validate-fixtures.py](../scripts/validate-fixtures.py)
(`spec_errors`, run by `make validate`) checks them:

| Version | Rule | Source |
|---|---|---|
| 1.6 | `connectorId` of TriggerMessage and ExtendedTriggerMessage, when present, is > 0 | OCPP 1.6 §6.51; Security Whitepaper, ExtendedTriggerMessage |
| 1.6 | `transactionId` only on a TxProfile | OCPP 1.6 §7.8 |
| 1.6 | no `validFrom` or `validTo` on a TxProfile | OCPP 1.6 §7.8 |
| 1.6 | the `chargingProfile` of RemoteStartTransaction is a TxProfile | OCPP 1.6 §6.33 |
| 2.x | ClearChargingProfile has `chargingProfileId` or criteria (`stackLevel`, `evseId`, `chargingProfilePurpose`) | Part 2 K10.FR.02 |
| 2.x | GetChargingProfiles has `chargingProfileId`s or one of `stackLevel`, `chargingLimitSource`, `chargingProfilePurpose` | Part 2 K09.FR.03 |
| 2.x | a TriggerMessage of StatusNotification with an `evse` gives its `connectorId` | Part 2 F06.FR.13 |
| 2.x | an EVSE `id` is > 0 | the description of EVSEType in the schemas |
| 2.0.1 | `limit` and `minChargingRate` of a schedule have at most one digit fraction | the descriptions in the 2.0.1 schemas |
| 2.x | integers within a range the description gives ("Values: -3..3" of `amountMultiplier`, "Values: 1..3" of `phaseToUse`) | the descriptions in the schemas |
| 2.x | `transactionId` only on a TxProfile, and never in the profile of RequestStartTransaction | ChargingProfileType in Part 2; Part 2 F01.FR.11 |
| 2.x | a ClearChargingProfile does not name the purpose ChargingStationExternalConstraints (or, in 2.1, LocalGeneration) | Part 2 K10.FR.06 |
| 2.x | the profile of RequestStartTransaction is a TxProfile | Part 2 F01.FR.09 |
| 2.x | a schedule period with `phaseToUse` has `numberPhases` 1 | ChargingSchedulePeriodType.phaseToUse, "Used if numberPhases=1" |
| 2.x | no `phaseToUse` in a SetChargingProfile: no station of the harness reports `ACPhaseSwitchingSupported` | Part 2 K01.FR.20 |
| 2.x | a SetChargingProfile does not set the purpose ChargingStationExternalConstraints | Part 2 K01.FR.22 |
| 2.x | a TxProfile of SetChargingProfile has an `evseId` > 0 and the `transactionId` | Part 2 K01.FR.16, K01.FR.03 |
| 2.x | a ChargingStationMaxProfile is not Relative, and a Relative profile has no `startSchedule` | Part 2 K01.FR.38, K01.FR.41 |
| 2.x | a SetChargingProfile has one ChargingSchedule (the fixtures send no NotifyEVChargingNeeds for its transaction) | Part 2 K01.FR.34 |
| 2.1 | `startTimeOfDay` and `endTimeOfDay` are "hh:mm", `validFromDate` and `validToDate` a full date | Part 2 I07.FR.17; the descriptions in the 2.1 schemas ("Regex: ...") |
| 2.x | fields the schemas describe as Base64 (`signature`, `publicKey`, `signedMeterData`, `exiRequest`, `exiResponse`, `ocspResult`, in 2.1 `digestValue`, `priceScheduleSignature`) are Base64 | the descriptions in the schemas |

Three choices are ours, not the specification's. An `idToken` is empty
only of type NoAuthorization, which IdTokenType says is "left empty": the
schema allows an empty token of any type, but a generated variant of
another type gets a token, so that no peer is judged on a reading the text
does not settle. K10.FR.02 and K09.FR.03
say "either ... or" and can be read as exclusive or not: a sample sends one
of the two, valid under either reading, and the full and enums generators
keep the one the baseline sample gives. A StatusNotification trigger with
an EVSE but no connector is left out of 2.x rather than given a connector
that changes what it tests; `triggerStatusConnector` covers a connector.

A fourth choice: the generators give an `evseId`, `connectorId` or EVSE `id` they add the value 1,
an EVSE and connector of the fixture's station: the schemas allow any, but a
peer may refuse one its station does not have (ReserveNow). A reported
TxProfile with its `transactionId` has a baseline sample of its own
(`reportChargingProfilesTx`); a generated profile of another purpose has
no `transactionId`.

A fifth: a generated charging profile valid until the generated date-time
(2026-01-02T03:04:05Z) is valid until 2035-01-01T00:00:00Z instead. The
specification does not forbid an expired profile, but a CSMS may refuse to
send one (CitrineOS does), and a station would discard it.

Where the enums generator would vary a purpose these rules forbid
(ChargingStationExternalConstraints in SetChargingProfile, a TxProfile of
EVSE 0 or without a transaction, any purpose but TxProfile in
RequestStartTransaction), it sends TxDefaultProfile, or TxProfile in
RequestStartTransaction. Those values are still covered where the
specification allows them: in the station's reports and in
GetChargingProfiles.

## Full fixtures

`fixtures/v16/full`, `fixtures/v201/full` and `fixtures/v21/full` are the
baselines with every optional field of the OCA schemas present: in every
sample, and in every fixed answer. A baseline sample sends what an action
needs, and leaves out most of what it may carry (before the full fixtures,
the samples used 61 % of the request fields of 1.6, 47 % of 2.0.1 and 20 %
of 2.1, the answers 62 %, 32 % and 33 % of the response fields). Field names,
nested types, lists and number formats that only optional fields have were
never exchanged.

[scripts/gen-full-fixture.py](../scripts/gen-full-fixture.py) generates them
from the baseline and the OCA schemas of the version, deterministically. A
value the baseline gives is kept, so the stations, id tokens, EVSEs and
derived answers are the baseline's. A field the baseline leaves out gets a
value that the schema allows: a string as long as its `maxLength` (so that
strings at their maximum length are exchanged, up to 2.1 payloads of about
39 KB), a date-time, a URI, one value of an enumeration (chosen by the
field's path, so that different fields exercise different values), an
integer within its bounds, a decimal with a fraction (a multiple of
`multipleOf` where the schema has one), `true`, a list of `minItems` items
(at least one), a JSON object for a field without a type (2.x DataTransfer
`data`), Base64 for a field the schema describes as Base64. Of a list the
baseline gives, the first eight items are completed and only the first gets
strings at their `maxLength`; the others are kept as given, so that a sample
at a list's edge length (1024 schedule periods, ten signed meter values)
stays well within the 128 KiB that a `docker exec` argument may have. The
rules of the specification text (above) are kept. `customData`,
vendor-specific, is left out. A derived idTokens answer
(Authorize, 1.6 StartTransaction) gets a payload with every field but
`idTagInfo`/`idTokenInfo`, which the derivation decides; the other derived
answers are left as they are. The
values carry no meaning beyond their type: a full sample is not a charging
scenario.

Every sample and every fixed answer of the full fixtures uses every field
of its schema, and so does the payload of a derived answer, except the
fields the derivation decides (COVERAGE.md, "Fields and enumeration
values", counted with
[scripts/fixture-coverage.py](../scripts/fixture-coverage.py)). They
validate against the OCA schemas, as above:

```bash
for v in v16 v201 v21; do
  /tmp/oca/bin/python scripts/validate-payloads.py "$schemas/$v/schemas" fixtures/$v/full/fixture.json
done
```

To regenerate one after a change of the baseline (the OCA schema directory
of the version; go-ocpp's `schemas/ocpp16`, `ocpp201` and `ocpp21` are
verbatim OCA copies, and so are `$schemas/<version>/schemas` above for
2.0.1 and 2.1; the 1.6 MeterValues schema of The Mobility House adds the
unit `Hertz`, which the OCA's has not, so 1.6 is generated from the OCA
schemas):

```bash
scripts/gen-full-fixture.py v201 "$schemas/v201/schemas"
```

[scripts/interop.sh](../scripts/interop.sh) (`fixture_pass`) sends every
sample of the full fixture from both ends on a session of its own, with the
full fixture at both ends, and checks what it checks for the baseline: the
receiver reports every field it was sent, and the sender gets every field
of the answer. The test ids are those of the baseline with `full.` after
the version (`v201.full.from-station.boot`). A CSMS that answers by itself
(`fixtureAnswers: false`, citrineos) is held to the baseline's answers.
The images bake the full fixtures in, as every other one
(`print-fixture --version 2.0.1 full`).

## Enumeration fixtures

`fixtures/<version>/enums-<r>` (`enums-0` to `enums-4` in 1.6, `enums-0`
to `enums-9` in 2.0.1, `enums-0` to `enums-10` in 2.1) exchange, together, every value of every
enumeration of the OCA schemas: in requests and in fixed answers. Before
them, the baseline and full fixtures used 16 % of the request enumeration
values of 1.6, 20 % of 2.0.1 and 17 % of 2.1, and the baselines 28 %, 21 %
and 18 % of the response values. A
value an implementation does not know, or spells otherwise, showed only
when an application happened to send it.

[scripts/gen-enum-fixtures.py](../scripts/gen-enum-fixtures.py) generates
them from the baseline and the OCA schemas of the version:

- every optional field is present, as in the full fixture, but generated
  strings are not padded to their `maxLength` (the full fixture covers
  that: padded, the 2.1 set would be several times its 1.5 MB);
- there are R fixtures, R being the size of the largest enumeration of a
  fixed answer of the version (5 in 1.6, 10 in 2.0.1, 11 in 2.1); in `enums-<r>` every
  enumeration of every fixed answer has its value r (modulo its size);
- for each action, n is the size of its largest enumeration, request or
  answer; variant i (0 ≤ i < n) of the action's first baseline sample has
  every request enumeration at its value i (modulo its size), and is the
  sample `<name>E<i>` of `enums-<i mod R>`. So every request value is in
  one variant, and every answer value is exchanged at least once;
- an enumeration in a list has the same value in every item; a derived
  answer keeps its form (the derivation decides its values, but those of
  the payload a derived idTokens answer merges in are set as in a fixed
  answer), and is left out of a fixture with no sample of its action;
- BootNotification variants come last, and the self-tests send the CSMS's
  samples first: a station answered `Pending` or `Rejected` may, as OCPP
  requires, send nothing else until it is accepted.

The values are valid for the schema and carry no meaning beyond it: an
`enums` sample is not a charging scenario. Counts: 180 samples in 1.6, 334
in 2.0.1 and 611 in 2.1, over the fixtures of the version. With them, every
value of every request enumeration is exchanged, and every value of every
response enumeration but those of the fields a derivation decides
(COVERAGE.md). They validate against the OCA schemas
(`scripts/validate-payloads.py "$schemas/$v/schemas" fixtures/$v/enums-*/fixture.json`).
To regenerate after a change of the baseline:

```bash
scripts/gen-enum-fixtures.py v201 "$schemas/v201/schemas"
```

[scripts/interop.sh](../scripts/interop.sh) (`fixture_pass`) runs each
`enums-<r>` fixture as the full one, on a session of its own (test ids
`v201.enums-3.from-csms.reset-immediate-e3`).
`print-fixture --version 2.0.1 enums-3` reads one from an image.
