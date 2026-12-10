#!/usr/bin/env python3
"""Export macOS Text Replacements SQLite data to canonical JSON.

This script opens Apple's current local Text Replacements database in read-only
mode and exports shortcut/phrase pairs along with synced CloudKit timestamps
(`ZREMOTERECORDINFO` RecordCtime/RecordMtime, falling back to local `ZTIMESTAMP`
only when CloudKit metadata is absent or unparseable). It does not modify
Apple's database.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import pathlib
import plistlib
import sqlite3
import sys
import uuid


DEFAULT_DB = pathlib.Path("~/Library/KeyboardServices/TextReplacements.db").expanduser()
SCHEMA = "keyboard-replacements.v1"
APPLE_EPOCH = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)


def now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def stable_id(shortcut: str, phrase: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"keyboard-replacements:{shortcut}\0{phrase}"))


def connect_readonly(path: pathlib.Path) -> sqlite3.Connection:
    if not path.exists():
        raise FileNotFoundError(f"Text Replacements database not found: {path}")
    uri = f"file:{path}?mode=ro"
    return sqlite3.connect(uri, uri=True)


def core_data_to_datetime(raw: object) -> dt.datetime | None:
    if isinstance(raw, bool) or not isinstance(raw, (int, float)):
        return None
    val = float(raw)
    if not math.isfinite(val):
        return None
    try:
        return APPLE_EPOCH + dt.timedelta(seconds=val)
    except OverflowError:
        return None


def format_iso_utc(when: dt.datetime | None) -> str | None:
    if when is None:
        return None
    utc = when.astimezone(dt.timezone.utc)
    ms = round(utc.microsecond / 1000)
    if ms == 1000:
        utc = (utc + dt.timedelta(seconds=1)).replace(microsecond=0)
        ms = 0
    else:
        utc = utc.replace(microsecond=ms * 1000)
    if ms:
        return utc.strftime("%Y-%m-%dT%H:%M:%S.") + f"{ms:03d}Z"
    return utc.strftime("%Y-%m-%dT%H:%M:%SZ")


def _resolve_archived_date(top: dict, objects: list, key: str) -> dt.datetime | None:
    ref = top.get(key)
    if isinstance(ref, plistlib.UID):
        if 0 <= ref.data < len(objects):
            obj = objects[ref.data]
        else:
            return None
    else:
        obj = ref

    if isinstance(obj, dict):
        return core_data_to_datetime(obj.get("NS.time"))
    if isinstance(obj, dt.datetime):
        return obj.astimezone(dt.timezone.utc) if obj.tzinfo else obj.replace(tzinfo=dt.timezone.utc)
    return None


def extract_cloudkit_timestamps(blob: object) -> tuple[dt.datetime | None, dt.datetime | None]:
    """Extract (RecordCtime, RecordMtime) from an NSKeyedArchiver CKRecord blob."""
    if not isinstance(blob, (bytes, bytearray, memoryview)) or not blob:
        return (None, None)
    try:
        plist = plistlib.loads(bytes(blob))
    except Exception:
        return (None, None)
    if not isinstance(plist, dict):
        return (None, None)
    top = plist.get("$top")
    objects = plist.get("$objects")
    if not isinstance(top, dict) or not isinstance(objects, list):
        return (None, None)
    ctime = _resolve_archived_date(top, objects, "RecordCtime")
    mtime = _resolve_archived_date(top, objects, "RecordMtime")
    return (ctime, mtime)


def resolve_row_timestamps(
    remote_blob: object,
    ztimestamp: object,
) -> tuple[dt.datetime | None, dt.datetime | None, str | None]:
    """Return (created_dt, updated_dt, timestamp_source) for one DB row.

    Prefer synced CloudKit RecordCtime/RecordMtime over local ZTIMESTAMP so a
    prior bulk rewrite of ZTIMESTAMP cannot masquerade as recent edits.
    """
    ctime, mtime = extract_cloudkit_timestamps(remote_blob)
    if ctime is not None or mtime is not None:
        return (ctime, mtime if mtime is not None else ctime, "cloudkit")
    local_dt = core_data_to_datetime(ztimestamp)
    if local_dt is not None:
        return (None, local_dt, "local")
    return (None, None, None)


def _merge_same_phrase_timestamps(
    existing: tuple[dt.datetime | None, dt.datetime | None, str | None],
    incoming: tuple[dt.datetime | None, dt.datetime | None, str | None],
) -> tuple[dt.datetime | None, dt.datetime | None, str | None]:
    """Merge timestamps for duplicate active rows that share the exact same phrase.

    CloudKit provenance always takes priority over local ZTIMESTAMP fallback so
    an unsynced/flattened local clock never contaminates synced CloudKit dates.
    """
    ec, eu, es = existing
    ic, iu, isrc = incoming

    if es == "cloudkit" and isrc != "cloudkit":
        return existing
    if isrc == "cloudkit" and es != "cloudkit":
        return incoming
    if es is None:
        return incoming
    if isrc is None:
        return existing

    # Same provenance (both "cloudkit" or both "local").
    merged_c = min(c for c in (ec, ic) if c is not None) if (ec is not None or ic is not None) else None
    merged_u = max(u for u in (eu, iu) if u is not None) if (eu is not None or iu is not None) else None
    return (merged_c, merged_u, es)


def export_items(db_path: pathlib.Path) -> list[dict]:
    with connect_readonly(db_path) as conn:
        # Skip CloudKit tombstones; exporting them would resurrect deletes on re-apply.
        columns = {row[1] for row in conn.execute("PRAGMA table_info(ZTEXTREPLACEMENTENTRY);")}
        where = "WHERE COALESCE(ZWASDELETED, 0) = 0 " if "ZWASDELETED" in columns else ""
        ts_expr = "ZTIMESTAMP" if "ZTIMESTAMP" in columns else "NULL"
        remote_expr = "ZREMOTERECORDINFO" if "ZREMOTERECORDINFO" in columns else "NULL"
        order_by = "ORDER BY ZSHORTCUT COLLATE NOCASE, Z_PK" if "Z_PK" in columns else "ORDER BY ZSHORTCUT COLLATE NOCASE"
        query = (
            f"SELECT ZSHORTCUT, ZPHRASE, {ts_expr}, {remote_expr} "
            f"FROM ZTEXTREPLACEMENTENTRY {where}{order_by};"
        )
        rows = conn.execute(query).fetchall()

    items: list[dict] = []
    kept: dict[str, tuple[dict, tuple[dt.datetime | None, dt.datetime | None, str | None]]] = {}
    for shortcut, phrase, ztimestamp, remote_blob in rows:
        if shortcut is None or phrase is None:
            continue
        shortcut = str(shortcut)
        phrase = str(phrase)
        row_ts = resolve_row_timestamps(remote_blob, ztimestamp)

        # A macOS DB can carry duplicate active shortcuts (sync conflicts); emitting both
        # produces JSON the shared preflight rejects, blocking every later edit/lint/push.
        # Keep first-row content selection aligned with json_to_apple_sqlite.py so no-op
        # Apply never triggers spurious updates, and merge timestamps only when the
        # duplicate row carries the exact same phrase.
        if shortcut in kept:
            print(f"warning: skipping duplicate shortcut on export: {shortcut!r}", file=sys.stderr)
            kept_item, kept_ts = kept[shortcut]
            if phrase == kept_item["phrase"]:
                merged = _merge_same_phrase_timestamps(kept_ts, row_ts)
                kept[shortcut] = (kept_item, merged)
                kept_item["created_at"] = format_iso_utc(merged[0])
                kept_item["updated_at"] = format_iso_utc(merged[1])
                kept_item["timestamp_source"] = merged[2]
            continue

        item = {
            "id": stable_id(shortcut, phrase),
            "shortcut": shortcut,
            "phrase": phrase,
            "enabled": True,
            "group": None,
            "notes": None,
            "created_at": format_iso_utc(row_ts[0]),
            "updated_at": format_iso_utc(row_ts[1]),
            "timestamp_source": row_ts[2],
        }
        kept[shortcut] = (item, row_ts)
        items.append(item)
    return items


def main() -> int:
    parser = argparse.ArgumentParser(description="Export macOS native Text Replacements to canonical JSON.")
    parser.add_argument("--db", type=pathlib.Path, default=DEFAULT_DB, help=f"Path to TextReplacements.db. Default: {DEFAULT_DB}")
    parser.add_argument("--output", "-o", type=pathlib.Path, required=True, help="Output JSON path.")
    args = parser.parse_args()

    try:
        items = export_items(args.db.expanduser())
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    payload = {
        "schema": SCHEMA,
        "source": "macos-text-replacements",
        "native_db": str(args.db.expanduser()),
        "generated_at": now_iso(),
        "items": items,
    }

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"exported {len(items)} replacements to {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
