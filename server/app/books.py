"""书架（/books/）集成：读取各本书的 markdown 原稿，按客户关联、检索问答、把客户沟通纪要发布成书。

目录约定（容器内）：
  BOOKS_SRC/<书 slug>/docs/**/*.md   Mac 上 书架/deploy.sh 同步过来的原稿（只读）
  SHELF_OUT/                          艾米自己出的书「客户沟通纪要」编译输出，Caddy 以 /books/amy-clients/ 对外
"""
import asyncio
import logging
import os
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path

from . import bailian, config, db, prompts

log = logging.getLogger("amy.books")

AMY_BOOK = "amy-clients"


@dataclass
class Doc:
    book: str                # 书 slug，如 reports
    book_title: str
    slug: str                # 文章 slug，如 tuhu（对应 /books/reports/tuhu.html）
    title: str
    subtitle: str
    date: str
    client: str              # frontmatter 里的 client（可选）
    body: str                # 正文 markdown（去掉 frontmatter）
    path: str                # 相对 BOOKS_SRC 的路径
    sections: list[tuple[str, str]] = field(default_factory=list)  # [(小节标题, 内容)]
    file_id: str | None = None  # 从 Claude 文件里手动放进来的报告
    amy_file: str = ""          # 书稿是 Mac 端按 Claude 文件生成的（frontmatter amy_file）

    @property
    def url(self) -> str:
        if self.file_id:
            return ""
        return f"{config.BOOKS_PUBLIC_BASE}/{self.book}/{self.slug}.html"

    def brief(self) -> dict:
        return {"book": self.book, "book_title": self.book_title, "slug": self.slug, "title": self.title,
                "subtitle": self.subtitle, "date": self.date, "url": self.url, "path": self.path,
                "file_id": self.file_id}


_FM = re.compile(r"\A---\n(.*?)\n---\n", re.S)


def _frontmatter(text: str) -> tuple[dict, str]:
    m = _FM.match(text)
    if not m:
        return {}, text
    meta = {}
    for line in m.group(1).splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            meta[k.strip()] = v.strip().strip("'\"")
    return meta, text[m.end():]


def _book_title(book_dir: Path) -> str:
    cfg = book_dir / "mkbook.config.mjs"
    if cfg.exists():
        m = re.search(r"title:\s*['\"]([^'\"]+)['\"]", cfg.read_text(encoding="utf-8"))
        if m:
            return m.group(1)
    return book_dir.name


def _sections(body: str) -> list[tuple[str, str]]:
    out, title, buf = [], "开头", []
    for line in body.splitlines():
        if re.match(r"#{1,3} ", line):
            if "".join(buf).strip():
                out.append((title, "\n".join(buf).strip()))
            title, buf = line.lstrip("#").strip(), []
        else:
            buf.append(line)
    if "".join(buf).strip():
        out.append((title, "\n".join(buf).strip()))
    return out


_cache: tuple[float, list[Doc]] | None = None


def all_docs() -> list[Doc]:
    """扫描所有书的原稿；按目录最新修改时间缓存。艾米自己出的书不算（避免自己引用自己）。"""
    global _cache
    root = Path(config.BOOKS_SRC)
    if not root.is_dir():
        return []
    files = [f for f in root.glob("*/docs/**/*.md")
             if f.parts[len(root.parts)] != AMY_BOOK and not any(p.startswith("_") for p in f.relative_to(root).parts)]
    stamp = max([f.stat().st_mtime for f in files] or [0]) + len(files)
    if _cache and _cache[0] == stamp:
        return _cache[1]
    docs = []
    for f in sorted(files):
        book_dir = root / f.relative_to(root).parts[0]
        meta, body = _frontmatter(f.read_text(encoding="utf-8"))
        rel = f.relative_to(book_dir / "docs").parts
        group = rel[0] if len(rel) > 1 and rel[0] != "assets" else ""  # docs/<客户>/xx.md：按客户分组
        docs.append(Doc(book=book_dir.name, book_title=_book_title(book_dir), slug=meta.get("slug") or f.stem,
                        title=meta.get("title") or f.stem, subtitle=meta.get("subtitle", ""),
                        date=str(meta.get("date", "")), client=meta.get("client", "") or group, body=body,
                        path=str(f.relative_to(root)), sections=_sections(body), amy_file=meta.get("amy_file", "")))
    _cache = (stamp, docs)
    return docs


