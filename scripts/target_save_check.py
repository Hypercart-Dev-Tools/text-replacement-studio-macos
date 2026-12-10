#!/usr/bin/env python3
"""Mock target-save harness for the direct SQLite writer and exporter.

`json_to_apple_sqlite.py --apply` mutates Apple's live Core Data store, so it
can't be tested against the real target. This builds a throwaway DB with the
columns the writer actually touches, runs the REAL CLI against it via
subprocess, and asserts the end state — surfacing any error in the scary path.

    python3 scripts/target_save_check.py        # exit 0 = all green

ponytail: mocks the columns the writer/exporter read/write (Z_PK, Z_ENT, ZSHORTCUT,
ZPHRASE, ZWASDELETED, ZTIMESTAMP, ZREMOTERECORDINFO, ...), not a byte-for-byte
Core Data replica.
"""

from __future__ import annotations

import datetime as dt
import json
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
ENTITY = 4
APPLE_EPOCH = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)


def make_cloudkit_blob(ctime: float | None = None, mtime: float | None = None) -> bytes:
    """Build an NSKeyedArchiver binary plist matching Apple's CKRecord ZREMOTERECORDINFO shape."""
    objects: list[object] = ["$null", {"$classname": "NSDate", "$classes": ["NSDate", "NSObject"]}]
    top: dict[str, object] = {}
    if ctime is not None:
        top["RecordCtime"] = plistlib.UID(len(objects))
        objects.append({"NS.time": float(ctime), "$class": plistlib.UID(1)})
    if mtime is not None:
        top["RecordMtime"] = plistlib.UID(len(objects))
        objects.append({"NS.time": float(mtime), "$class": plistlib.UID(1)})
    archive = {
        "$version": 100000,
        "$archiver": "NSKeyedArchiver",
        "$top": top,
        "$objects": objects,
    }
    return plistlib.dumps(archive, fmt=plistlib.FMT_BINARY)


def make_mock_db(
    path: Path,
    rows: list[tuple],
) -> None:
    """Create a mock Core Data DB.

    Each row is either `(shortcut, phrase)` or `(shortcut, phrase, ztimestamp, remote_blob)`.
    """
    conn = sqlite3.connect(path)
    conn.executescript(
        """
        CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
        CREATE TABLE ZTEXTREPLACEMENTENTRY (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZWASDELETED INTEGER, ZNEEDSSAVETOCLOUD INTEGER, ZTIMESTAMP TIMESTAMP,
            ZSHORTCUT VARCHAR, ZPHRASE VARCHAR, ZUNIQUENAME VARCHAR, ZREMOTERECORDINFO BLOB
        );
        """
    )
    for i, row in enumerate(rows, start=1):
        if len(row) == 2:
            sc, ph = row
            zts, blob = 0.0, None
        else:
            sc, ph, zts, blob = row
        conn.execute(
            "INSERT INTO ZTEXTREPLACEMENTENTRY "
            "(Z_PK,Z_ENT,Z_OPT,ZWASDELETED,ZNEEDSSAVETOCLOUD,ZTIMESTAMP,ZSHORTCUT,ZPHRASE,ZUNIQUENAME,ZREMOTERECORDINFO) "
            "VALUES (?,?,?,?,?,?,?,?,?,?)",
            (i, ENTITY, 1, 0, 0, zts, sc, ph, f"UUID-{i}", blob),
        )
    conn.execute(
        "INSERT INTO Z_PRIMARYKEY (Z_ENT,Z_NAME,Z_SUPER,Z_MAX) VALUES (?,?,?,?)",
        (ENTITY, "TextReplacementEntry", 0, len(rows)),
    )
    conn.commit()
    conn.close()


def active(path: Path) -> dict[str, str]:
    conn = sqlite3.connect(path)
    try:
        return dict(
            conn.execute(
                "SELECT ZSHORTCUT, ZPHRASE FROM ZTEXTREPLACEMENTENTRY WHERE COALESCE(ZWASDELETED,0)=0"
            ).fetchall()
        )
    finally:
        conn.close()


