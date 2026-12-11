"""全文搜索：SQLite FTS5 + trigram（中文可用）。按文件大小和修改时间增量索引。"""

from __future__ import annotations

import re
import sqlite3

from body.core import HOME, records, render, state

SOURCES = ("transcripts", "memory", "diary", "ledger", "self")


def _db() -> sqlite3.Connection:
    con = sqlite3.connect(state("search.db"))
    con.execute("CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, sig TEXT)")
    con.execute("CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(path UNINDEXED, loc UNINDEXED, body, tokenize='trigram')")
    return con


def _chunks(path, rel):
    if path.suffix == ".jsonl":
        for i, r in enumerate(records(path), 1):
            yield rel, str(i), render(r)
        return
    line = 1
    for para in re.split(r"\n\s*\n", path.read_text(encoding="utf-8", errors="replace")):
        if para.strip():
            yield rel, str(line), para.strip()
        line += para.count("\n") + 2


def reindex() -> None:
    con = _db()
    known, seen = dict(con.execute("SELECT path, sig FROM files")), set()
    for src in SOURCES:
        for p in (HOME / src).rglob("*") if (HOME / src).exists() else []:
            if p.suffix not in (".md", ".jsonl") or not p.is_file():
                continue
            rel = str(p.relative_to(HOME))
            seen.add(rel)
            sig = f"{p.stat().st_size}:{int(p.stat().st_mtime)}"
            if known.get(rel) != sig:
                con.execute("DELETE FROM docs WHERE path=?", (rel,))
                con.executemany("INSERT INTO docs VALUES (?,?,?)", _chunks(p, rel))
                con.execute("INSERT OR REPLACE INTO files VALUES (?,?)", (rel, sig))
    for rel in set(known) - seen:
        con.execute("DELETE FROM docs WHERE path=?", (rel,))
        con.execute("DELETE FROM files WHERE path=?", (rel,))
    con.commit()
    con.close()


def search(query: str, limit: int = 20) -> str:
    reindex()
    terms = query.split()
    if not terms:
        return "要给关键词"
    con = _db()
    if all(len(t) >= 3 for t in terms):
        rows = con.execute(
            "SELECT path, loc, snippet(docs, 2, '【', '】', '…', 24) FROM docs WHERE docs MATCH ? ORDER BY rank LIMIT ?",
            (" AND ".join('"' + t.replace('"', '""') + '"' for t in terms), limit)).fetchall()
    else:
        rows = con.execute(
            "SELECT path, loc, substr(body, 1, 200) FROM docs WHERE " + " AND ".join("body LIKE ?" for _ in terms) + " LIMIT ?",
            [f"%{t}%" for t in terms] + [limit]).fetchall()
    con.close()
    return "\n".join(f"{p}:{l}  {s}" for p, l, s in rows) or "没搜到。换个说法，或去掉语气词再试。"