FILE_PREFIX = "file:"


def _file_doc(f: dict) -> Doc:
    from . import files_view  # noqa: PLC0415
    body = files_view.to_markdown(config.FILES_DIR / f["filename"]) if f["filename"] else ""
    return Doc(book="amy-files", book_title="Claude 文件", slug=f["id"], title=f["title"],
               subtitle=f.get("project") or "", date=(f["updated_at"] or f["created_at"])[:10], client="",
               body=body, path=FILE_PREFIX + f["id"], sections=_sections(body), file_id=f["id"])


def file_docs_for_client(name: str) -> list[Doc]:
    rows = db.query("SELECT f.* FROM files f JOIN clients c ON c.id=f.client_id "
                    "WHERE f.deleted=0 AND c.deleted=0 AND c.name=?", (name,))
    return [_file_doc(f) for f in rows]


def docs_for_client(name: str) -> list[Doc]:
    """frontmatter 写了 client 的按它匹配；否则看标题/副标题里有没有客户名；再加上手动放进来的 Claude 文件"""
    name = name.strip()
    if not name:
        return []
    out = file_docs_for_client(name)
    attached = {d.file_id for d in out}
    for d in all_docs():
        if d.amy_file and d.amy_file in attached:  # 同一份报告，艾米里直接看原件
            continue
        if d.client:
            if d.client == name or name in d.client or d.client in name:
                out.append(d)
        elif name in d.title or name in d.subtitle:
            out.append(d)
    return sorted(out, key=lambda d: d.date, reverse=True)


def get_doc(path: str) -> Doc | None:
    if path.startswith(FILE_PREFIX):
        f = db.one("SELECT * FROM files WHERE id=? AND deleted=0", (path[len(FILE_PREFIX):],))
        return _file_doc(f) if f else None
    return next((d for d in all_docs() if d.path == path), None)


def asset_path(doc_path: str, rel: str) -> Path | None:
    """文章里引用的图片（相对路径），限制在书目录内"""
    root = Path(config.BOOKS_SRC).resolve()
    p = (root / doc_path).parent.joinpath(rel).resolve()
    if root not in p.parents or not p.is_file():
        return None
    return p


def client_material(name: str, limit: int = 2, chars: int = 8000) -> str:
    """给报告/会前准备/档案用的分析报告材料"""
    docs = docs_for_client(name)[:limit]
    return "\n\n".join(f"【书架分析报告 · {d.date} · 《{d.title}》】\n{d.body[:chars]}" for d in docs)


# ---------------------------------------------------------------- 问书架

def _grams(s: str) -> set[str]:
    s = re.sub(r"\s+", "", s.lower())
    return {s[i:i + 2] for i in range(len(s) - 1)}


def search(question: str, k: int = 8, budget: int = 14000) -> list[tuple[Doc, str, str]]:
    """按字二元组重合度挑最相关的小节（文章标题也参与打分，问“途虎……”能命中途虎那篇）"""
    q = _grams(question)
    scored = []
    for d in all_docs():
        head = _grams(d.title + d.subtitle + d.client)
        for title, text in d.sections:
            g = _grams(title + text[:3000])
            score = len(q & g) / (len(q) ** .5 * len(g) ** .25 + 1) + 2 * len(q & head) / (len(q) + 1)
            scored.append((score, d, title, text))
    scored.sort(key=lambda x: -x[0])
    out, used = [], 0
    for s, d, title, text in scored[:k]:
        if s <= 0 or used > budget:
            break
        out.append((d, title, text[:4000]))
        used += min(len(text), 4000)
    return out


async def ask(question: str) -> dict:
    hits = search(question)
    if not hits:
        return {"answer": "书架里还没有可查的内容。", "sources": []}
    material = "\n\n".join(f"[{i + 1}] 《{d.title}》· {t}\n{text}" for i, (d, t, text) in enumerate(hits))
    answer = await bailian.chat([{"role": "system", "content": prompts.BOOKS_ASK_SYSTEM},
                                 {"role": "user", "content": f"问题：{question}\n\n资料：\n{material}"}],
                                temperature=0.2)
    sources, seen = [], set()
    for i, (d, t, _) in enumerate(hits):
        if f"[{i + 1}]" in answer and (d.path, t) not in seen:
            seen.add((d.path, t))
            sources.append({**d.brief(), "n": i + 1, "section": t})
    return {"answer": answer, "sources": sources}


