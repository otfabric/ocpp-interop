#!/usr/bin/env python3
"""Validate every fixtures/<version>/<name>/fixture.json.

Two layers, both required:

  1. The structural rules of fixtures/schema/ocpp-fixture.schema.json, checked
     with the `jsonschema` package when it is installed. CI installs it, so a
     missing package is an error there (--require-schema).
  2. The cross-field rules a JSON Schema cannot express:
     - the name matches the directory and the version directory matches
       ocppVersion;
     - station identities, id tokens, configuration keys and variables are
       unique;
     - every answer is for an action that the answering role receives in
       that version, and every sample is sent by the role that sends it;
     - an action that is sent as a SEND (OCPP 2.1) has no answer;
     - a derived answer names a table that fits the action.
  3. For the baseline fixtures only: a sample of every action of the version,
     and an answer to every action that is not a SEND.
  4. For the full fixtures only (scripts/gen-full-fixture.py): the stations,
     tables, samples and answers of the baseline of the version, each sample
     and fixed answer with every value of the baseline's (a full fixture
     that a change of the baseline left behind fails here). For the enums
     fixtures (scripts/gen-enum-fixtures.py): the baseline's stations and
     tables, and samples of the baseline's actions only.

The adapters apply the rules of 1 and 2 when they load a fixture. This script makes
a broken fixture fail before any image is built.

Usage: validate-fixtures.py [--require-schema] [fixture.json ...]
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEMA = ROOT / "fixtures" / "schema" / "ocpp-fixture.schema.json"
VERSION_DIRS = {"1.6": "v16", "2.0.1": "v201", "2.1": "v21"}

# Actions by the role that sends them. From the OCPP 1.6 specification with
# the Security Whitepaper extensions, and OCPP 2.0.1 Part 2. DataTransfer goes
# both ways.
V16_FROM_STATION = {
    "Authorize", "BootNotification", "DataTransfer", "DiagnosticsStatusNotification",
    "FirmwareStatusNotification", "Heartbeat", "MeterValues", "StartTransaction",
    "StatusNotification", "StopTransaction",
    "LogStatusNotification", "SecurityEventNotification", "SignCertificate",
    "SignedFirmwareStatusNotification",
}
V16_FROM_CSMS = {
    "CancelReservation", "ChangeAvailability", "ChangeConfiguration", "ClearCache",
    "ClearChargingProfile", "DataTransfer", "GetCompositeSchedule", "GetConfiguration",
    "GetDiagnostics", "GetLocalListVersion", "RemoteStartTransaction",
    "RemoteStopTransaction", "ReserveNow", "Reset", "SendLocalList", "SetChargingProfile",
    "TriggerMessage", "UnlockConnector", "UpdateFirmware",
    "CertificateSigned", "DeleteCertificate", "ExtendedTriggerMessage",
    "GetInstalledCertificateIds", "GetLog", "InstallCertificate", "SignedUpdateFirmware",
}
V201_FROM_STATION = {
    "Authorize", "BootNotification", "ClearedChargingLimit", "DataTransfer",
    "FirmwareStatusNotification", "Get15118EVCertificate", "GetCertificateStatus",
    "Heartbeat", "LogStatusNotification", "MeterValues", "NotifyChargingLimit",
    "NotifyCustomerInformation", "NotifyDisplayMessages", "NotifyEVChargingNeeds",
    "NotifyEVChargingSchedule", "NotifyEvent", "NotifyMonitoringReport", "NotifyReport",
    "PublishFirmwareStatusNotification", "ReportChargingProfiles",
    "ReservationStatusUpdate", "SecurityEventNotification", "SignCertificate",
    "StatusNotification", "TransactionEvent",
}
V201_FROM_CSMS = {
    "CancelReservation", "CertificateSigned", "ChangeAvailability", "ClearCache",
    "ClearChargingProfile", "ClearDisplayMessage", "ClearVariableMonitoring",
    "CostUpdated", "CustomerInformation", "DataTransfer", "DeleteCertificate",
    "GetBaseReport", "GetChargingProfiles", "GetCompositeSchedule", "GetDisplayMessages",
    "GetInstalledCertificateIds", "GetLocalListVersion", "GetLog", "GetMonitoringReport",
    "GetReport", "GetTransactionStatus", "GetVariables", "InstallCertificate",
    "PublishFirmware", "RequestStartTransaction", "RequestStopTransaction", "ReserveNow",
    "Reset", "SendLocalList", "SetChargingProfile", "SetDisplayMessage",
    "SetMonitoringBase", "SetMonitoringLevel", "SetNetworkProfile",
    "SetVariableMonitoring", "SetVariables", "TriggerMessage", "UnlockConnector",
    "UnpublishFirmware", "UpdateFirmware",
}
# OCPP 2.1 Edition 2, Part 2: every 2.0.1 action, in the same direction,
# and the actions 2.1 adds. Their direction is from the message definitions
# (1.4 BatterySwap, 1.44 NotifyAllowedEnergyTransfer, 1.55
# NotifyPriorityCharging, 1.62 PullDynamicScheduleUpdate, 1.88
# UpdateDynamicSchedule, 1.90 UsePriorityCharging, 1.64 ReportDERControl) and
# from the use cases that send them (tariffs and cost I, payment C, DER
# control R, periodic event streams N, battery swap, aFRR, certificates M).
V21_FROM_STATION = V201_FROM_STATION | {
    "BatterySwap", "ClosePeriodicEventStream", "GetCertificateChainStatus", "NotifyDERAlarm",
    "NotifyDERStartStop", "NotifyPeriodicEventStream", "NotifyPriorityCharging", "NotifySettlement",
    "OpenPeriodicEventStream", "PullDynamicScheduleUpdate", "ReportDERControl", "VatNumberValidation",
}
V21_FROM_CSMS = V201_FROM_CSMS | {
    "AFRRSignal", "AdjustPeriodicEventStream", "ChangeTransactionTariff", "ClearDERControl",
    "ClearTariffs", "GetDERControl", "GetPeriodicEventStream", "GetTariffs",
    "NotifyAllowedEnergyTransfer", "NotifyWebPaymentStarted", "RequestBatterySwap", "SetDERControl",
    "SetDefaultTariff", "UpdateDynamicSchedule", "UsePriorityCharging",
}
ACTIONS = {
    "1.6": {"station": V16_FROM_STATION, "csms": V16_FROM_CSMS},
    "2.0.1": {"station": V201_FROM_STATION, "csms": V201_FROM_CSMS},
    "2.1": {"station": V21_FROM_STATION, "csms": V21_FROM_CSMS},
}
# Actions sent as a SEND (message type 6), which is never answered: OCPP 2.1
# Part 2, 1.54 NotifyPeriodicEventStream; Part 4, SEND.
SEND_ACTIONS = {"1.6": set(), "2.0.1": set(), "2.1": {"NotifyPeriodicEventStream"}}
DERIVED = {
    "idTokens": {"Authorize", "StartTransaction"},
    "configuration": {"GetConfiguration"},
    "variables": {"GetVariables", "SetVariables"},
}
# IdToken lengths: CiString20Type (1.6), 36 (2.0.1), 255 (2.1 IdTokenType).
ID_TAG_MAX = {"1.6": 20, "2.0.1": 36, "2.1": 255}


def duplicates(values):
    seen, dup = set(), set()
    for v in values:
        (dup if v in seen else seen).add(v)
    return sorted(dup)


def semantic_errors(fx, path):
    errors = []
    version = fx.get("ocppVersion")
    if fx.get("name") != path.parent.name:
        errors.append(f"name {fx.get('name')!r} is not the directory name {path.parent.name!r}")
    if VERSION_DIRS.get(version) != path.parent.parent.name:
        errors.append(f"ocppVersion {version!r} does not belong in {path.parent.parent.name}/")
    if version not in ACTIONS:
        errors.append(f"ocppVersion {version!r}: no action list yet, so fixtures cannot be checked")
        return errors

    for d in duplicates(s.get("id") for s in fx.get("stations", [])):
        errors.append(f"stations: identity {d!r} appears twice")
    for d in duplicates(t.get("idToken") for t in fx.get("idTokens", [])):
        errors.append(f"idTokens: {d!r} appears twice")
    for t in fx.get("idTokens", []):
        if len(t.get("idToken", "")) > ID_TAG_MAX[version]:
            errors.append(f"idTokens: {t.get('idToken')!r} is longer than {ID_TAG_MAX[version]} characters")
        if version != "1.6" and "type" not in t:
            errors.append(f"idTokens: {t.get('idToken')!r} has no type, which OCPP 2.x requires")
    for d in duplicates(c.get("key") for c in fx.get("configuration", [])):
        errors.append(f"configuration: key {d!r} appears twice")
    for d in duplicates(
        (v["component"].get("name"), v["component"].get("instance"), v["variable"].get("name"), v["variable"].get("instance"))
        for v in fx.get("variables", []) if "component" in v and "variable" in v
    ):
        errors.append(f"variables: {d!r} appears twice")
    for s in fx.get("stations", []):
        for d in duplicates(e.get("id") for e in s.get("evses", [])):
            errors.append(f"stations {s.get('id')!r}: EVSE {d} appears twice")

    # An answer is given by the role that receives the action.
    receives = {"csms": ACTIONS[version]["station"], "station": ACTIONS[version]["csms"]}
    for role, table in fx.get("answers", {}).items():
        for action, answer in table.items():
            if action not in receives.get(role, set()):
                errors.append(f"answers.{role}.{action}: the {role} does not receive {action} in OCPP {version}")
            elif action in SEND_ACTIONS[version]:
                errors.append(f"answers.{role}.{action}: {action} is a SEND in OCPP {version}, which has no answer")
            derived = answer.get("derived") if isinstance(answer, dict) else None
            if derived and action not in DERIVED.get(derived, set()):
                errors.append(f"answers.{role}.{action}: cannot be derived from {derived}")
            if derived and not fx.get(derived):
                errors.append(f"answers.{role}.{action}: derived from {derived}, which is empty")

    # Invalid answers (OCPP 2.1 CALLRESULTERROR): only where 2.1 has the
    # message type, by the role that receives the action, never for a SEND.
    for role, table in fx.get("invalidAnswers", {}).items():
        for action in table:
            if version != "2.1":
                errors.append(f"invalidAnswers.{role}.{action}: invalid answers are for OCPP 2.1 only (CALLRESULTERROR)")
            elif action not in receives.get(role, set()):
                errors.append(f"invalidAnswers.{role}.{action}: the {role} does not receive {action} in OCPP {version}")
            elif action in SEND_ACTIONS[version]:
                errors.append(f"invalidAnswers.{role}.{action}: {action} is a SEND in OCPP {version}, which has no answer")

    for name, sample in fx.get("samples", {}).items():
        sender = sample.get("from")
        if sample.get("action") not in ACTIONS[version].get(sender, set()):
            errors.append(f"samples.{name}: the {sender} does not send {sample.get('action')} in OCPP {version}")
    return errors


def coverage_errors(fx):
    """The baseline fixtures of this repository cover every action of their
    version: a sample of each, sent by the role that sends it, and an answer
    from the role that receives it (except a SEND). Not a rule of fixtures in
    general, so not part of semantic_errors, which the adapters apply."""
    version = fx.get("ocppVersion")
    if fx.get("name") != "baseline" or version not in ACTIONS:
        return []
    errors = []
    for sender, receiver in (("station", "csms"), ("csms", "station")):
        sampled = {s.get("action") for s in fx.get("samples", {}).values() if s.get("from") == sender}
        answered = set(fx.get("answers", {}).get(receiver, {}))
        for action in sorted(ACTIONS[version][sender]):
            if action not in sampled:
                errors.append(f"baseline: no sample of {action} from the {sender}")
            if action not in answered and action not in SEND_ACTIONS[version]:
                errors.append(f"baseline: answers.{receiver} has no answer for {action}")
    return errors


def contains(small, big):
    """Every value of small is in big: objects by key, lists item by item."""
    if isinstance(small, dict):
        return isinstance(big, dict) and all(k in big and contains(v, big[k]) for k, v in small.items())
    if isinstance(small, list):
        return isinstance(big, list) and len(small) == len(big) and all(contains(a, b) for a, b in zip(small, big))
    return small == big


def full_errors(fx, path):
    """A full fixture is its baseline with the optional fields added. An
    enums-<r> fixture has the baseline's stations and tables, and samples of
    the baseline's actions only (scripts/gen-enum-fixtures.py)."""
    name = fx.get("name", "")
    if name != "full" and not name.startswith("enums-"):
        return []
    base_path = path.parent.parent / "baseline" / "fixture.json"
    try:
        base = json.loads(base_path.read_text())
    except (OSError, json.JSONDecodeError) as e:
        return [f"{name}: no baseline to compare with: {e}"]
    errors = []
    for key in ("ocppVersion", "stations", "idTokens", "configuration", "variables"):
        if base.get(key) != fx.get(key):
            errors.append(f"{name}: {key} differs from the baseline's (regenerate: scripts/gen-enum-fixtures.py)")
    if name != "full":
        actions = {(s.get("action"), s.get("from")) for s in base.get("samples", {}).values()}
        for key, sample in fx.get("samples", {}).items():
            if (sample.get("action"), sample.get("from")) not in actions:
                errors.append(f"{name}: samples.{key} is not of an action the baseline samples")
        return errors
    if set(base.get("samples", {})) != set(fx.get("samples", {})):
        errors.append("full: not the samples of the baseline")
    for name, sample in base.get("samples", {}).items():
        other = fx.get("samples", {}).get(name, {})
        if other.get("action") != sample.get("action") or other.get("from") != sample.get("from") \
                or not contains(sample.get("payload"), other.get("payload")):
            errors.append(f"full: samples.{name} lost values of the baseline (regenerate: scripts/gen-full-fixture.py)")
    for role in ("csms", "station"):
        mine, theirs = base.get("answers", {}).get(role, {}), fx.get("answers", {}).get(role, {})
        if set(mine) != set(theirs):
            errors.append(f"full: answers.{role} are not for the actions of the baseline")
        for action, answer in mine.items():
            other = theirs.get(action, {})
            if {k for k in answer if k != "payload"} != {k for k in other if k != "payload"} \
                    or any(answer[k] != other.get(k) for k in answer if k != "payload") \
                    or ("payload" in answer and not contains(answer["payload"], other.get("payload"))):
                errors.append(f"full: answers.{role}.{action} lost values of the baseline (regenerate: scripts/gen-full-fixture.py)")
    return errors


