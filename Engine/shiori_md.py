#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
shiori_md.py — Shiori 2.0 Markdown bookmark format engine + Alfred backend.

Reads and writes the exact plain-text format documented at
https://aki-null.net/shiori/markdown-format so that the bookmark folder
remains 100% compatible with Shiori 2.0 (and any text editor).

Python 3.8+ standard library only; no third-party packages required.
"""

from __future__ import annotations

import argparse
import datetime as dt
import html
import html.parser
import json
import os
import re
import shutil
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

# ---------------------------------------------------------------------------
# Format constants (from Shiori 2.0 markdown-format spec)
# ---------------------------------------------------------------------------

FILE_RE = re.compile(r"^(\d{4})(?:-part-(\d{2}))?\.md$")
HEADING_BRACKET_RE = re.compile(r"^##\s+\[(.+)\]\(<(.+)>\)\s*$")
HEADING_PLAIN_RE = re.compile(r"^##\s+\[(.+)\]\(([^)]+)\)\s*$")
ANY_H2_RE = re.compile(r"^##(?:\s|$)")
META_OPEN_RE = re.compile(r"^```yaml(?:\s+shiori)?\s*$")
META_CLOSE_RE = re.compile(r"^```\s*$")
MAX_BOOKMARKS_PER_FILE = 200
MAX_BYTES_PER_FILE = 1024 * 1024  # 1 MB
HEADER_LINES = ["---", "shiori_format_version: 1", "---", "# Bookmarks", ""]

DEFAULT_DIR = "~/Library/Application Support/Shiori Bookmarks"
ENV_DIR = "SHIORI_MD_DIR"
ENV_PRIVATE_DEFAULT = "SHIORI_PRIVATE_DEFAULT"

# ---------------------------------------------------------------------------
# Data model
# ---------------------------------------------------------------------------


@dataclass
class Bookmark:
    title: str
    url: str
    tags: List[str] = field(default_factory=list)
    created: str = ""
    updated: str = ""
    private: bool = True
    read_later: bool = False
    notes: str = ""
    extra: Dict[str, str] = field(default_factory=dict)
    file: str = ""
    line: int = 0

    def to_dict(self) -> Dict[str, Any]:
        return {
            "title": self.title,
            "url": self.url,
            "tags": self.tags,
            "created": self.created,
            "updated": self.updated,
            "private": self.private,
            "read_later": self.read_later,
            "notes": self.notes,
            "file": self.file,
            "line": self.line,
        }


@dataclass
class Segment:
    """One contiguous span of lines in a Markdown file."""

    kind: str  # "header" or "bookmark"
    lines: List[str]
    bookmark: Optional[Bookmark] = None


@dataclass
class MDFolder:
    path: Path

    def __post_init__(self) -> None:
        self.path = Path(os.path.expanduser(str(self.path)))
        self.path.mkdir(parents=True, exist_ok=True)

    def files(self) -> List[Path]:
        """Only Shiori's YYYY.md / YYYY-part-NN.md files are considered."""
        out = []
        for p in self.path.iterdir():
            if p.is_file() and FILE_RE.match(p.name):
                out.append(p)
        # Numeric part order: 2026.md (part 1) < 2026-part-02.md < 2026-part-03.md
        return sorted(
            out,
            key=lambda p: (int(FILE_RE.match(p.name).group(1)), int(FILE_RE.match(p.name).group(2) or 1)),
        )

    def year_files(self, year: int) -> List[Path]:
        return [p for p in self.files() if int(FILE_RE.match(p.name).group(1)) == year]

    def last_file_for_year(self, year: int) -> Optional[Path]:
        fs = self.year_files(year)
        return fs[-1] if fs else None

    def next_part_file(self, year: int) -> Path:
        fs = self.year_files(year)
        if not fs:
            return self.path / f"{year}.md"
        m = FILE_RE.match(fs[-1].name)
        n = int(m.group(2) or 1) + 1
        return self.path / f"{year}-part-{n:02d}.md"

    def load_file(self, path: Path) -> List[Segment]:
        try:
            raw = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            return [Segment("header", list(HEADER_LINES))]
        lines = raw.splitlines()
        segments: List[Segment] = []
        header: List[str] = []
        idx = 0
        # Header runs until the first H2 line.
        while idx < len(lines) and not ANY_H2_RE.match(lines[idx]):
            header.append(lines[idx])
            idx += 1
        segments.append(Segment("header", header or list(HEADER_LINES)))

        while idx < len(lines):
            start = idx
            m = HEADING_BRACKET_RE.match(lines[idx]) or HEADING_PLAIN_RE.match(lines[idx])
            if not m:
                # Unparseable H2 (or stray line): consume until next H2 so it
                # doesn't corrupt the following bookmark.
                idx += 1
                while idx < len(lines) and not ANY_H2_RE.match(lines[idx]):
                    idx += 1
                segments.append(Segment("orphan", lines[start:idx]))
                continue

            title, url = m.group(1).strip(), m.group(2).strip()
            bm = Bookmark(title=title, url=url, file=path.name, line=start + 1)
            idx += 1

            # Skip blank lines before the metadata fence.
            while idx < len(lines) and not lines[idx].strip():
                idx += 1
            if idx < len(lines) and META_OPEN_RE.match(lines[idx]):
                idx += 1
                meta_lines: List[str] = []
                while idx < len(lines) and not META_CLOSE_RE.match(lines[idx]):
                    meta_lines.append(lines[idx])
                    idx += 1
                if idx < len(lines):
                    idx += 1  # consume closing fence
                parse_metadata(meta_lines, bm)

            notes_lines: List[str] = []
            while idx < len(lines) and not ANY_H2_RE.match(lines[idx]):
                notes_lines.append(lines[idx])
                idx += 1
            # Shiori escapes a note line starting with ## as \##.
            notes_lines = [l[1:] if l.startswith("\\##") else l for l in notes_lines]
            bm.notes = "\n".join(notes_lines).strip()

            # Preserve trailing blank-line separator in the segment.
            seg_lines = list(lines[start:idx])
            segments.append(Segment("bookmark", seg_lines, bm))
        return segments

    def write_file(self, path: Path, segments: List[Segment]) -> None:
        out: List[str] = []
        for seg in segments:
            if seg.kind == "orphan":
                continue
            out.extend(seg.lines)
        while out and not out[-1].strip():
            out.pop()
        path.write_text("\n".join(out) + "\n", encoding="utf-8")

    def all_segments(self) -> List[Tuple[Path, List[Segment]]]:
        return [(p, self.load_file(p)) for p in self.files()]

    def bookmarks(self) -> List[Bookmark]:
        out: List[Bookmark] = []
        for _, segs in self.all_segments():
            for s in segs:
                if s.kind == "bookmark" and s.bookmark:
                    out.append(s.bookmark)
        return out

    def find_segment(self, url: str) -> Optional[Tuple[Path, List[Segment], int]]:
        for path, segs in self.all_segments():
            for i, s in enumerate(segs):
                if s.kind == "bookmark" and s.bookmark and s.bookmark.url == url:
                    return path, segs, i
        return None

    def upsert(self, bm: Bookmark, *, allow_update: bool = True) -> Tuple[Bookmark, str]:
        """Insert or update a bookmark; return (saved_bookmark, action)."""
        now = now_iso()
        found = self.find_segment(bm.url)
        if found:
            path, segs, i = found
            existing = segs[i].bookmark
            assert existing is not None
            if not allow_update:
                return existing, "exists"
            action = "updated"
            existing.title = bm.title or existing.title
            existing.tags = bm.tags if bm.tags is not None else existing.tags
            if bm.notes:
                existing.notes = bm.notes
            existing.updated = now
            existing.private = bm.private
            existing.read_later = bm.read_later
            segs[i].lines = serialize_bookmark(existing)
            self.write_file(path, segs)
            return existing, action

        if not bm.created:
            bm.created = now
        year = parse_year(bm.created)
        path = self.last_file_for_year(year)
        segs = self.load_file(path) if path else [Segment("header", list(HEADER_LINES))]
        if path is None:
            path = self.path / f"{year}.md"
        elif count_bookmarks(segs) >= MAX_BOOKMARKS_PER_FILE or path.stat().st_size >= MAX_BYTES_PER_FILE:
            path = self.next_part_file(year)
            segs = [Segment("header", list(HEADER_LINES))]

        segs.append(Segment("bookmark", serialize_bookmark(bm), bm))
        self.write_file(path, segs)
        return bm, "added"

    def delete(self, url: str) -> bool:
        found = self.find_segment(url)
        if not found:
            return False
        path, segs, i = found
        del segs[i]
        self.write_file(path, segs)
        return True

    def patch(self, url: str, **changes: Any) -> Optional[Bookmark]:
        found = self.find_segment(url)
        if not found:
            return None
        path, segs, i = found
        bm = segs[i].bookmark
        assert bm is not None
        for k, v in changes.items():
            if hasattr(bm, k):
                setattr(bm, k, v)
        bm.updated = now_iso()
        segs[i].lines = serialize_bookmark(bm)
        self.write_file(path, segs)
        return bm


