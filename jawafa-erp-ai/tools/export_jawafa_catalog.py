#!/usr/bin/env python3
"""Produce a private read-only snapshot of one verified Jawafa_DB item family."""

import argparse
from datetime import timezone
from decimal import Decimal
from getpass import getpass
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import sys


IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z_0-9]*\Z")
ITEM_FIELDS = ["itemCode", "familyCode", "description", "active"]
UNIT_FIELDS = ["itemCode", "unitCode", "baseMilliunitsPerUnit", "priceFils",
               "taxBps", "taxIncluded"]
KEY_FIELDS = ["itemCode", "unitCode", "code"]


def identifier(value):
    if not isinstance(value, str) or not IDENTIFIER.fullmatch(value):
        raise ValueError("INVALID_MAPPING_IDENTIFIER")
    return "[" + value + "]"


def table(section):
    return identifier(section["schema"]) + "." + identifier(section["table"])


def column(alias, value):
    return alias + "." + identifier(value)


def string(value):
    if value is None:
        raise ValueError("NULL_REQUIRED_SOURCE_FIELD")
    return str(value).strip()


def number(value, multiplier, nullable=False):
    if value is None and nullable:
        return None
    total = Decimal(string(value)) * Decimal(str(multiplier))
    if not total.is_finite() or total != total.to_integral_value():
        raise ValueError("UNSUPPORTED_SOURCE_PRECISION")
    return str(int(total))


def boolean(value, nullable=False):
    if value is None and nullable:
        return None
    if value is True or str(value).strip() == "1":
        return True
    if value is False or str(value).strip() == "0":
        return False
    raise ValueError("UNVERIFIED_SOURCE_BOOLEAN")


def query_section(cursor, section, fields, family_code, items):
    mapping = section["columns"]
    columns = [column("s", mapping[field]) for field in fields]
    source = section.get("sourceFields", [])
    columns += [column("s", name) for name in source]
    if "familyCode" in mapping:
        predicate = column("s", mapping["familyCode"]) + " = ?"
    else:
        parent = items["columns"]
        predicate = (
            "EXISTS (SELECT 1 FROM " + table(items) + " i WHERE "
            + column("i", parent["itemCode"]) + "=" + column("s", mapping["itemCode"])
            + " AND " + column("i", parent["familyCode"]) + " = ?)"
        )
    relation = " FROM " + table(section) + " s WHERE " + predicate
    expected = cursor.execute("SELECT COUNT_BIG(*)" + relation, family_code).fetchval()
    cursor.execute("SELECT " + ",".join(columns) + relation, family_code)
    records = []
    for record in cursor:
        entry = dict(zip(fields, record[:len(fields)]))
        if source:
            entry["sourceData"] = dict(zip(source, record[len(fields):]))
        records.append(entry)
    if expected != len(records):
        raise RuntimeError("SOURCE_ROW_COUNT_MISMATCH")
    return records