# ---------------------------------------------------------------- 发布客户沟通纪要

def _strip_ts(md: str) -> str:
    return re.sub(r"\s*\[\d{1,2}:\d{2}(?::\d{2})?\]", "", md)


def _demote(md: str) -> str:
    """报告自带 # 标题，放进书里整体降两级"""
    return re.sub(r"^(#{1,4}) ", lambda m: "#" * min(len(m.group(1)) + 2, 6) + " ", md, flags=re.M)


def client_chapter(c: dict) -> str:
    recs = db.query("SELECT title, started_at, created_at, report FROM recordings WHERE client_id=? AND report IS NOT NULL "
                    "ORDER BY COALESCE(started_at, created_at) DESC", (c["id"],))
    last = (recs[0]["started_at"] or recs[0]["created_at"])[:10] if recs else db.now()[:10]
    parts = [f"---\ntitle: {c['name']} · 客户沟通纪要\nsubtitle: {len(recs)} 次沟通 · 艾米整理\norg: 客户档案\n"
             f"date: {last}\nslug: c-{c['id']}\nclient: {c['name']}\n---\n",
             f"# {c['name']} · 客户沟通纪要\n"]
    if c.get("note"):
        parts.append(f"> {c['note']}\n")
    if c.get("profile"):
        parts.append("## 客户档案\n\n" + re.sub(r"^## ", "### ", c["profile"], flags=re.M))
    if recs:
        parts.append("## 沟通记录\n")
        for r in recs:
            body = _demote(_strip_ts(r["report"]))
            body = re.sub(r"\A\s*### .*\n", "", body)  # 去掉报告自己的标题，用下面的小节标题
            parts.append(f"### {(r['started_at'] or r['created_at'])[:10]} · {r['title']}\n\n{body}\n")
    return "\n".join(parts)


_build_lock = asyncio.Lock()


async def publish_client(cid: str) -> str:
    c = db.one("SELECT * FROM clients WHERE id=? AND deleted=0", (cid,))
    if not c:
        raise ValueError("客户不存在")
    if not c["profile"] and not db.one("SELECT 1 FROM recordings WHERE client_id=? AND report IS NOT NULL", (cid,)):
        raise ValueError("这个客户还没有档案和会议报告，没东西可发布")
    src = config.DATA_DIR / "shelf" / AMY_BOOK
    (src / "docs").mkdir(parents=True, exist_ok=True)
    (src / "mkbook.config.mjs").write_text(
        "export default {\n  site: { title: '客户沟通纪要', org: '艾米', lang: 'zh-CN' },\n"
        "  docsDir: 'docs',\n  outDir: 'dist',\n}\n", encoding="utf-8")
    (src / "docs" / f"c-{cid}.md").write_text(client_chapter(c), encoding="utf-8")
    await build_amy_book()
    return f"{config.BOOKS_PUBLIC_BASE}/{AMY_BOOK}/c-{cid}.html"


async def unpublish_client(cid: str) -> None:
    f = config.DATA_DIR / "shelf" / AMY_BOOK / "docs" / f"c-{cid}.md"
    if f.exists():
        f.unlink()
        await build_amy_book()


async def build_amy_book() -> None:
    src = config.DATA_DIR / "shelf" / AMY_BOOK
    out = Path(config.SHELF_OUT)
    async with _build_lock:
        tmp = src / "dist"
        shutil.rmtree(tmp, ignore_errors=True)
        if not any((src / "docs").glob("*.md")):
            for p in out.iterdir() if out.is_dir() else []:
                shutil.rmtree(p) if p.is_dir() else p.unlink()
            return
        proc = await asyncio.create_subprocess_exec(
            config.MKBOOK_BIN, "build", "-o", str(tmp), cwd=src,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT, env=dict(os.environ))
        log_out, _ = await proc.communicate()
        if proc.returncode != 0:
            raise RuntimeError("编书失败：" + log_out.decode(errors="replace")[-500:])
        # 原地替换输出目录的内容（目录本身是挂载点，不能删）
        out.mkdir(parents=True, exist_ok=True)
        for p in out.iterdir():
            shutil.rmtree(p) if p.is_dir() else p.unlink()
        for p in tmp.iterdir():
            shutil.move(str(p), out / p.name)