# ---------------------------------------------------------------------------
# Metadata parsing / serialization (minimal YAML subset, no PyYAML needed)
# ---------------------------------------------------------------------------


def unquote(s: str) -> str:
    s = s.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        try:
            return json.loads(s) if s[0] == '"' else s[1:-1].replace("''", "'")
        except json.JSONDecodeError:
            return s[1:-1]
    return s


def parse_scalar(s: str) -> Any:
    s = s.strip()
    if not s:
        return ""
    if s[0] in ('"', "'"):
        return unquote(s)
    if s.startswith("[") and s.endswith("]"):
        inner = s[1:-1].strip()
        if not inner:
            return []
        try:
            return [unquote(x) if x.strip()[0] in ('"', "'") else x.strip() for x in split_flow(inner)]
        except Exception:
            return []
    low = s.lower()
    if low == "true":
        return True
    if low == "false":
        return False
    if low in ("null", "~"):
        return None
    return s


def split_flow(s: str) -> List[str]:
    """Split a JSON-ish flow sequence on top-level commas."""
    parts, buf, in_str, quote, esc = [], [], False, "", False
    for ch in s:
        if esc:
            buf.append(ch)
            esc = False
            continue
        if in_str:
            buf.append(ch)
            if ch == "\\":
                esc = True
            elif ch == quote:
                in_str = False
            continue
        if ch in ('"', "'"):
            in_str, quote = True, ch
            buf.append(ch)
        elif ch == ",":
            parts.append("".join(buf).strip())
            buf = []
        else:
            buf.append(ch)
    if buf:
        parts.append("".join(buf).strip())
    return parts


