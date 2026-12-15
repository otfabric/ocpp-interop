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
schema directory of the version, as for scripts/validate-payloads.py (for
example go-ocpp's schemas/ocpp16, ocpp201 or ocpp21). The output is written
to fixtures/<version>/full/fixture.json; scripts/validate-payloads.py checks
it against the schemas, and `make fixtures` against the fixture rules.
"""

import copy
import glob
import hashlib
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NOW = "2026-01-02T03:04:05Z"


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
            return [make(schema["items"], root, path + "[]", name, item, pad) for item in given]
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
        text = f"{name}-{int(hashlib.sha256(path.encode()).hexdigest(), 16) % 1000}"
        limit = schema.get("maxLength")
        if limit is not None:
            text = (text + "x" * limit)[:limit] if pad and len(text) < limit else text[:limit]
        return text
    if t == "integer":
        lo, hi = schema.get("minimum"), schema.get("maximum")
        v = 7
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
        sample["payload"] = make(s, s, f"{vdir}.{key}", sample["action"], sample["payload"])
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
