"""Claude 文件归档：版本历史、正文抽取（全文搜索）、版本对比。"""
import difflib
import re
from pathlib import Path

from . import config, db, files_view

MAX_VERSIONS = 20          # 每份文件最多留几个历史版本
CONTENT_MAX = 60000        # 抽取正文最多多少字


def extract_content(filename: str | None) -> str:
    if not filename:
        return ""
    try:
        return files_view.to_markdown(config.FILES_DIR / filename)[:CONTENT_MAX]
    except Exception:  # noqa: BLE001  坏文件当没正文
        return ""


def ensure_content(f: dict) -> str:
    """没抽取过就抽取并存下来（空字符串也存，免得每次重算）"""
    if f.get("content") is not None:
        return f["content"]
    text = extract_content(f.get("filename"))
    db.execute("UPDATE files SET content=? WHERE id=?", (text, f["id"]))
    f["content"] = text
    return text


def push_version(prev: dict) -> None:
    """把主记录当前的内容存进历史。文件留在磁盘，主记录随后换成新内容。"""
    if not prev.get("filename"):
        return
    db.insert("file_versions", {"file_id": prev["id"], "filename": prev["filename"], "sha256": prev["sha256"],
                                "size": prev["size"], "title": prev["title"], "saved_at": prev["updated_at"]})
    old = db.query("SELECT * FROM file_versions WHERE file_id=? ORDER BY saved_at DESC, created_at DESC "
                   "LIMIT -1 OFFSET ?", (prev["id"], MAX_VERSIONS))
    for v in old:
        _drop_version(v)


def _drop_version(v: dict) -> None:
    db.execute("DELETE FROM file_versions WHERE id=?", (v["id"],))
    # 别的记录还在用同一个文件就不删
    if not db.one("SELECT 1 FROM files WHERE filename=?", (v["filename"],)) and \
            not db.one("SELECT 1 FROM file_versions WHERE filename=?", (v["filename"],)):
        (config.FILES_DIR / v["filename"]).unlink(missing_ok=True)


def drop_all_versions(fid: str) -> None:
    for v in db.query("SELECT * FROM file_versions WHERE file_id=?", (fid,)):
        _drop_version(v)


def version_count(fid: str) -> int:
    return db.one("SELECT COUNT(*) AS n FROM file_versions WHERE file_id=?", (fid,))["n"]


def list_versions(f: dict) -> list[dict]:
    """最新在前：第 1 项是当前版本，其后是历史。编号 v1 是最早的。"""
    hist = db.query("SELECT id, sha256, size, title, saved_at FROM file_versions WHERE file_id=? "
                    "ORDER BY saved_at DESC, created_at DESC", (f["id"],))
    total = len(hist) + 1
    out = [{"id": None, "current": True, "n": total, "size": f["size"], "title": f["title"], "saved_at": f["updated_at"]}]
    for i, v in enumerate(hist):
        out.append({**v, "current": False, "n": total - 1 - i})
    return out


def _lines(filename: str) -> list[str]:
    return extract_content(filename).splitlines()


def diff_with_current(f: dict, v: dict, context: int = 2, max_lines: int = 400) -> dict:
    """历史版本 → 当前版本 的文字差异（仅对能抽出文字的格式有意义）"""
    a, b = _lines(v["filename"]), _lines(f["filename"])
    if not a and not b:
        return {"diff": "", "added": 0, "removed": 0, "note": "这种格式没法比较文字，请直接下载旧版本"}
    out = list(difflib.unified_diff(a, b, "旧版本", "当前版本", n=context, lineterm=""))
    added = sum(1 for x in out if x.startswith("+") and not x.startswith("+++"))
    removed = sum(1 for x in out if x.startswith("-") and not x.startswith("---"))
    cut = len(out) > max_lines
    return {"diff": "\n".join(out[:max_lines]) + ("\n…（太长，已截断）" if cut else ""),
            "added": added, "removed": removed, "note": None}


def restore(f: dict, v: dict) -> None:
    """把某个历史版本恢复成当前版本（当前内容先进历史，所以不会丢）"""
    if v["sha256"] == f["sha256"]:
        return
    push_version(f)
    db.execute("DELETE FROM file_versions WHERE id=?", (v["id"],))  # 文件被主记录接管，不能让历史再引用/清理它
    patch = {"filename": v["filename"], "sha256": v["sha256"], "size": v["size"], "content": None}
    if v.get("title"):
        patch["title"] = v["title"]
    if f.get("client_id"):
        patch["shelf_state"] = "pending"
    db.update("files", f["id"], patch)


def snippet(text: str, terms: list[str], width: int = 40) -> str | None:
    low = text.lower()
    hits = [low.find(t.lower()) for t in terms]
    hits = [h for h in hits if h >= 0]
    if not hits:
        return None
    i = min(hits)
    s = re.sub(r"\s+", " ", text[max(0, i - width): i + width * 2]).strip()
    return ("…" if i > width else "") + s + "…"


def merge_duplicates() -> dict:
    """把历史上因为“同一路径改了又存”而多出来的多条记录，并成一条 + 版本历史（可重复执行）。
    每组保留最新一条；其余变成它的历史版本；客户归属、书架状态向保留的那条合并。"""
    groups: dict[str, list[dict]] = {}
    for f in db.query("SELECT * FROM files WHERE deleted=0 AND filename IS NOT NULL AND original_path IS NOT NULL "
                      "AND original_path != '' ORDER BY created_at"):
        groups.setdefault(f["original_path"], []).append(f)
    merged = removed = 0
    for rows in groups.values():
        if len(rows) < 2:
            continue
        *olds, keep = rows           # 最新（created_at 最大）的当主记录
        patch = {}
        for o in reversed(olds):
            if not keep.get("client_id") and not patch.get("client_id") and o.get("client_id"):
                patch["client_id"], patch["shelf_state"] = o["client_id"], "pending"
            if not keep.get("origin_url") and not patch.get("origin_url") and o.get("origin_url"):
                patch["origin_url"] = o["origin_url"]
        for o in olds:
            db.insert("file_versions", {"file_id": keep["id"], "filename": o["filename"], "sha256": o["sha256"],
                                        "size": o["size"], "title": o["title"], "saved_at": o["updated_at"]})
            for v in db.query("SELECT * FROM file_versions WHERE file_id=?", (o["id"],)):
                db.execute("UPDATE file_versions SET file_id=? WHERE id=?", (keep["id"], v["id"]))
            db.execute("UPDATE files SET deleted=1, sha256=NULL WHERE id=?", (o["id"],))  # 释放 sha 唯一索引
            removed += 1
        db.update("files", keep["id"], patch)
        merged += 1
        extra = db.query("SELECT * FROM file_versions WHERE file_id=? ORDER BY saved_at DESC, created_at DESC "
                         "LIMIT -1 OFFSET ?", (keep["id"], MAX_VERSIONS))
        for v in extra:
            _drop_version(v)
    return {"groups": merged, "versions_added": removed}