def parse_metadata(lines: List[str], bm: Bookmark) -> None:
    i = 0
    while i < len(lines):
        line = lines[i]
        if not line.strip() or line.strip().startswith("#"):
            i += 1
            continue
        m = re.match(r"^([A-Za-z0-9_\-]+)\s*:\s*(.*)$", line)
        if not m:
            i += 1
            continue
        key, val = m.group(1), m.group(2).strip()
        if val == "":
            # Possibly a block-style YAML list.
            items: List[str] = []
            j = i + 1
            while j < len(lines) and re.match(r"^\s+-\s+", lines[j]):
                items.append(unquote(re.sub(r"^\s+-\s+", "", lines[j])))
                j += 1
            if items:
                val = "[" + ", ".join(json.dumps(x, ensure_ascii=False) for x in items) + "]"
                i = j
                continue
        parsed = parse_scalar(val)
        if key == "tags":
            if isinstance(parsed, list):
                bm.tags = [str(x) for x in parsed]
            elif isinstance(parsed, str) and parsed:
                bm.tags = [x.strip() for x in parsed.split(",") if x.strip()]
        elif key == "created":
            bm.created = str(parsed or "")
        elif key == "updated":
            bm.updated = str(parsed or "")
        elif key == "private":
            bm.private = bool(parsed) if isinstance(parsed, bool) else str(parsed).lower() == "true"
        elif key == "read_later":
            bm.read_later = bool(parsed) if isinstance(parsed, bool) else str(parsed).lower() == "true"
        else:
            # Shiori preserves unknown fields; keep their raw text verbatim.
            bm.extra[key] = val
        i += 1


def serialize_bookmark(bm: Bookmark) -> List[str]:
    out = [f"## [{bm.title}](<{bm.url}>)", "", "```yaml shiori"]
    out.append("tags: " + json.dumps(bm.tags, ensure_ascii=False))
    out.append("created: " + json.dumps(bm.created, ensure_ascii=False))
    if bm.updated:
        out.append("updated: " + json.dumps(bm.updated, ensure_ascii=False))
    out.append("private: " + ("true" if bm.private else "false"))
    out.append("read_later: " + ("true" if bm.read_later else "false"))
    for k, v in bm.extra.items():
        if k not in ("tags", "created", "updated", "private", "read_later"):
            out.append(f"{k}: {v}")
    out.append("```")
    if bm.notes.strip():
        out.append("")
        for line in bm.notes.rstrip().splitlines():
            out.append("\\" + line if ANY_H2_RE.match(line) else line)
    out.append("")
    return out


def count_bookmarks(segs: List[Segment]) -> int:
    return sum(1 for s in segs if s.kind == "bookmark")


def now_iso() -> str:
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def parse_year(iso: str) -> int:
    try:
        return dt.datetime.fromisoformat(iso.replace("Z", "+00:00")).year
    except Exception:
        return dt.datetime.now().year


def parse_ts(iso: str) -> float:
    try:
        return dt.datetime.fromisoformat(iso.replace("Z", "+00:00")).timestamp()
    except Exception:
        return 0.0