def active_timestamps(path: Path) -> list[tuple[int, str, float | None]]:
    conn = sqlite3.connect(path)
    try:
        return conn.execute(
            "SELECT Z_PK, ZSHORTCUT, ZTIMESTAMP FROM ZTEXTREPLACEMENTENTRY "
            "WHERE COALESCE(ZWASDELETED,0)=0 ORDER BY Z_PK"
        ).fetchall()
    finally:
        conn.close()


def tombstoned(path: Path) -> set[str]:
    conn = sqlite3.connect(path)
    try:
        return {r[0] for r in conn.execute("SELECT ZSHORTCUT FROM ZTEXTREPLACEMENTENTRY WHERE ZWASDELETED=1")}
    finally:
        conn.close()


def write_json(path: Path, items: list[dict]) -> None:
    path.write_text(json.dumps({"schema": "keyboard-replacements.v1", "items": items}), encoding="utf-8")


def run(script: str, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, str(SCRIPTS / script), *args], capture_output=True, text=True)


def save(db: Path, inp: Path, backup: Path, strategy: str = "merge", apply: bool = True) -> subprocess.CompletedProcess:
    args = [str(inp), "--db", str(db), "--backup-dir", str(backup), "--strategy", strategy]
    if apply:
        args.append("--apply")
    return run("json_to_apple_sqlite.py", *args)


def soft_delete(path: Path, shortcut: str) -> None:
    conn = sqlite3.connect(path)
    try:
        conn.execute("UPDATE ZTEXTREPLACEMENTENTRY SET ZWASDELETED=1 WHERE ZSHORTCUT=?", (shortcut,))
        conn.commit()
    finally:
        conn.close()


def active_count(path: Path, shortcut: str) -> int:
    conn = sqlite3.connect(path)
    try:
        return conn.execute(
            "SELECT COUNT(*) FROM ZTEXTREPLACEMENTENTRY WHERE ZSHORTCUT=? AND COALESCE(ZWASDELETED,0)=0",
            (shortcut,),
        ).fetchone()[0]
    finally:
        conn.close()


def active_entity(path: Path, shortcut: str) -> int:
    conn = sqlite3.connect(path)
    try:
        return conn.execute(
            "SELECT Z_ENT FROM ZTEXTREPLACEMENTENTRY WHERE ZSHORTCUT=? AND COALESCE(ZWASDELETED,0)=0",
            (shortcut,),
        ).fetchone()[0]
    finally:
        conn.close()


def active_pk(path: Path, shortcut: str) -> int:
    conn = sqlite3.connect(path)
    try:
        return conn.execute(
            "SELECT Z_PK FROM ZTEXTREPLACEMENTENTRY WHERE ZSHORTCUT=? AND COALESCE(ZWASDELETED,0)=0",
            (shortcut,),
        ).fetchone()[0]
    finally:
        conn.close()


def set_zmax(path: Path, value: int) -> None:
    conn = sqlite3.connect(path)
    try:
        conn.execute("UPDATE Z_PRIMARYKEY SET Z_MAX=? WHERE Z_ENT=?", (value, ENTITY))
        conn.commit()
    finally:
        conn.close()


# --- scenarios ---------------------------------------------------------------

