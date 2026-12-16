#!/usr/bin/env python3
"""Generate the `full` fixture of a version from its baseline and the OCA schemas.

    scripts/gen-full-fixture.py <version dir: v16|v201|v21> <OCA schema directory>

The full fixture has the samples and answers of the baseline, with every
optional field of the OCA schema present (docs/FIXTURES.md, "The full
fixtures"). A value the baseline gives is kept; a field it leaves out gets a
deterministic value that the schema allows:

- a string: "<field name>-<n>" cut or padded to the schema's maxLength (so
  that strings at their maximum length are exchanged too), a date-time
  "2026-01-02T03:04:05Z", a URI "https://example.com/<field name>";
- an enumeration: one of its values, chosen by the field's path, so that
  different fields exercise different values;
- an integer: within minimum and maximum, otherwise 7; a number: 12.5 (a
  decimal with a fraction), or a multiple of multipleOf;
- a boolean: true;
- a field without a type (2.x DataTransfer data): a JSON object;
- an array: minItems items, at least one, the baseline's items completed;
- an object: every property.

customData is left out: it is vendor-specific (OCPP 2.x Part 2, "Extensibility").
Derived answers keep their form. A derived idTokens answer (Authorize,
1.6 StartTransaction) gets a payload, which the adapters merge into the
top level of the derived answer (docs/FIXTURES.md), with every field but
idTagInfo/idTokenInfo, which the derivation decides; the other derived
answers (configuration, variables) are left as they are. The OCA schemas are
CC BY-ND 4.0 and are not part of this repository: point the script at the
schema directory of the version, as for scripts/validate-payloads.py (the
OCA release's schemas of that version). The output is written
to fixtures/<version>/full/fixture.json; scripts/validate-payloads.py checks
it against the schemas, and `make fixtures` against the fixture rules.
"""

import base64
import copy
import glob
import hashlib
import json
import re
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NOW = "2026-01-02T03:04:05Z"
# The end of the validity of a generated charging profile (see spec_fixups).
VALID_TO = "2035-01-01T00:00:00Z"


def find_schema(directory, name):
    for path in glob.glob(os.path.join(directory, "**", name + ".json"), recursive=True):
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    return None


def pick(path, values):
    """A value of values chosen by path: stable, and spread over the values."""
    h = int(hashlib.sha256(path.encode()).hexdigest(), 16)
    return values[h % len(values)]


def resolve(schema, root):
    while "$ref" in schema:
        name = schema["$ref"].split("/")[-1]
        schema = root.get("definitions", root.get("$defs", {}))[name]
    return schema