def short_date(iso: str) -> str:
    try:
        return dt.datetime.fromisoformat(iso.replace("Z", "+00:00")).strftime("%Y-%m-%d")
    except Exception:
        return iso[:10] if iso else ""


# ---------------------------------------------------------------------------
# Search / filtering (Shiori-style abbreviations + field filters)
# ---------------------------------------------------------------------------


def subseq_score(q: str, text: str) -> float:
    """Subsequence match score: contiguous runs score higher than scattered hits."""
    q, text = q.casefold(), text.casefold()
    if not q:
        return 0.0
    if q in text:
        return 80.0 + min(20.0, 20.0 * (1.0 - text.find(q) / max(1, len(text))))
    ti = 0
    score, streak = 0.0, 0
    for ch in q:
        found = text.find(ch, ti)
        if found < 0:
            return 0.0
        if found == ti:
            streak += 1
            score += 6.0 + streak
        else:
            streak = 0
            score += 3.0
        ti = found + 1
    return score


def parse_query(query: str) -> Dict[str, Any]:
    spec: Dict[str, Any] = {
        "tags": [],
        "notes": [],
        "title_only": [],
        "url_only": [],
        "general": [],
        "read_later": None,
        "private": None,
    }
    for raw in query.split():
        tok = raw.strip()
        if not tok:
            continue
        low = tok.casefold()
        if low.startswith("#"):
            spec["tags"].append(tok[1:])
        elif low.startswith("tag:"):
            spec["tags"].append(tok[4:])
        elif low.startswith("notes:"):
            spec["notes"].append(tok[6:])
        elif low.startswith("n:"):
            spec["notes"].append(tok[2:])
        elif low.startswith("t:"):
            spec["title_only"].append(tok[2:])
        elif low.startswith("u:"):
            spec["url_only"].append(tok[2:])
        elif low in ("later", "read_later", "toread", "unread"):
            spec["read_later"] = True
        elif low in ("private", "priv"):
            spec["private"] = True
        elif low in ("public", "pub"):
            spec["private"] = False
        else:
            spec["general"].append(tok)
    return spec


def score_bookmark(bm: Bookmark, spec: Dict[str, Any]) -> float:
    if spec["read_later"] is not None and bm.read_later != spec["read_later"]:
        return -1.0
    if spec["private"] is not None and bm.private != spec["private"]:
        return -1.0

    tags_cf = [t.casefold() for t in bm.tags]
    for t in spec["tags"]:
        tc = t.casefold()
        if not any(tc in x or subseq_score(tc, x) >= 12 for x in tags_cf):
            return -1.0
    for n in spec["notes"]:
        if not n.casefold() in bm.notes.casefold():
            return -1.0
    for w in spec["title_only"]:
        if subseq_score(w, bm.title) <= 0:
            return -1.0
    for w in spec["url_only"]:
        if subseq_score(w, bm.url) <= 0:
            return -1.0

    total = 0.0
    for w in spec["general"]:
        s = max(
            subseq_score(w, bm.title),
            max((subseq_score(w, t) * 0.75 for t in bm.tags), default=0.0),
            subseq_score(w, bm.url) * 0.45,
            subseq_score(w, bm.notes) * 0.25,
        )
        if s <= 0:
            return -1.0
        total += s
    if bm.read_later:
        total += 5.0
    return total


USAGE_ENV = "SHIORI_USAGE_FILE"


def load_usage() -> Dict[str, int]:
    path = os.environ.get(USAGE_ENV)
    if not path:
        return {}
    try:
        with open(os.path.expanduser(path), encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def bump_usage(url: str) -> None:
    path = os.environ.get(USAGE_ENV)
    if not path or not url:
        return
    data = load_usage()
    try:
        data[url] = int(data.get(url, 0)) + 1
        target = Path(os.path.expanduser(path))
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    except Exception:
        pass


def search(folder: MDFolder, query: str, limit: int = 60, usage: Optional[Dict[str, int]] = None) -> List[Bookmark]:
    spec = parse_query(query)
    usage = usage or {}
    scored: List[Tuple[float, Bookmark]] = []
    for bm in folder.bookmarks():
        s = score_bookmark(bm, spec)
        if s >= 0:
            s += min(int(usage.get(bm.url, 0)), 20) * 0.6
            scored.append((s, bm))
    # Higher score first; tie-break by newest created date.
    scored.sort(key=lambda x: (-x[0], -parse_ts(x[1].created)))
    return [bm for _, bm in scored[:limit]]


# ---------------------------------------------------------------------------
# Alfred Script Filter JSON helpers
# ---------------------------------------------------------------------------


def alfred_item(title: str, subtitle: str, arg: str, **kw: Any) -> Dict[str, Any]:
    item: Dict[str, Any] = {"title": title, "subtitle": subtitle, "arg": arg, "valid": True}
    item.update(kw)
    return item


def alfred_error(msg: str) -> Dict[str, Any]:
    return {
        "items": [
            {
                "title": "Shiori MD: " + msg,
                "subtitle": "请检查 SHIORI_MD_DIR 变量与 Python 3 环境",
                "valid": False,
            }
        ]
    }


def emit_json(payload: Dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))
    sys.stdout.flush()


