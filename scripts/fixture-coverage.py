#!/usr/bin/env python3
"""How much of the OCA schemas the fixtures of a version exchange.

    scripts/fixture-coverage.py <version dir: v16|v201|v21> <OCA schema directory> [fixture name ...]

For the samples (requests) and the fixed answers (responses) of the named
fixtures (default: every fixture of the version), counted by field path
and without customData: the fields of the schemas that are present, and the
values of their enumerations that are used. A derived answer (docs/FIXTURES.md)
counts with the payload it merges in; the fields the derivation decides
are reported apart, since what an adapter derives is not in the fixture. COVERAGE.md has the numbers
("Fields"). The schema directory is the one scripts/validate-payloads.py
takes.
"""

import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def find_schema(directory, name):
    for path in glob.glob(os.path.join(directory, "**", name + ".json"), recursive=True):
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    return None


def walk(schema, root, path=""):
    """{path: enumeration values or None} for every field of schema."""
    while "$ref" in schema:
        schema = root.get("definitions", root.get("$defs", {}))[schema["$ref"].split("/")[-1]]
    out = {}
    for key, sub in schema.get("properties", {}).items():
        if key == "customData":
            continue
        p = path + "." + key
        resolved = sub
        while "$ref" in resolved:
            resolved = root.get("definitions", root.get("$defs", {}))[resolved["$ref"].split("/")[-1]]
        out[p] = resolved.get("enum")
        if resolved.get("type") == "array" and "items" in resolved:
            items = resolved["items"]
            while "$ref" in items:
                items = root.get("definitions", root.get("$defs", {}))[items["$ref"].split("/")[-1]]
            if "enum" in items:
                out[p] = items["enum"]
            out.update(walk(items, root, p + "[]"))
        else:
            out.update(walk(resolved, root, p))
    return out


def seen(value, path="", out=None):
    """{path: set of scalar values} of a payload; list items share a path."""
    out = {} if out is None else out
    if isinstance(value, dict):
        for key, sub in value.items():
            p = path + "." + key
            out.setdefault(p, set())
            seen(sub, p, out)
    elif isinstance(value, list):
        for item in value:
            if isinstance(item, (dict, list)):
                seen(item, path + "[]", out)
            else:
                out.setdefault(path, set()).add(json.dumps(item))
    else:
        out.setdefault(path, set()).add(json.dumps(value))
    return out


def main(argv):
    if len(argv) < 3:
        raise SystemExit(__doc__)
    vdir, schemas, names = argv[1], argv[2], argv[3:]
    v16 = vdir == "v16"
    if not names:
        names = sorted(os.path.basename(os.path.dirname(p)) for p in glob.glob(os.path.join(ROOT, "fixtures", vdir, "*", "fixture.json")))
    payloads = {"request": {}, "response": {}}
    derived = set()  # actions with a derived answer: the derivation decides fields of it
    for name in names:
        with open(os.path.join(ROOT, "fixtures", vdir, name, "fixture.json"), encoding="utf-8") as f:
            fx = json.load(f)
        for sample in fx["samples"].values():
            payloads["request"].setdefault(sample["action"], []).append(sample["payload"])
        for answers in fx["answers"].values():
            for action, answer in answers.items():
                if "payload" in answer:
                    payloads["response"].setdefault(action, []).append(answer["payload"])
                if "derived" in answer:
                    derived.add(action)
    # Every action of the version that has a schema, used or not.
    actions = {"request": set(), "response": set()}
    for path in glob.glob(os.path.join(schemas, "**", "*.json"), recursive=True):
        base = os.path.basename(path)[: -len(".json")]
        if base.endswith("Response"):
            actions["response"].add(base[: -len("Response")])
        elif base.endswith("Request") or v16:
            actions["request"].add(base[: -len("Request")] if base.endswith("Request") else base)
        else:
            actions["request"].add(base)  # a SEND (2.1): <Action>.json
    print(f"{vdir} ({', '.join(names)})")
    for kind in ("request", "response"):
        fields = used = values = used_values = by_derivation = 0
        for action in sorted(actions[kind]):
            name = action + ("Response" if kind == "response" else ("" if v16 else "Request"))
            schema = find_schema(schemas, name) or (find_schema(schemas, action) if kind == "request" else None)
            if schema is None:
                continue
            got = {}
            for payload in payloads[kind].get(action, []):
                for p, vals in seen(payload).items():
                    got.setdefault(p, set()).update(vals)
            for p, enum in walk(schema, schema).items():
                fields += 1
                used += p in got
                by_derivation += kind == "response" and action in derived and p not in got
                if enum:
                    values += len(enum)
                    used_values += len({json.dumps(e) for e in enum} & got.get(p, set()))
        print(f"  {kind}s: fields {used}/{fields} ({100 * used // max(fields, 1)} %), "
              f"enumeration values {used_values}/{values} ({100 * used_values // max(values, 1)} %)"
              + (f"; {by_derivation} fields of derived answers not in a payload" if by_derivation else ""))


if __name__ == "__main__":
    main(sys.argv)