# Requirements of the OCPP specification text that the OCA JSON schemas do
# not express, on the messages the samples send (docs/FIXTURES.md, "Rules of
# the specification text"). A sample that breaks one tests a peer on a
# message the specification does not allow, so a refusal would be right.
BASE64_FIELDS = {"exiRequest", "exiResponse", "ocspResult", "publicKey", "signature",
                 "signedMeterData", "digestValue", "priceScheduleSignature"}
# Integer ranges the OCA schemas give only in the description ("Values: a..b").
DESCRIBED_RANGES = {"amountMultiplier": (-3, 3), "phaseToUse": (1, 3)}
# String formats the OCA 2.1 schemas give only in the description ("Regex:";
# I07.FR.17: tariff times "hh:mm").
TIME_OF_DAY = re.compile(r"([0-1][0-9]|2[0-3]):[0-5][0-9]")
FULL_DATE = re.compile(r"([12][0-9]{3})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])")
DESCRIBED_FORMATS = {"startTimeOfDay": TIME_OF_DAY, "endTimeOfDay": TIME_OF_DAY,
                     "validFromDate": FULL_DATE, "validToDate": FULL_DATE}
BASE64 = re.compile(r"^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$")


def walk(value, path=""):
    """Every (path, key, value) of a payload."""
    if isinstance(value, dict):
        for k, v in value.items():
            yield path, k, v
            yield from walk(v, f"{path}.{k}")
    elif isinstance(value, list):
        for i, v in enumerate(value):
            yield from walk(v, f"{path}[{i}]")