def action_arg(op: str, **kw: Any) -> str:
    return json.dumps({"op": op, **kw}, ensure_ascii=False)


def bm_to_item(bm: Bookmark) -> Dict[str, Any]:
    prefix = "⏳ " if bm.read_later else ("🔒 " if bm.private else "🔖 ")
    tag_str = " ".join("#" + t for t in bm.tags)
    note_first = next((l.strip() for l in bm.notes.splitlines() if l.strip()), "")
    parts = [bm.url]
    if tag_str:
        parts.append(tag_str)
    if bm.created:
        parts.append(short_date(bm.created))
    if note_first:
        parts.append(note_first[:60])
    subtitle = "  ·  ".join(parts)

    return alfred_item(
        title=prefix + bm.title,
        subtitle=subtitle,
        arg=action_arg("open", url=bm.url),
        uid="shiori-md:" + bm.url,
        match=" ".join([bm.title, bm.url, " ".join(bm.tags), bm.notes]),
        text={"copy": bm.url, "largetype": bm.title + "\n" + bm.url},
        mods={
            "cmd": {
                "arg": action_arg("copy", url=bm.url),
                "subtitle": "复制 URL：" + bm.url,
            },
            "alt": {
                "arg": action_arg("open_file", file=bm.file, line=bm.line),
                "subtitle": "在编辑器打开 " + bm.file + ":" + str(bm.line),
            },
            "ctrl": {
                "arg": action_arg("toggle_later", url=bm.url),
                "subtitle": "切换「稍后读」状态",
            },
            "shift": {
                "arg": action_arg("delete", url=bm.url),
                "subtitle": "删除这条书签（会弹确认）",
            },
        },
    )


# ---------------------------------------------------------------------------
# Browser current tab (AppleScript)
# ---------------------------------------------------------------------------

BROWSER_SCRIPTS = {
    "com.apple.Safari": 'tell application "Safari" to get {URL, name} of current tab of front window',
    "com.google.Chrome": 'tell application "Google Chrome" to get {URL, title} of active tab of front window',
    "com.arc.net": 'tell application "Arc" to get {URL, title} of active tab of front window',
    "com.brave.Browser": 'tell application "Brave Browser" to get {URL, title} of active tab of front window',
    "com.microsoft.edgemac": 'tell application "Microsoft Edge" to get {URL, title} of active tab of front window',
    "com.vivaldi.Vivaldi": 'tell application "Vivaldi" to get {URL, title} of active tab of front window',
    "org.mozilla.firefox": 'tell application "Firefox" to get URL of current tab of front window',
}


def frontmost_browser() -> str:
    try:
        import subprocess

        out = subprocess.check_output(
            ['osascript', '-e', 'tell application "System Events" to get bundle identifier of first process whose frontmost is true'],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=4,
        ).strip()
        return out
    except Exception:
        return ""


def current_page() -> Tuple[str, str]:
    """Return (url, title) of the frontmost browser tab; empty strings on failure."""
    import subprocess

    bid = frontmost_browser()
    ids = [bid] if bid in BROWSER_SCRIPTS else list(BROWSER_SCRIPTS.keys())
    for cand in ids:
        try:
            out = subprocess.check_output(
                ["osascript", "-e", BROWSER_SCRIPTS[cand]],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=5,
            ).strip()
            if not out:
                continue
            parts = [p.strip() for p in out.split(", ", 1)]
            url = parts[0].strip('{}"')
            title = parts[1].strip('}"') if len(parts) > 1 else ""
            if url.startswith("http://") or url.startswith("https://"):
                return url, title
        except Exception:
            continue
    return "", ""


# ---------------------------------------------------------------------------
# Pinboard HTML import
# ---------------------------------------------------------------------------