def export(cursor, mapping):
    family_code = string(mapping["familyCode"])
    families = mapping["families"]
    found = cursor.execute(
        "SELECT COUNT_BIG(*) FROM " + table(families)
        + " WHERE " + identifier(families["codeColumn"]) + " = ?", family_code,
    ).fetchval()
    if found != 1:
        raise ValueError("FAMILY_NOT_VERIFIED")
    ts = cursor.execute("SELECT SYSUTCDATETIME()").fetchval()
    source_at = ts.replace(tzinfo=timezone.utc).isoformat().replace("+00:00", "Z")
    raw_items = query_section(cursor, mapping["items"], ITEM_FIELDS, family_code, mapping["items"])
    items = [{
        "itemCode": string(row["itemCode"]), "familyCode": string(row["familyCode"]),
        "description": string(row["description"]),
        "active": boolean(row["active"]) != mapping["items"].get("invertActive", False),
        "sourceData": row.get("sourceData", {}),
    } for row in raw_items]
    raw_units = query_section(cursor, mapping["units"], UNIT_FIELDS, family_code, mapping["items"])
    settings = mapping["units"]
    units = [{
        "itemCode": string(row["itemCode"]), "unitCode": string(row["unitCode"]),
        "baseMilliunitsPerUnit": number(row["baseMilliunitsPerUnit"], settings["baseMultiplier"]),
        "priceFils": number(row["priceFils"], settings["priceMultiplier"], nullable=True),
        "taxBps": (int(number(row["taxBps"], settings["taxMultiplier"]))
                   if row["taxBps"] is not None else None),
        "taxIncluded": boolean(row["taxIncluded"], nullable=True),
    } for row in raw_units]
    keys = []
    mappings_by_kind = mapping["keys"]
    if not {"barcode", "plu", "hotkey"}.issubset({section["kind"] for section in mappings_by_kind}):
        raise ValueError("BARCODE_PLU_AND_HOTKEY_MAPPINGS_REQUIRED")
    for lookup in mappings_by_kind:
        kind = lookup["kind"]
        if kind not in {"barcode", "plu", "hotkey"}:
            raise ValueError("INVALID_LOOKUP_KIND")
        fields = KEY_FIELDS + (["profile"] if "profile" in lookup["columns"] else [])
        for row in query_section(cursor, lookup, fields, family_code, mapping["items"]):
            keys.append({
                "itemCode": string(row["itemCode"]), "unitCode": string(row["unitCode"]),
                "code": string(row["code"]), "kind": kind,
                "profile": "" if kind == "barcode" else string(row.get("profile", lookup.get("profile"))),
            })
    return {
        "format": 1, "source": "Jawafa_DB", "complete": True, "familyCode": family_code,
        "sourceAt": source_at, "counts": {"items": len(items), "units": len(units), "keys": len(keys)},
        "items": sorted(items, key=lambda row: row["itemCode"]),
        "units": sorted(units, key=lambda row: (row["itemCode"], row["unitCode"])),
        "keys": sorted(keys, key=lambda row: (row["kind"], row["profile"], row["code"])),
    }


def odbc_value(value):
    return "{" + value.replace("}", "}}") + "}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    describe = sub.add_parser("describe")
    describe.add_argument("objects", nargs="+", metavar="SCHEMA.OBJECT")
    dump = sub.add_parser("export")
    dump.add_argument("mapping", type=Path)
    dump.add_argument("output", type=Path)
    args = parser.parse_args()
    import pyodbc  # Installed on the operator’s machine with Microsoft ODBC Driver 18.
    server = os.environ["JAWAFA_SQLSERVER"]
    user = os.environ["JAWAFA_SQL_USER"]
    secret = os.environ.get("JAWAFA_SQL_PASSWORD") or getpass("SQL Server password: ")
    connect = (
        "DRIVER={ODBC Driver 18 for SQL Server};SERVER=" + odbc_value(server)
        + ";DATABASE=Jawafa_DB;UID=" + odbc_value(user) + ";PWD=" + odbc_value(secret)
        + ";Encrypt=yes;TrustServerCertificate=no;ApplicationIntent=ReadOnly;"
    )
    db = pyodbc.connect(connect, timeout=8, autocommit=True)
    try:
        db.timeout = 90
        cursor = db.cursor()
        if cursor.execute("SELECT DB_NAME()").fetchval() != "Jawafa_DB":
            raise RuntimeError("UNEXPECTED_SOURCE_DATABASE")
        if args.command == "describe":
            for obj in args.objects:
                schema, name = obj.split(".")
                identifier(schema)
                identifier(name)
                info = cursor.execute("""
                    SELECT o.type_desc AS object_type,c.name AS column_name,
                           t.name AS data_type,c.is_nullable
                    FROM sys.objects o JOIN sys.schemas s ON o.schema_id=s.schema_id
                    LEFT JOIN sys.columns c ON c.object_id=o.object_id
                    LEFT JOIN sys.types t ON t.user_type_id=c.user_type_id
                    WHERE s.name=? AND o.name=? ORDER BY c.column_id
                """, schema, name)
                print(json.dumps({obj: [list(row) for row in info]}, ensure_ascii=False))
            return
        db.autocommit = False
        cursor.execute("SET TRANSACTION ISOLATION LEVEL SNAPSHOT")
        mapping = json.loads(args.mapping.read_text(encoding="utf-8"))
        snapshot = export(cursor, mapping)
        db.rollback()
        raw = json.dumps(snapshot, ensure_ascii=False, separators=(",", ":"), default=str).encode("utf-8")
        descriptor = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as f:
            f.write(raw)
        print(json.dumps({"sha256": sha256(raw).hexdigest(), **snapshot["counts"]}))
    finally:
        db.close()


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        safe = str(error)
        print(safe if re.fullmatch(r"[A-Z_]+", safe) else "SOURCE_EXPORT_FAILED: " + type(error).__name__,
              file=sys.stderr)
        sys.exit(1)
