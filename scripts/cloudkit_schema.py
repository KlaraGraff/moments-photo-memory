#!/usr/bin/env python3
"""The CloudKit schema the sync layer needs, generated from SyncSchema.swift.

macos/Config/CloudKitSchema.ckdb is the schema deployed to the container's
Production environment. A Production schema only grows: a record type or
field can be added, never removed or retyped. So when SyncSchema.swift adds
a type or field, regenerate the file, import it into Development in the
CloudKit Console (Import Schema), deploy it to Production with the owner's
go-ahead, and only then ship a build that writes the new field.

    python3 scripts/cloudkit_schema.py          # check the file is current
    python3 scripts/cloudkit_schema.py --write  # regenerate it
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT = ROOT / "macos/MomentsCore/Sources/MomentsCore/Sync/SyncSchema.swift"
CKDB = ROOT / "macos/Config/CloudKitSchema.ckdb"

# References are stored as plain ID strings and Bools as integers (see
# CloudKitRecordCoding.swift).
KINDS = {"string": "STRING", "reference": "STRING", "int": "INT64", "double": "DOUBLE",
         "bool": "INT64", "date": "TIMESTAMP", "data": "BYTES", "asset": "ASSET"}
SYSTEM = ['"___createTime" TIMESTAMP', '"___createdBy" REFERENCE', '"___etag" STRING',
          '"___modTime" TIMESTAMP', '"___modifiedBy" REFERENCE', '"___recordID" REFERENCE QUERYABLE']
GRANTS = ['GRANT WRITE TO "_creator"', 'GRANT CREATE TO "_icloud"', 'GRANT READ TO "_world"']


def record_types(swift: str) -> dict:
    names = dict(re.findall(r'case (\w+) = "(\w+)"', swift))
    types = {}
    for case, body in re.findall(r'\.(\w+): SyncTypeSpec\(\s*fields: \[(.*?)\]', swift, re.S):
        fields = [(name, KINDS[kind]) for name, kind in re.findall(r'SyncFieldSpec\("(\w+)", \.(\w+)', body)]
        id_field = re.search(r'static let idField = "(\w+)"', swift).group(1)
        types[names[case]] = fields + [(id_field, "STRING")]
    return types


def render(types: dict) -> str:
    def block(name: str, lines: list) -> list:
        return [f"RECORD TYPE {name} ("] + [f"    {line}," for line in lines[:-1]] + [f"    {lines[-1]}", ");", ""]

    out = ["DEFINE SCHEMA", ""]
    out += block("Users", SYSTEM + ['"roles" LIST<INT64>', 'GRANT WRITE TO "_creator"', 'GRANT READ TO "_world"'])
    for name, fields in types.items():
        out += block(name, SYSTEM + [f'"{field}" {kind}' for field, kind in fields] + GRANTS)
    return "\n".join(out)


def main() -> int:
    swift = SWIFT.read_text()
    types = record_types(swift)
    expected_cases = len(re.findall(r'^\s+case \w+ = "\w+"$', swift.split("public enum SyncSchema")[0], re.M))
    if len(types) != expected_cases:
        print(f"parsed {len(types)} record types but SyncRecordType has {expected_cases} cases", file=sys.stderr)
        return 1
    text = render(types)
    if "--write" in sys.argv:
        CKDB.write_text(text)
        print(f"wrote {CKDB.relative_to(ROOT)} ({len(types)} record types)")
        return 0
    if not CKDB.exists() or CKDB.read_text() != text:
        print(f"{CKDB.relative_to(ROOT)} does not match SyncSchema.swift. Run "
              "python3 scripts/cloudkit_schema.py --write, then import it into Development "
              "and deploy it to Production (owner's go-ahead) before shipping.", file=sys.stderr)
        return 1
    print(f"CloudKit schema matches SyncSchema.swift ({len(types)} record types)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