class PinboardParser(html.parser.HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.items: List[Bookmark] = []
        self.cur: Optional[Bookmark] = None
        self.in_a = False
        self.title_buf: List[str] = []
        self.in_dd = False
        self.dd_buf: List[str] = []

    def handle_starttag(self, tag: str, attrs: List[Tuple[str, Optional[str]]]) -> None:
        if tag.lower() in ("dt", "dl"):
            self._flush_dd()
        d = dict(attrs)
        low = {k.lower(): v for k, v in d.items()}
        if tag.lower() == "a" and "href" in low:
            self.cur = Bookmark(title="", url=low["href"] or "")
            self.in_a = True
            self.title_buf = []
            add_date = low.get("add_date") or ""
            if add_date.isdigit():
                try:
                    self.cur.created = dt.datetime.fromtimestamp(int(add_date)).astimezone().isoformat(timespec="seconds")
                except Exception:
                    pass
            tags = low.get("tags") or ""
            self.cur.tags = [t.strip() for t in tags.split(",") if t.strip()]
            self.cur.private = low.get("private") == "1"
            self.cur.read_later = low.get("toread") == "1"
        elif tag.lower() == "dd":
            self.in_dd = True
            self.dd_buf = []

    def handle_data(self, data: str) -> None:
        if self.in_a:
            self.title_buf.append(data)
        elif self.in_dd:
            self.dd_buf.append(data)

    def close(self) -> None:
        super().close()
        self._flush_dd()

    def _flush_dd(self) -> None:
        if not self.in_dd:
            return
        self.in_dd = False
        if self.items:
            note = html.unescape("".join(self.dd_buf)).strip()
            if note:
                self.items[-1].notes = (self.items[-1].notes + "\n" + note).strip()

    def handle_endtag(self, tag: str) -> None:
        low = tag.lower()
        if low == "a" and self.cur is not None:
            self.cur.title = html.unescape("".join(self.title_buf)).strip()
            self.in_a = False
            if self.cur.url and self.cur.title:
                self.items.append(self.cur)
            self.cur = None
        elif low in ("dd", "dt", "p", "dl"):
            # <DD> is implicitly closed by <DT>, <DD>, <P> or </DL> in Netscape exports.
            self._flush_dd()


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def get_folder(args: argparse.Namespace) -> MDFolder:
    path = getattr(args, "dir", None) or os.environ.get(ENV_DIR) or DEFAULT_DIR
    return MDFolder(path)


def cmd_search(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    try:
        bms = search(folder, " ".join(args.query), limit=args.limit, usage=load_usage())
        items = [bm_to_item(bm) for bm in bms]
        if not items:
            items = [
                alfred_item(
                    "没有匹配的书签",
                    "试试 tag:标签 / later / private / t:标题 / u:网址，或用 bma 添加当前网页",
                    "",
                    valid=False,
                )
            ]
        emit_json({"items": items})
    except Exception as e:
        emit_json(alfred_error(str(e)))


def cmd_add(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    raw = args.payload or sys.stdin.read()
    try:
        data = json.loads(raw)
        url = (data.get("url") or "").strip()
        title = (data.get("title") or "").strip()
        if not url:
            raise ValueError("缺少 URL")
        tags = data.get("tags") or []
        if isinstance(tags, str):
            tags = [t.strip() for t in re.split(r"[,，\s]+", tags) if t.strip()]
        note = data.get("note") or ""
        priv = data.get("private")
        if priv is None:
            priv = os.environ.get(ENV_PRIVATE_DEFAULT, "0").strip().lower() in ("1", "true", "yes")
        bm = Bookmark(
            title=title or url,
            url=url,
            tags=list(tags),
            created=now_iso(),
            private=bool(priv),
            read_later=bool(data.get("read_later", False)),
            notes=note,
        )
        saved, action = folder.upsert(bm)
        emit_json(
            {
                "items": [
                    alfred_item(
                        ("已更新" if action == "updated" else "已收藏") + "：" + saved.title,
                        saved.url + ("  ·  " + " ".join("#" + t for t in saved.tags) if saved.tags else ""),
                        saved.url,
                    )
                ]
            }
        )
    except Exception as e:
        emit_json(alfred_error(str(e)))


def cmd_add_preview(args: argparse.Namespace) -> None:
    url, title = current_page()
    query = " ".join(args.query).strip()
    tags: List[str] = []
    note = ""
    if query:
        if "|" in query:
            left, right = query.split("|", 1)
            tags = [t.strip() for t in re.split(r"[,，\s]+", left) if t.strip()]
            note = right.strip()
        else:
            tags = [t.strip() for t in re.split(r"[,，\s]+", query) if t.strip()]
    if not url:
        emit_json(
            {
                "items": [
                    alfred_item(
                        "无法获取当前浏览器页面",
                        "支持 Safari / Chrome / Arc / Brave / Edge / Vivaldi；也可先复制 URL 再运行 bma",
                        "",
                        valid=False,
                    )
                ]
            }
        )
        return
    default_priv = os.environ.get(ENV_PRIVATE_DEFAULT, "0").strip().lower() in ("1", "true", "yes")
    base = {"url": url, "title": title or url, "tags": tags, "note": note, "private": default_priv}
    subtitle = "  ·  ".join(
        x for x in [url, (" ".join("#" + t for t in tags) if tags else ""), (note[:50] if note else "")] if x
    )
    emit_json(
        {
            "items": [
                alfred_item(
                    "＋ " + (title or url),
                    subtitle,
                    action_arg("add", **base),
                    mods={
                        "cmd": {
                            "arg": action_arg("add", **{**base, "read_later": True}),
                            "subtitle": "收藏并标记为「稍后读」",
                        },
                        "alt": {
                            "arg": action_arg("add", **{**base, "private": not default_priv}),
                            "subtitle": "收藏并" + ("设为公开" if default_priv else "设为私密"),
                        },
                    },
                )
            ]
        }
    )


def cmd_add_current(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    url, title = current_page()
    if not url:
        print("Shiori MD: 无法读取当前浏览器标签页", file=sys.stderr)
        sys.exit(1)
    default_priv = os.environ.get(ENV_PRIVATE_DEFAULT, "0").strip().lower() in ("1", "true", "yes")
    bm = Bookmark(title=title or url, url=url, created=now_iso(), private=default_priv)
    saved, action = folder.upsert(bm)
    print(f"{action}: {saved.title} -> {saved.url}")


def cmd_act(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    try:
        data = json.loads(args.payload)
    except Exception as e:
        print("Shiori MD: 无效参数 " + str(e), file=sys.stderr)
        sys.exit(1)
    op = data.get("op")
    url = data.get("url", "")

    if op == "add":
        cmd_add(argparse.Namespace(dir=args.dir, payload=json.dumps(data, ensure_ascii=False)))
        return
    if op == "open" and url:
        import subprocess

        subprocess.run(["open", url], check=False)
        bump_usage(url)
        return
    if op in ("open_chrome", "open_safari", "open_browser", "open_chrome_incognito") and url:
        import subprocess

        app = {
            "open_chrome": "Google Chrome",
            "open_safari": "Safari",
            "open_browser": None,
            "open_chrome_incognito": "Google Chrome",
        }[op]
        cmd = ["open", "-a", app, url] if app else ["open", url]
        if op == "open_chrome_incognito":
            cmd = ["open", "-a", "Google Chrome", "--args", "--incognito", url]
        subprocess.run(cmd, check=False)
        bump_usage(url)
        return
    if op == "copy" and url:
        import subprocess

        subprocess.run(["pbcopy"], input=url.encode("utf-8"), check=False)
        return
    if op == "open_file" and data.get("file"):
        import subprocess

        target = folder.path / data["file"]
        line = data.get("line", 1)
        # Prefer $EDITOR if set, otherwise default text editor.
        editor = os.environ.get("SHIORI_EDITOR") or os.environ.get("EDITOR") or "open"
        if editor == "open":
            subprocess.run(["open", "-a", "TextEdit", str(target)], check=False)
        else:
            subprocess.run([*editor.split(), f"+{line}", str(target)], check=False)
        return
    if op == "toggle_later" and url:
        found = folder.find_segment(url)
        if found:
            bm = found[1][found[2]].bookmark
            assert bm is not None
            folder.patch(url, read_later=not bm.read_later)
        return
    if op == "toggle_private" and url:
        found = folder.find_segment(url)
        if found:
            bm = found[1][found[2]].bookmark
            assert bm is not None
            folder.patch(url, private=not bm.private)
        return
    if op == "delete" and url:
        import subprocess

        res = subprocess.run(
            [
                "osascript",
                "-e",
                'display dialog "删除这条书签？\\n\\n" & ' + json.dumps(url) + ' buttons {"取消", "删除"} default button "取消"',
            ],
            capture_output=True,
            text=True,
        )
        if res.returncode == 0:
            folder.delete(url)
        return
    print("Shiori MD: 未知操作 " + str(op), file=sys.stderr)
    sys.exit(1)


def cmd_import_pinboard(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    src = Path(os.path.expanduser(args.file))
    parser = PinboardParser()
    parser.feed(src.read_text(encoding="utf-8", errors="replace"))
    added = updated = 0
    for bm in parser.items:
        _, action = folder.upsert(bm)
        if action == "added":
            added += 1
        else:
            updated += 1
    print(f"导入完成：新增 {added} 条，更新 {updated} 条 → {folder.path}")


def cmd_plain(args: argparse.Namespace) -> None:
    """Plain one-line-per-bookmark output: URL | Title | #tags (for Shortcuts / CLI)."""
    folder = get_folder(args)
    for b in search(folder, " ".join(args.query), limit=100):
        tag = "#" + " #".join(b.tags) if b.tags else ""
        line = f"{b.url} | {b.title}"
        if tag:
            line += " | " + tag
        print(line)


def cmd_current_page(args: argparse.Namespace) -> None:
    url, title = current_page()
    emit_json({"url": url, "title": title})


def cmd_tags(args: argparse.Namespace) -> None:
    """Return tag frequency + suggested new tags for the bookmark form."""
    import collections

    folder = get_folder(args)
    counts = collections.Counter(t for b in folder.bookmarks() for t in b.tags)
    yours = [t for t, _ in counts.most_common(30)]
    title = (args.title or "").casefold()
    notes = (args.note or "").casefold()
    stop = {
        "https", "http", "www", "com", "org", "net", "the", "and", "for", "with",
        "from", "this", "that", "your", "about", "into", "over", "using", "more",
        "how", "what", "why", "are", "not", "but", "you", "its", "has", "have",
        "一个", "这个", "那个", "我们", "可以", "如何", "什么", "以及", "进行",
    }
    words = collections.Counter()
    for src in (title, notes):
        for w in re.findall(r"[a-z][a-z0-9\-]{3,}", src):
            if w not in stop:
                words[w] += 1
        # Chinese 2-4 char chunks
        for chunk in re.findall(r"[\u4e00-\u9fff]{2,4}", src):
            if chunk not in stop:
                words[chunk] += 1
    existing = {t.casefold() for t in yours}
    new = [w for w, _ in words.most_common(12) if w.casefold() not in existing][:8]
    emit_json({"yours": yours, "counts": dict(counts), "new": new})


def cmd_stats(args: argparse.Namespace) -> None:
    folder = get_folder(args)
    bms = folder.bookmarks()
    fs = folder.files()
    print(f"目录：{folder.path}")
    print(f"文件：{len(fs)} 个，书签：{len(bms)} 条")
    print(f"标签：{len({t for b in bms for t in b.tags})} 个，稍后读：{sum(1 for b in bms if b.read_later)} 条")
    for p in fs:
        print(f"  {p.name}: {count_bookmarks(folder.load_file(p))} 条, {p.stat().st_size} bytes")


def main() -> None:
    ap = argparse.ArgumentParser(description="Shiori 2.0 Markdown bookmark engine")
    sub = ap.add_subparsers(dest="cmd", required=True)

    def add_dir(p: argparse.ArgumentParser) -> None:
        p.add_argument("--dir", help="Markdown 书签目录（默认取 SHIORI_MD_DIR）")

    p = sub.add_parser("search")
    add_dir(p)
    p.add_argument("query", nargs="*")
    p.add_argument("--limit", type=int, default=60)
    p.set_defaults(func=cmd_search)

    p = sub.add_parser("search-stdin")
    add_dir(p)
    p.set_defaults(func=lambda a: cmd_search(argparse.Namespace(dir=a.dir, query=[sys.stdin.read().strip()], limit=60)))

    p = sub.add_parser("add-preview-stdin")
    add_dir(p)
    p.set_defaults(func=lambda a: cmd_add_preview(argparse.Namespace(dir=a.dir, query=[sys.stdin.read().strip()])))

    p = sub.add_parser("add")
    add_dir(p)
    p.add_argument("payload", nargs="?", help="JSON 字符串；省略时从 stdin 读取")
    p.set_defaults(func=cmd_add)

    p = sub.add_parser("add-preview")
    add_dir(p)
    p.add_argument("query", nargs="*")
    p.set_defaults(func=cmd_add_preview)

    p = sub.add_parser("add-current")
    add_dir(p)
    p.set_defaults(func=cmd_add_current)

    p = sub.add_parser("act")
    add_dir(p)
    p.add_argument("payload")
    p.set_defaults(func=cmd_act)

    p = sub.add_parser("import-pinboard")
    add_dir(p)
    p.add_argument("file", help="Pinboard 导出的 HTML 文件路径")
    p.set_defaults(func=cmd_import_pinboard)

    p = sub.add_parser("stats")
    add_dir(p)
    p.set_defaults(func=cmd_stats)

    p = sub.add_parser("plain")
    add_dir(p)
    p.add_argument("query", nargs="*")
    p.set_defaults(func=cmd_plain)

    p = sub.add_parser("current-page")
    p.set_defaults(func=cmd_current_page)

    p = sub.add_parser("tags")
    add_dir(p)
    p.add_argument("--title", default="")
    p.add_argument("--note", default="")
    p.set_defaults(func=cmd_tags)

    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
