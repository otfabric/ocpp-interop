#!/usr/bin/env python3
"""Generate the `enums-<r>` fixtures of a version from its baseline and the OCA schemas.

    scripts/gen-enum-fixtures.py <version dir: v16|v201|v21> <OCA schema directory>

Together, the enums fixtures of a version exchange every value of every
enumeration of the OCA schemas, in requests and in fixed answers
(docs/FIXTURES.md, "Enumeration fixtures"). They are built as the full fixture is
(scripts/gen-full-fixture.py: every optional field present), but with
generated strings not padded to their maxLength (the full fixture covers
that), and with enumerations set:

- R is the size of the largest enumeration of a fixed answer of the
  version; there are R fixtures, enums-0 to enums-<R-1>.
- In enums-<r>, every enumeration of every fixed answer has its value r
  (modulo its size), so that every response value is in one of them.
- For each action and direction, n is the size of its largest enumeration (request or
  fixed answer). Variant i (0 <= i < n) of the first sample of the action in that direction
  has every request enumeration at its value i (modulo its size); it is the
  sample <name>E<i> of enums-<i mod R>. Every request value is in one
  variant, and every enums-<r> with r < n has a sample of the action, so the
  answer of that fixture is exchanged too.
- An enumeration in a list has the same value in every item. Derived
  answers keep their form: the derivation decides their values, but those
  of the payload a derived idTokens answer merges in are set as those of a
  fixed answer; a derived answer is left out of a fixture without a sample
  of its action.
- Samples of BootNotification come last: a station answered Pending or
  Rejected may, as OCPP requires, send nothing else until it is accepted.

The values are valid for the schema and carry no meaning beyond it. The
output is written to fixtures/<version>/enums-<r>/fixture.json; check it
with scripts/validate-payloads.py and `make fixtures`.
"""

import copy
import glob
import importlib.util
import json
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_spec = importlib.util.spec_from_file_location("gen_full", os.path.join(ROOT, "scripts", "gen-full-fixture.py"))
gen_full = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gen_full)


def find_schema(directory, name):
    for path in glob.glob(os.path.join(directory, "**", name + ".json"), recursive=True):
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    return None


def resolve(schema, root):
    while "$ref" in schema:
        schema = root.get("definitions", root.get("$defs", {}))[schema["$ref"].split("/")[-1]]
    return schema


def enum_paths(schema, root, path=()):
    """(path, values) of every enumeration; a path element None is a list."""
    schema = resolve(schema, root)
    out = []
    if "enum" in schema:
        out.append((path, schema["enum"]))
    for key, sub in schema.get("properties", {}).items():
        if key != "customData":
            out += enum_paths(sub, root, path + (key,))
    if schema.get("type") == "array" and "items" in schema:
        out += enum_paths(schema["items"], root, path + (None,))
    return out


def assign(value, path, new):
    """Set the value at path (in every item of a list) where it is present."""
    if not path:
        return new
    head, rest = path[0], path[1:]
    if head is None:
        if isinstance(value, list):
            return [assign(item, rest, new) for item in value]
        return value
    if isinstance(value, dict) and head in value:
        value = dict(value)
        value[head] = assign(value[head], rest, new)
    return value


def with_enums(payload, paths, index):
    for path, values in paths:
        payload = assign(payload, path, values[index % len(values)])
    return payload