def ocpp_part(payload, action):
    """The payload without its vendor content, which OCPP does not define:
    customData anywhere, and the data of a DataTransfer."""
    def strip(v, top):
        if isinstance(v, dict):
            return {k: strip(x, False) for k, x in v.items()
                    if k != "customData" and not (top and k == "data" and action == "DataTransfer")}
        if isinstance(v, list):
            return [strip(x, False) for x in v]
        return v
    return strip(payload, True)


def one_fraction_digit(number):
    return isinstance(number, (int, float)) and round(number, 1) == number


def spec_errors(fx):
    errors = []
    version = fx.get("ocppVersion")
    for name, sample in (fx.get("samples") or {}).items():
        action, payload = sample.get("action"), sample.get("payload") or {}
        where = f"samples.{name}"
        if version == "1.6":
            # 1.6 §6.51, Security whitepaper §5.5: connectorId > 0.
            if action in ("TriggerMessage", "ExtendedTriggerMessage") and payload.get("connectorId", 1) <= 0:
                errors.append(f"{where}: connectorId must be > 0 (OCPP 1.6 §6.51, Security whitepaper §5.5)")
            profiles = [v for _, k, v in walk(payload) if k in ("csChargingProfiles", "chargingProfile") and isinstance(v, dict)]
            for prof in profiles:
                purpose = prof.get("chargingProfilePurpose")
                if "transactionId" in prof and purpose != "TxProfile":
                    errors.append(f"{where}: transactionId on a {purpose} (OCPP 1.6 §7.8: only for TxProfile)")
                if purpose == "TxProfile" and ("validFrom" in prof or "validTo" in prof):
                    errors.append(f"{where}: validFrom/validTo on a TxProfile (OCPP 1.6 §7.8)")
            if action == "RemoteStartTransaction" and "chargingProfile" in payload \
                    and payload["chargingProfile"].get("chargingProfilePurpose") != "TxProfile":
                errors.append(f"{where}: the chargingProfile of RemoteStartTransaction must be a TxProfile (OCPP 1.6 §6.33)")
            continue
        # OCPP 2.x
        if action == "ClearChargingProfile":
            crit = payload.get("chargingProfileCriteria") or {}
            has_id = "chargingProfileId" in payload
            has_crit = any(k in crit for k in ("stackLevel", "evseId", "chargingProfilePurpose"))
            if has_id == has_crit:
                errors.append(f"{where}: either chargingProfileId or criteria (stackLevel, evseId, chargingProfilePurpose), not "
                              f"{'both' if has_id else 'neither'} (OCPP 2.x Part 2 K10.FR.02)")
        if action == "GetChargingProfiles":
            crit = payload.get("chargingProfile") or {}
            has_id = "chargingProfileId" in crit
            has_other = any(k in crit for k in ("stackLevel", "chargingLimitSource", "chargingProfilePurpose"))
            if has_id == has_other:
                errors.append(f"{where}: either chargingProfileId or stackLevel/chargingLimitSource/chargingProfilePurpose, not "
                              f"{'both' if has_id else 'neither'} (OCPP 2.x Part 2 K09.FR.03)")
        if action == "TriggerMessage" and payload.get("requestedMessage") == "StatusNotification" \
                and "connectorId" not in (payload.get("evse") or {}):
            errors.append(f"{where}: a StatusNotification trigger needs evse.connectorId (OCPP 2.x Part 2 F06.FR.13)")
        if action == "ClearChargingProfile" and (payload.get("chargingProfileCriteria") or {}).get(
                "chargingProfilePurpose") in ("ChargingStationExternalConstraints", "LocalGeneration"):
            errors.append(f"{where}: the CSMS does not clear a ChargingStationExternalConstraints or LocalGeneration "
                          f"profile (OCPP 2.x Part 2 K10.FR.06)")
        prof = payload.get("chargingProfile")
        if action in ("SetChargingProfile", "RequestStartTransaction") and isinstance(prof, dict):
            purpose, kind = prof.get("chargingProfilePurpose"), prof.get("chargingProfileKind")
            if action == "RequestStartTransaction" and purpose != "TxProfile":
                errors.append(f"{where}: the chargingProfile of RequestStartTransaction must be a TxProfile "
                              f"(OCPP 2.x Part 2 F01.FR.09)")
            if action == "SetChargingProfile" and purpose == "ChargingStationExternalConstraints":
                errors.append(f"{where}: the CSMS does not set a ChargingStationExternalConstraints profile "
                              f"(OCPP 2.x Part 2 K01.FR.22)")
            if action == "SetChargingProfile" and purpose == "TxProfile":
                if payload.get("evseId", 0) <= 0:
                    errors.append(f"{where}: a TxProfile only with evseId > 0 (OCPP 2.x Part 2 K01.FR.16)")
                if "transactionId" not in prof:
                    errors.append(f"{where}: a TxProfile needs the transactionId (OCPP 2.x Part 2 K01.FR.03)")
            if action == "SetChargingProfile" and len(prof.get("chargingSchedule") or []) > 1:
                errors.append(f"{where}: one ChargingSchedule without a NotifyEVChargingNeeds for the transaction "
                              f"(OCPP 2.x Part 2 K01.FR.34)")
            if purpose == "ChargingStationMaxProfile" and kind == "Relative":
                errors.append(f"{where}: a ChargingStationMaxProfile is not Relative (OCPP 2.x Part 2 K01.FR.38)")
            if kind == "Relative" and any(isinstance(s, dict) and "startSchedule" in s
                                          for s in prof.get("chargingSchedule") or []):
                errors.append(f"{where}: no startSchedule in a Relative profile (OCPP 2.x Part 2 K01.FR.41)")
        ocpp = ocpp_part(payload, action)
        stack = [ocpp]
        while stack:
            d = stack.pop()
            if isinstance(d, list):
                stack.extend(d)
            elif isinstance(d, dict):
                stack.extend(d.values())
                if "phaseToUse" in d and d.get("numberPhases", 1) != 1:
                    errors.append(f"{where}: phaseToUse with numberPhases {d['numberPhases']} "
                                  f"(\"Used if numberPhases=1\", ChargingSchedulePeriodType)")
                if "phaseToUse" in d and action == "SetChargingProfile":
                    errors.append(f"{where}: phaseToUse in a SetChargingProfile, while no station reports "
                                  f"ACPhaseSwitchingSupported (OCPP 2.x Part 2 K01.FR.20)")
        for path, key, value in walk(ocpp):
            if isinstance(value, dict) and "chargingSchedule" in value and "transactionId" in value:
                if value.get("chargingProfilePurpose") != "TxProfile":
                    errors.append(f"{where}{path}.{key}: transactionId only on a TxProfile (ChargingProfileType, Part 2)")
                elif action == "RequestStartTransaction":
                    errors.append(f"{where}{path}.{key}: no transactionId in the profile of a RequestStartTransaction "
                                  f"(OCPP 2.x Part 2 F01.FR.11)")
            if key in DESCRIBED_FORMATS and isinstance(value, str) and not DESCRIBED_FORMATS[key].fullmatch(value):
                errors.append(f"{where}{path}.{key}: {value!r} does not match the format of the OCA schema's description")
            if key == "evse" and isinstance(value, dict) and value.get("id", 1) <= 0:
                errors.append(f"{where}{path}.evse.id: an EVSE id is > 0 (EVSEType)")
            if version == "2.0.1" and key in ("limit", "minChargingRate") and not one_fraction_digit(value):
                errors.append(f"{where}{path}.{key}: {value} has more than one digit fraction (OCPP 2.0.1 Part 2 datatypes)")
            if key in DESCRIBED_RANGES and isinstance(value, int) and not \
                    DESCRIBED_RANGES[key][0] <= value <= DESCRIBED_RANGES[key][1]:
                errors.append(f"{where}{path}.{key}: {value} is outside {DESCRIBED_RANGES[key]} (the OCA schema's description)")
            if key in BASE64_FIELDS and isinstance(value, str) and not BASE64.match(value):
                errors.append(f"{where}{path}.{key}: not Base64 (the OCA schema's description)")
    return errors