def make(schema, root, path, name, given=None, pad=True):
    """A value for schema, completing given (the baseline's value) if any.
    pad: strings padded to their maxLength (the full fixtures), or not."""
    schema = resolve(schema, root)
    t = schema.get("type")
    if t == "object" or "properties" in schema:
        out = dict(given) if isinstance(given, dict) else {}
        for key, sub in schema.get("properties", {}).items():
            if key == "customData":
                continue
            if key in out and out[key] is None:
                continue  # a null the baseline sets on purpose (an untyped field)
            out[key] = make(sub, root, path + "." + key, key, out.get(key), pad)
        return out
    if given is not None:
        if t == "array" and isinstance(given, list):
            # The first COMPLETE_ITEMS items get every optional field, and
            # only the first has strings padded to their maxLength; the others
            # stay as the baseline gives them. So a list at its edge length
            # (1024 schedule periods, ten signed meter values) stays within
            # the 128 KiB a docker exec argument may have.
            return [make(schema["items"], root, path + "[]", name, item, pad and i == 0) if i < COMPLETE_ITEMS else item
                    for i, item in enumerate(given)]
        return given
    if "enum" in schema:
        return pick(path, schema["enum"])
    if t == "array":
        n = max(schema.get("minItems", 1), 1)
        return [make(schema["items"], root, f"{path}[{i}]", name, None, pad) for i in range(n)]
    if t == "string":
        fmt = schema.get("format")
        if fmt == "date-time":
            return NOW
        if fmt == "uri":
            return f"https://example.com/{name}"
        if name in FORMATTED:
            return FORMATTED[name]  # "Regex: ..." in the description (I07.FR.17)
        text = f"{name}-{int(hashlib.sha256(path.encode()).hexdigest(), 16) % 1000}"
        limit = schema.get("maxLength")
        if name in BASE64_FIELDS:
            # "Base64 encoded" (the field's description): bytes of the text,
            # as many as fit in maxLength when padded.
            size = (limit // 4) * 3 if limit is not None and pad else len(text)
            raw = (text.encode() * (size // max(len(text), 1) + 1))[:size]
            return base64.b64encode(raw).decode()
        if limit is not None:
            text = (text + "x" * limit)[:limit] if pad and len(text) < limit else text[:limit]
        return text
    if t == "integer":
        lo, hi = schema.get("minimum"), schema.get("maximum")
        # A range given only in the description ("Values: -3..3", the
        # amountMultiplier of CostType).
        m = DESCRIBED_RANGE.search(schema.get("description", ""))
        if m:
            lo, hi = int(m.group(1)), int(m.group(2))
        # An EVSE and connector of the fixture's station (EVSE 1, connector 1):
        # a peer may refuse an id that it does not know (ReserveNow).
        v = 1 if name in ("evseId", "connectorId") or path.endswith(".evse.id") else 7
        if lo is not None and v < lo:
            v = int(lo)
        if hi is not None and v > hi:
            v = int(hi)
        return v
    if t == "number":
        step = schema.get("multipleOf")
        v = 12.5 if step is None else round(125 * step, 6)
        lo, hi = schema.get("minimum"), schema.get("maximum")
        if lo is not None and v < lo:
            v = lo
        if hi is not None and v > hi:
            v = hi
        return v
    if t == "boolean":
        return True
    if t is None:
        # Untyped (OCPP 2.x DataTransfer data: "without specified length or
        # format"): any JSON value, here an object.
        return {"text": f"{name}-value", "number": 7, "list": [1, 2]}
    raise SystemExit(f"{path}: no value for schema {json.dumps(schema)[:200]}")


# Fields whose description in the OCA schemas says "Base64 encoded".
BASE64_FIELDS = {"exiRequest", "exiResponse", "ocspResult", "publicKey", "signature",
                 "signedMeterData", "digestValue", "priceScheduleSignature"}

# Strings whose format the OCA 2.1 schemas give only in the description
# ("Regex: ..."; I07.FR.17: tariff times are "hh:mm").
FORMATTED = {"startTimeOfDay": "08:00", "endTimeOfDay": "18:00",
             "validFromDate": "2026-01-01", "validToDate": "2026-12-31"}

# An integer range the OCA schemas give only in a field's description.
DESCRIBED_RANGE = re.compile(r"Values: (-?[0-9]+)\.\.(-?[0-9]+)")

# The items of a list the baseline gives that are completed (see make).
COMPLETE_ITEMS = 8


def spec_fixups(vdir, action, payload, base=None):
    """Make a generated request keep the rules of the specification text
    that the OCA schemas do not express (docs/FIXTURES.md, "Rules of the
    specification text"; scripts/validate-fixtures.py checks them). base is
    the baseline's payload of the sample: of two fields that exclude each
    other, the one it gives is kept."""
    base = base or {}

    def dicts(value, top=True):
        # Not into vendor content: customData, and the data of a DataTransfer
        # (opaque to OCPP), keep what the baseline gives.
        if isinstance(value, dict):
            yield value
            for k, v in value.items():
                if k == "customData" or (top and k == "data" and action == "DataTransfer"):
                    continue
                yield from dicts(v, False)
        elif isinstance(value, list):
            for v in value:
                yield from dicts(v, False)

    if vdir == "v16":
        if action == "RemoteStartTransaction" and isinstance(payload.get("chargingProfile"), dict):
            payload["chargingProfile"]["chargingProfilePurpose"] = "TxProfile"  # 1.6 §6.33
        for d in dicts(payload):
            for key in ("csChargingProfiles", "chargingProfile"):
                prof = d.get(key)
                if not isinstance(prof, dict) or "chargingProfilePurpose" not in prof:
                    continue
                if prof["chargingProfilePurpose"] == "TxProfile":
                    prof.pop("validFrom", None)  # 1.6 §7.8
                    prof.pop("validTo", None)
                else:
                    prof.pop("transactionId", None)  # 1.6 §7.8: only for a TxProfile
        return payload
    prof = payload.get("chargingProfile")
    if action in ("SetChargingProfile", "RequestStartTransaction") and isinstance(prof, dict):
        # The profile the CSMS sends (Part 2 K01 and F01).
        if action == "RequestStartTransaction":
            prof["chargingProfilePurpose"] = "TxProfile"  # F01.FR.09
        elif prof.get("chargingProfilePurpose") == "ChargingStationExternalConstraints":
            prof["chargingProfilePurpose"] = "TxDefaultProfile"  # K01.FR.22
        elif prof.get("chargingProfilePurpose") == "TxProfile" and \
                (payload.get("evseId", 0) == 0 or "transactionId" not in prof):
            prof["chargingProfilePurpose"] = "TxDefaultProfile"  # K01.FR.16, K01.FR.03
        if action == "SetChargingProfile" and isinstance(prof.get("chargingSchedule"), list):
            # K01.FR.34: one schedule unless the station sent a
            # NotifyEVChargingNeeds for the transaction (ISO 15118).
            del prof["chargingSchedule"][1:]
        if prof.get("chargingProfilePurpose") == "ChargingStationMaxProfile" and \
                prof.get("chargingProfileKind") == "Relative":
            prof["chargingProfileKind"] = "Absolute"  # K01.FR.38
        if prof.get("chargingProfileKind") == "Relative":
            for sched in prof.get("chargingSchedule") or []:
                if isinstance(sched, dict):
                    sched.pop("startSchedule", None)  # K01.FR.41
    for d in dicts(payload):
        # A profile valid until the generated date-time has expired: a peer
        # may refuse to send or store it (CitrineOS). Valid until later.
        if "chargingProfilePurpose" in d and "chargingSchedule" in d and d.get("validTo") == NOW:
            d["validTo"] = VALID_TO
    for d in dicts(payload):
        # An idToken is "left empty" only of type NoAuthorization (IdTokenType,
        # Part 2); the schema allows "" for every type, a peer may refuse it.
        if d.get("idToken") == "" and d.get("type") not in (None, "NoAuthorization"):
            d["idToken"] = "OTF0001"
    for d in dicts(payload):
        # transactionId "SHALL only be included when ChargingProfilePurpose is
        # set to TxProfile" (ChargingProfileType, Part 2); F01.FR.11: never in
        # the profile of a RequestStartTransaction.
        if "chargingProfilePurpose" in d and "chargingSchedule" in d and \
                (d["chargingProfilePurpose"] != "TxProfile" or action == "RequestStartTransaction"):
            d.pop("transactionId", None)
    if action == "ClearChargingProfile":  # K10.FR.06: not these purposes
        crit = payload.get("chargingProfileCriteria")
        if isinstance(crit, dict) and crit.get("chargingProfilePurpose") in \
                ("ChargingStationExternalConstraints", "LocalGeneration"):
            crit["chargingProfilePurpose"] = "TxDefaultProfile"
    if action == "ClearChargingProfile":  # K10.FR.02: the id or criteria
        if "chargingProfileId" in payload and "chargingProfileCriteria" in payload:
            payload.pop("chargingProfileCriteria" if "chargingProfileId" in base else "chargingProfileId")
    if action == "GetChargingProfiles":  # K09.FR.03: ids or the other filters
        crit, given = payload.get("chargingProfile") or {}, (base.get("chargingProfile") or {})
        others = ("stackLevel", "chargingLimitSource", "chargingProfilePurpose")
        if "chargingProfileId" in crit and any(k in crit for k in others):
            if "chargingProfileId" in given:
                for k in others:
                    crit.pop(k, None)
            else:
                crit.pop("chargingProfileId")
    if action == "TriggerMessage" and payload.get("requestedMessage") == "StatusNotification" \
            and isinstance(payload.get("evse"), dict):
        payload["evse"].setdefault("connectorId", 1)  # F06.FR.13
    for d in dicts(payload):
        # phaseToUse: "Used if numberPhases=1" (ChargingSchedulePeriodType,
        # K01.FR.19). A period with phaseToUse gets numberPhases 1 (also where
        # the baseline gives another number), so that every field is sent;
        # SetChargingProfile has no phaseToUse at all (K01.FR.20, below).
        if "phaseToUse" in d and d.get("numberPhases", 1) != 1 and \
                (action != "SetChargingProfile" or d["numberPhases"] == 7):  # 7: generated
            d["numberPhases"] = 1
    if action == "SetChargingProfile":
        # K01.FR.20: the CSMS SHALL NOT set phaseToUse unless the EVSE has
        # ACPhaseSwitchingSupported defined and true; no station reports it.
        for d in dicts(payload):
            d.pop("phaseToUse", None)
    if vdir == "v201":  # "Accepts at most one digit fraction"
        for d in dicts(payload):
            for key in ("limit", "minChargingRate"):
                if isinstance(d.get(key), float):
                    d[key] = round(d[key], 1)
    return payload


# The fields of a derived idTokens answer that the derivation decides.
DERIVED_KEYS = {"idTagInfo", "idTokenInfo"}


def complete_answer(answer, schema, path, action, pad=True):
    """Every field of a fixed answer, and of the payload a derived idTokens
    answer merges in (but the derived fields)."""
    if "derived" not in answer:
        if "payload" in answer:
            answer["payload"] = make(schema, schema, path, action, answer["payload"], pad)
    elif answer["derived"] == "idTokens":
        payload = make(schema, schema, path, action, answer.get("payload"), pad)
        payload = {k: v for k, v in payload.items() if k not in DERIVED_KEYS}
        if payload:
            answer["payload"] = payload


def main(argv):
    if len(argv) != 3:
        raise SystemExit(__doc__)
    vdir, schemas = argv[1], argv[2]
    v16 = vdir == "v16"
    with open(os.path.join(ROOT, "fixtures", vdir, "baseline", "fixture.json"), encoding="utf-8") as f:
        fx = json.load(f)
    out = copy.deepcopy(fx)
    out["name"] = "full"
    out["description"] = (
        "The baseline with every optional field of the OCA schemas present in every sample "
        "and every fixed answer, generated by scripts/gen-full-fixture.py (docs/FIXTURES.md)."
    )

    def schema_of(action, kind):
        name = action if (v16 and kind == "request") else action + ("Request" if kind == "request" else "Response")
        if v16 and kind == "response":
            name = action + "Response"
        s = find_schema(schemas, name)
        if s is None and not v16 and kind == "request":
            s = find_schema(schemas, action)  # a SEND has one schema, <Action>.json
        return s

    for key, sample in out["samples"].items():
        s = schema_of(sample["action"], "request")
        if s is None:
            raise SystemExit(f"no request schema for {sample['action']}")
        base = copy.deepcopy(sample["payload"])
        sample["payload"] = spec_fixups(vdir, sample["action"], make(s, s, f"{vdir}.{key}", sample["action"], sample["payload"]), base)
    for role, answers in out["answers"].items():
        for action, answer in answers.items():
            if "payload" in answer or answer.get("derived") == "idTokens":
                s = schema_of(action, "response")
                if s is None:
                    raise SystemExit(f"no response schema for {action}")
                complete_answer(answer, s, f"{vdir}.{role}.{action}", action)

    target = os.path.join(ROOT, "fixtures", vdir, "full", "fixture.json")
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "w", encoding="utf-8") as f:
        json.dump(out, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"wrote {os.path.relpath(target, ROOT)}")


if __name__ == "__main__":
    main(sys.argv)