def test_dry_run_never_mutates(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way")])
    inp = tmp / "in.json"
    write_json(inp, [{"shortcut": "omw", "phrase": "CHANGED"}, {"shortcut": "new", "phrase": "x"}])
    before = active(db)
    r = save(db, inp, tmp / "bak", apply=False)
    assert r.returncode == 0, r.stderr
    assert "plan:" in r.stdout, r.stdout
    assert active(db) == before, "dry-run mutated the DB"
    assert not (tmp / "bak").exists(), "dry-run created a backup"


def test_merge_add_update_skip(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way"), ("ty", "thanks")])
    inp = tmp / "in.json"
    write_json(inp, [
        {"shortcut": "omw", "phrase": "on my way"},     # skip (unchanged)
        {"shortcut": "ty", "phrase": "thank you"},       # update
        {"shortcut": "brb", "phrase": "be right back"},  # add
    ])
    r = save(db, inp, tmp / "bak", "merge")
    assert r.returncode == 0, r.stderr
    assert active(db) == {"omw": "on my way", "ty": "thank you", "brb": "be right back"}
    assert list((tmp / "bak").iterdir()), "no backup created on --apply"


def test_replace_soft_deletes_missing(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way"), ("ty", "thanks"), ("brb", "be right back")])
    inp = tmp / "in.json"
    write_json(inp, [{"shortcut": "omw", "phrase": "on my way"}])
    r = save(db, inp, tmp / "bak", "replace")
    assert r.returncode == 0, r.stderr
    assert active(db) == {"omw": "on my way"}
    assert tombstoned(db) == {"ty", "brb"}, "missing shortcuts should be soft-deleted, not hard-deleted"


def test_bad_input_rejected_before_write(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way")])
    before = active(db)
    inp = tmp / "in.json"
    write_json(inp, [{"shortcut": "dup", "phrase": "a"}, {"shortcut": "dup", "phrase": "b"}, {"shortcut": "e", "phrase": ""}])
    r = save(db, inp, tmp / "bak", "merge")
    assert r.returncode != 0, "bad input must fail"
    assert "duplicate" in r.stderr or "phrase is empty" in r.stderr, r.stderr
    assert active(db) == before, "DB changed even though preflight rejected the input"
    assert not (tmp / "bak").exists(), "backup created for a save that never happened"


def test_tombstone_not_resurrected_on_export(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way"), ("ty", "thanks")])
    write_json(tmp / "in.json", [{"shortcut": "omw", "phrase": "on my way"}])
    save(db, tmp / "in.json", tmp / "bak", "replace")  # soft-deletes 'ty'
    out = tmp / "export.json"
    r = run("native_to_json.py", "--db", str(db), "-o", str(out))
    assert r.returncode == 0, r.stderr
    exported = {i["shortcut"] for i in json.loads(out.read_text())["items"]}
    assert exported == {"omw"}, f"tombstoned shortcut leaked back into export: {exported}"


def test_readd_does_not_revive_tombstone(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way"), ("foo", "old foo")])
    soft_delete(db, "foo")  # prior delete / CloudKit tombstone
    assert active(db) == {"omw": "on my way"} and tombstoned(db) == {"foo"}
    write_json(tmp / "a.json", [{"shortcut": "omw", "phrase": "on my way"}, {"shortcut": "foo", "phrase": "new foo"}])
    assert save(db, tmp / "a.json", tmp / "b1", "merge").returncode == 0
    write_json(tmp / "b.json", [{"shortcut": "omw", "phrase": "on my way"}, {"shortcut": "foo", "phrase": "edited foo"}])
    assert save(db, tmp / "b.json", tmp / "b2", "merge").returncode == 0
    assert active(db) == {"omw": "on my way", "foo": "edited foo"}
    assert active_count(db, "foo") == 1, "edit revived the tombstone -> duplicate active 'foo'"


def test_entity_inferred_from_tombstones_after_replace_all(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way")])  # seeded with Z_ENT == ENTITY
    write_json(tmp / "empty.json", [])
    assert save(db, tmp / "empty.json", tmp / "b1", "replace").returncode == 0
    assert active(db) == {} and tombstoned(db) == {"omw"}  # table now holds only a tombstone
    write_json(tmp / "new.json", [{"shortcut": "new", "phrase": "x"}])
    assert save(db, tmp / "new.json", tmp / "b2", "merge").returncode == 0
    assert active(db) == {"new": "x"}
    assert active_entity(db, "new") == ENTITY, "insert after replace-all used wrong Z_ENT (ignored tombstone metadata)"


def test_pk_respects_z_primarykey_zmax(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("omw", "on my way")])  # Z_PK = 1
    set_zmax(db, 100)  # prior allocations / hard-deletes left Z_MAX ahead of MAX(Z_PK)
    write_json(tmp / "in.json", [{"shortcut": "omw", "phrase": "on my way"}, {"shortcut": "new", "phrase": "x"}])
    assert save(db, tmp / "in.json", tmp / "b", "merge").returncode == 0
    assert active_pk(db, "new") > 100, "new Z_PK reused an allocated key (ignored Z_PRIMARYKEY.Z_MAX)"


def test_export_dedupes_duplicate_shortcuts(tmp: Path) -> None:
    db = tmp / "mock.db"
    make_mock_db(db, [("dup", "a"), ("dup", "b"), ("omw", "on my way")])  # two active 'dup' rows
    out = tmp / "export.json"
    r = run("native_to_json.py", "--db", str(db), "-o", str(out))
    assert r.returncode == 0, r.stderr
    shortcuts = [i["shortcut"] for i in json.loads(out.read_text())["items"]]
    assert shortcuts.count("dup") == 1, f"export did not dedupe duplicate shortcut: {shortcuts}"
    assert "duplicate" in r.stderr.lower(), "no warning emitted for the dropped duplicate"


def test_export_reads_cloudkit_timestamps_and_ignores_flattened_ztimestamp(tmp: Path) -> None:
    db = tmp / "mock.db"
    # ctime: 2025-01-15T12:00:00.250Z, mtime: 2026-06-01T08:30:00Z, ZTIMESTAMP: 2026-12-10T00:00:00Z (flattened bulk write)
    ctime = (dt.datetime(2025, 1, 15, 12, 0, 0, 250_000, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    mtime = (dt.datetime(2026, 6, 1, 8, 30, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    flattened_zts = (dt.datetime(2026, 12, 10, 0, 0, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    local_zts = (dt.datetime(2026, 12, 9, 21, 15, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()

    make_mock_db(db, [
        ("ck", "synced phrase", flattened_zts, make_cloudkit_blob(ctime=ctime, mtime=mtime)),
        ("local", "unsynced local", local_zts, None),
        ("corrupt", "corrupt blob", local_zts, b"not-a-valid-bplist"),
        ("nodate", "no dates", None, None),
    ])

    out = tmp / "export.json"
    r = run("native_to_json.py", "--db", str(db), "-o", str(out))
    assert r.returncode == 0, r.stderr
    items = {i["shortcut"]: i for i in json.loads(out.read_text())["items"]}

    assert items["ck"]["created_at"] == "2025-01-15T12:00:00.250Z", items["ck"]
    assert items["ck"]["updated_at"] == "2026-06-01T08:30:00Z", items["ck"]
    assert items["ck"]["timestamp_source"] == "cloudkit", items["ck"]

    assert items["local"]["created_at"] is None, items["local"]
    assert items["local"]["updated_at"] == "2026-12-09T21:15:00Z", items["local"]
    assert items["local"]["timestamp_source"] == "local", items["local"]

    assert items["corrupt"]["created_at"] is None, items["corrupt"]
    assert items["corrupt"]["updated_at"] == "2026-12-09T21:15:00Z", items["corrupt"]
    assert items["corrupt"]["timestamp_source"] == "local", items["corrupt"]

    assert items["nodate"]["created_at"] is None, items["nodate"]
    assert items["nodate"]["updated_at"] is None, items["nodate"]
    assert items["nodate"]["timestamp_source"] is None, items["nodate"]


def test_export_duplicate_timestamp_merge_and_divergent_noop_apply(tmp: Path) -> None:
    db = tmp / "mock.db"
    t1 = (dt.datetime(2025, 1, 1, 0, 0, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    t2 = (dt.datetime(2025, 6, 1, 0, 0, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    t3 = (dt.datetime(2026, 12, 5, 10, 0, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()
    t_local = (dt.datetime(2026, 12, 9, 10, 0, 0, tzinfo=dt.timezone.utc) - APPLE_EPOCH).total_seconds()

    make_mock_db(db, [
        # Identical-phrase duplicate: older first row + newer second row -> merge min(ctime), max(mtime)
        ("same_ck", "same text", t_local, make_cloudkit_blob(ctime=t2, mtime=t2)),
        ("same_ck", "same text", t_local, make_cloudkit_blob(ctime=t1, mtime=t3)),
        # Identical-phrase local + CloudKit duplicate -> CloudKit wins over local
        ("same_mix", "mix text", t_local, None),
        ("same_mix", "mix text", t_local, make_cloudkit_blob(ctime=t1, mtime=t2)),
        # Divergent-phrase duplicate: must keep FIRST row content and NOT merge second row's timestamps
        ("diff", "first phrase", t1, make_cloudkit_blob(ctime=t1, mtime=t1)),
        ("diff", "second phrase", t3, make_cloudkit_blob(ctime=t2, mtime=t3)),
    ])

    out = tmp / "export.json"
    r = run("native_to_json.py", "--db", str(db), "-o", str(out))
    assert r.returncode == 0, r.stderr
    items = {i["shortcut"]: i for i in json.loads(out.read_text())["items"]}

    assert items["same_ck"]["created_at"] == "2025-01-01T00:00:00Z", items["same_ck"]
    assert items["same_ck"]["updated_at"] == "2026-12-05T10:00:00Z", items["same_ck"]
    assert items["same_ck"]["timestamp_source"] == "cloudkit", items["same_ck"]

    assert items["same_mix"]["created_at"] == "2025-01-01T00:00:00Z", items["same_mix"]
    assert items["same_mix"]["updated_at"] == "2025-06-01T00:00:00Z", items["same_mix"]
    assert items["same_mix"]["timestamp_source"] == "cloudkit", items["same_mix"]

    assert items["diff"]["phrase"] == "first phrase", items["diff"]
    assert items["diff"]["updated_at"] == "2025-01-01T00:00:00Z", items["diff"]

    # Unchanged Apply of exported JSON must remain a true no-op on divergent duplicates (preserves ZTIMESTAMP).
    before_ts = active_timestamps(db)
    r_apply = save(db, out, tmp / "bak", "merge", apply=True)
    assert r_apply.returncode == 0, r_apply.stderr
    assert active_timestamps(db) == before_ts, "no-op apply mutated timestamps on duplicate-shortcut DB"


def main() -> int:
    tests = [
        test_dry_run_never_mutates,
        test_merge_add_update_skip,
        test_replace_soft_deletes_missing,
        test_bad_input_rejected_before_write,
        test_tombstone_not_resurrected_on_export,
        test_readd_does_not_revive_tombstone,
        test_entity_inferred_from_tombstones_after_replace_all,
        test_pk_respects_z_primarykey_zmax,
        test_export_dedupes_duplicate_shortcuts,
        test_export_reads_cloudkit_timestamps_and_ignores_flattened_ztimestamp,
        test_export_duplicate_timestamp_merge_and_divergent_noop_apply,
    ]
    failures = 0
    for t in tests:
        tmp = Path(tempfile.mkdtemp(prefix="target-save-"))
        try:
            t(tmp)
            print(f"  PASS   {t.__name__}")
        except AssertionError as exc:
            failures += 1
            print(f"  FAIL   {t.__name__}: {exc}")
        except Exception as exc:  # surface any unexpected error in the save path
            failures += 1
            print(f"  ERROR  {t.__name__}: {type(exc).__name__}: {exc}")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    print(f"\n{len(tests) - failures}/{len(tests)} passed")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