def main(argv):
    require_schema = "--require-schema" in argv
    paths = [Path(a) for a in argv if not a.startswith("--")]
    if not paths:
        paths = sorted(ROOT.glob("fixtures/v*/*/fixture.json"))
    if not paths:
        print("no fixtures found", file=sys.stderr)
        return 1

    try:
        import jsonschema
    except ImportError:
        if require_schema:
            print("the jsonschema package is required (pip install jsonschema==4.26.0)", file=sys.stderr)
            return 1
        jsonschema = None
        print("warning: jsonschema is not installed; checking cross-field rules only", file=sys.stderr)

    schema = json.loads(SCHEMA.read_text())
    if jsonschema:
        jsonschema.Draft202012Validator.check_schema(schema)
        validator = jsonschema.Draft202012Validator(schema)

    failed = 0
    for path in paths:
        path = path.resolve()
        try:
            fx = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError) as e:
            print(f"FAIL {path.relative_to(ROOT)}: {e}")
            failed += 1
            continue
        errors = []
        if jsonschema:
            errors += [f"{'/'.join(map(str, e.absolute_path)) or '(root)'}: {e.message}"
                       for e in sorted(validator.iter_errors(fx), key=lambda e: list(e.absolute_path))]
        # Messages of `not` and `oneOf` quote the whole instance: keep them short.
        errors = [e if len(e) <= 200 else e[:197] + "..." for e in errors]
        errors += semantic_errors(fx, path)
        errors += coverage_errors(fx)
        errors += full_errors(fx, path)
        errors += spec_errors(fx)
        rel = path.relative_to(ROOT)
        if errors:
            failed += 1
            print(f"FAIL {rel}")
            for e in errors:
                print(f"     {e}")
        else:
            print(f"ok   {rel}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
