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
each in 2.x. The id
tokens are one accepted, one blocked and one expired. In 2.x they are of type
ISO14443 and, as OCPP 2.x defines that type, a 7 byte UID in hexadecimal
(14 characters: `04A1B2C3D4E5F6`, `04B10C0ED00001`, `04E0B1D0000001`); before
v0.4.0 the blocked and expired tokens were not hexadecimal. Samples cover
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
without the optional `techInfo`). To check the `NotImplemented` CALLERROR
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

The station password (`OTFabricTestPass0001`) is a public test value. It
exists so that security profile 1 and 2 scenarios can run, and must never be
used anywhere else. It has 20 characters: Java-OCA-OCPP's 1.6 server accepts
Basic passwords of 16 to 20 bytes only.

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
`data`). `customData`, vendor-specific, is left out. A derived idTokens answer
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
verbatim OCA copies, and so are `$schemas/<version>/schemas` above):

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