def main(argv):
    if len(argv) != 3:
        raise SystemExit(__doc__)
    vdir, schemas = argv[1], argv[2]
    v16 = vdir == "v16"
    with open(os.path.join(ROOT, "fixtures", vdir, "baseline", "fixture.json"), encoding="utf-8") as f:
        full = json.load(f)

    def schema(action, kind):
        if kind == "request":
            s = find_schema(schemas, action if v16 else action + "Request")
            return s if s is not None or v16 else find_schema(schemas, action)  # a SEND: <Action>.json
        return find_schema(schemas, action + "Response")

    def paths_of(action, kind):
        s = schema(action, kind)
        return enum_paths(s, s) if s else []

    # Every optional field present, generated strings short.
    for key, sample in full["samples"].items():
        s = schema(sample["action"], "request")
        base = copy.deepcopy(sample["payload"])
        sample["payload"] = gen_full.spec_fixups(vdir, sample["action"],
                                                 gen_full.make(s, s, f"{vdir}.{key}", sample["action"], sample["payload"], pad=False), base)
        sample["base"] = base
    for role, answers in full["answers"].items():
        for action, answer in answers.items():
            if "payload" in answer or answer.get("derived") == "idTokens":
                s = schema(action, "response")
                gen_full.complete_answer(answer, s, f"{vdir}.{role}.{action}", action, pad=False)

    # The answering role of each action, and the enumerations of its fixed answer.
    answer_paths = {}
    for role, answers in full["answers"].items():
        for action, answer in answers.items():
            if "payload" in answer:
                # Of a derived answer, the fields of the payload it merges in.
                answer_paths[(role, action)] = [(p, v) for p, v in paths_of(action, "response")
                                                if "derived" not in answer or p[0] not in gen_full.DERIVED_KEYS]
    R = max([len(v) for ps in answer_paths.values() for _, v in ps] or [1])

    # (action, from) -> (name, sample): the first full sample of the action
    # in each direction (DataTransfer goes both ways).
    first = {}
    for name, sample in full["samples"].items():
        first.setdefault((sample["action"], sample["from"]), (name, sample))

    fixtures = []
    for r in range(R):
        fx = copy.deepcopy(full)
        fx["name"] = f"enums-{r}"
        fx["description"] = (
            f"The baseline with every optional field present, every enumeration of every fixed answer at its value {r}, and the "
            f"request variants i = {r} (mod {R}) of every action: with the other enums fixtures of the "
            "version, every value of every enumeration of the OCA schemas is exchanged. Generated by "
            "scripts/gen-enum-fixtures.py (docs/FIXTURES.md)."
        )
        for (role, action), ps in answer_paths.items():
            fx["answers"][role][action]["payload"] = with_enums(fx["answers"][role][action]["payload"], ps, r)
        fx["samples"] = {}
        fixtures.append(fx)

    boot = []
    for (action, _), (name, sample) in first.items():
        req = paths_of(action, "request")
        receiver = "csms" if sample["from"] == "station" else "station"
        resp = answer_paths.get((receiver, action), [])
        n = max([len(v) for _, v in req + resp] or [1])
        for i in range(n):
            variant = dict(sample)
            variant.pop("base", None)
            variant["payload"] = gen_full.spec_fixups(vdir, action, with_enums(copy.deepcopy(sample["payload"]), req, i),
                                                      sample.get("base"))
            if action == "BootNotification":
                boot.append((i % R, f"{name}E{i}", variant))
            else:
                fixtures[i % R]["samples"][f"{name}E{i}"] = variant
    for r, key, variant in boot:
        fixtures[r]["samples"][key] = variant

    for old in glob.glob(os.path.join(ROOT, "fixtures", vdir, "enums-*")):
        shutil.rmtree(old)
    for fx in fixtures:
        # A derived answer needs a sample to derive from (validate-payloads.py):
        # one whose action has no sample in this fixture is left out.
        sampled = {sample["action"] for sample in fx["samples"].values()}
        for answers in fx["answers"].values():
            for action in [a for a, answer in answers.items() if "derived" in answer and a not in sampled]:
                del answers[action]
        target = os.path.join(ROOT, "fixtures", vdir, fx["name"], "fixture.json")
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "w", encoding="utf-8") as f:
            json.dump(fx, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(f"wrote {os.path.relpath(target, ROOT)} ({len(fx['samples'])} samples)")


if __name__ == "__main__":
    main(sys.argv)
