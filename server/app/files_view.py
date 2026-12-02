"""Claude 归档文件的预览：转成浏览器能直接看的网页；抽正文给客户分析报告用。只用标准库。"""
import csv
import html
import io
import json
import re
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

_W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
_S = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
_A = "{http://schemas.openxmlformats.org/drawingml/2006/main}"

INLINE_MIME = {".pdf": "application/pdf", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
               ".gif": "image/gif", ".webp": "image/webp", ".svg": "image/svg+xml"}


def html_title(text: str) -> str | None:
    m = re.search(r"<title[^>]*>(.*?)</title>", text[:20000], re.S | re.I)
    t = html.unescape(m.group(1)).strip() if m else ""
    return t or None


def read_text(p: Path) -> str:
    return p.read_text(encoding="utf-8", errors="replace")


def html_to_text(s: str) -> str:
    s = re.sub(r"<(script|style|svg)[^>]*>.*?</\1>", "", s, flags=re.S | re.I)
    s = re.sub(r"<(br|/p|/div|/h\d|/li|/tr|/section)[^>]*>", "\n", s, flags=re.I)
    s = re.sub(r"<[^>]+>", " ", s)
    s = html.unescape(s)
    s = re.sub(r"[ \t\u00a0]+", " ", s)
    return re.sub(r"\n\s*\n+", "\n\n", s).strip()


def docx_paragraphs(p: Path) -> list[str]:
    with zipfile.ZipFile(p) as z:
        root = ET.fromstring(z.read("word/document.xml"))
    out = []
    for para in root.iter(f"{_W}p"):
        t = "".join(x.text or "" for x in para.iter(f"{_W}t"))
        if t.strip():
            out.append(t)
    return out


def _col(ref: str) -> int:
    n = 0
    for ch in re.match(r"[A-Z]+", ref).group(0):
        n = n * 26 + ord(ch) - 64
    return n - 1


def xlsx_sheets(p: Path, max_rows: int = 2000) -> list[tuple[str, list[list[str]]]]:
    with zipfile.ZipFile(p) as z:
        names = set(z.namelist())
        shared = []
        if "xl/sharedStrings.xml" in names:
            for si in ET.fromstring(z.read("xl/sharedStrings.xml")).iter(f"{_S}si"):
                shared.append("".join(t.text or "" for t in si.iter(f"{_S}t")))
        wb = ET.fromstring(z.read("xl/workbook.xml"))
        titles = [s.get("name") for s in wb.iter(f"{_S}sheet")]
        files = sorted((n for n in names if re.fullmatch(r"xl/worksheets/sheet\d+\.xml", n)),
                       key=lambda n: int(re.search(r"\d+", n.rsplit("/", 1)[1]).group(0)))
        out = []
        for i, f in enumerate(files):
            rows = []
            for r in ET.fromstring(z.read(f)).iter(f"{_S}row"):
                cells: dict[int, str] = {}
                for c in r.iter(f"{_S}c"):
                    v = c.find(f"{_S}v")
                    if c.get("t") == "s" and v is not None:
                        val = shared[int(v.text)]
                    elif c.get("t") == "inlineStr":
                        val = "".join(t.text or "" for t in c.iter(f"{_S}t"))
                    else:
                        val = v.text if v is not None and v.text else ""
                    cells[_col(c.get("r", "A1"))] = val
                if cells:
                    rows.append([cells.get(j, "") for j in range(max(cells) + 1)])
                if len(rows) >= max_rows:
                    break
            out.append((titles[i] if i < len(titles) else f"Sheet{i + 1}", rows))
        return out


def pptx_slides(p: Path) -> list[list[str]]:
    with zipfile.ZipFile(p) as z:
        files = sorted((n for n in z.namelist() if re.fullmatch(r"ppt/slides/slide\d+\.xml", n)),
                       key=lambda n: int(re.search(r"(\d+)\.xml", n).group(1)))
        out = []
        for f in files:
            root = ET.fromstring(z.read(f))
            out.append([t for para in root.iter(f"{_A}p")
                        if (t := "".join(x.text or "" for x in para.iter(f"{_A}t"))).strip()])
        return out


# ---------------------------------------------------------------- 正文（给客户分析报告 / 档案用）

def to_markdown(p: Path) -> str:
    ext = p.suffix.lower()
    try:
        if ext in (".md", ".markdown", ".txt", ".csv", ".json"):
            return read_text(p)
        if ext in (".html", ".htm"):
            return html_to_text(read_text(p))
        if ext == ".docx":
            return "\n\n".join(docx_paragraphs(p))
        if ext == ".xlsx":
            parts = []
            for name, rows in xlsx_sheets(p, max_rows=300):
                if rows:
                    w = max(len(r) for r in rows)
                    rows = [r + [""] * (w - len(r)) for r in rows]
                    esc = lambda s: s.replace("|", "\\|").replace("\n", " ")
                    lines = ["| " + " | ".join(map(esc, rows[0])) + " |", "|" + " --- |" * w]
                    lines += ["| " + " | ".join(map(esc, r)) + " |" for r in rows[1:]]
                    parts.append(f"## {name}\n\n" + "\n".join(lines))
            return "\n\n".join(parts)
        if ext == ".pptx":
            return "\n\n".join(f"## 第 {i + 1} 页\n\n" + "\n".join(s) for i, s in enumerate(pptx_slides(p)))
    except Exception:  # noqa: BLE001  文件损坏就当没正文
        return ""
    return ""


# ---------------------------------------------------------------- 预览网页

_PAGE = """<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>{title}</title>
<style>
:root{{--bg:#fff;--fg:#1d1d1f;--dim:#6e6e73;--line:#e5e5ea;--head:#f5f5f7}}
@media (prefers-color-scheme:dark){{:root{{--bg:#111;--fg:#eee;--dim:#999;--line:#333;--head:#1c1c1e}}}}
body{{margin:0;background:var(--bg);color:var(--fg);font:16px/1.7 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif}}
main{{max-width:960px;margin:0 auto;padding:24px 16px 64px}}
h1.t{{font-size:22px;margin:0 0 16px}} pre{{white-space:pre-wrap;word-break:break-word}}
.tw{{overflow-x:auto;margin:12px 0 28px}} table{{border-collapse:collapse;font-size:14px}}
th,td{{border:1px solid var(--line);padding:6px 10px;text-align:left;vertical-align:top;min-width:4.5em;max-width:36em}}
tr:first-child td{{position:sticky;top:0}}
tr:first-child td{{background:var(--head);font-weight:600}}
.slide{{border:1px solid var(--line);border-radius:10px;padding:16px;margin:12px 0}}
.slide b{{color:var(--dim);font-size:13px}} img{{max-width:100%}}
</style></head><body><main>{body}</main>{tail}</body></html>"""


def _page(title: str, body: str, tail: str = "") -> str:
    return _PAGE.format(title=html.escape(title), body=body, tail=tail)


def _table(rows: list[list[str]]) -> str:
    return '<div class="tw"><table>' + "".join(
        "<tr>" + "".join(f"<td>{html.escape(c)}</td>" for c in r) + "</tr>" for r in rows) + "</table></div>"


def render(p: Path, title: str) -> str | None:
    """返回整页 HTML；不支持的类型返回 None（调用方改成直接下载）"""
    ext = p.suffix.lower()
    h = f'<h1 class="t">{html.escape(title)}</h1>'
    if ext in (".html", ".htm"):
        return read_text(p)
    if ext in (".md", ".markdown"):
        src = json.dumps(read_text(p)).replace("</", "<\\/")
        return _page(title, '<article id="md">加载中…</article>',
                     '<script src="https://cdnjs.cloudflare.com/ajax/libs/marked/12.0.2/marked.min.js"></script>'
                     f'<script>const s={src};const el=document.getElementById("md");'
                     'try{el.innerHTML=marked.parse(s)}catch(e){el.innerHTML="<pre></pre>";el.firstChild.textContent=s}'
                     '</script>')
    if ext in (".txt", ".json", ".log"):
        return _page(title, h + f"<pre>{html.escape(read_text(p))}</pre>")
    if ext == ".csv":
        return _page(title, h + _table(list(csv.reader(io.StringIO(read_text(p))))))
    if ext == ".docx":
        return _page(title, h + "".join(f"<p>{html.escape(t)}</p>" for t in docx_paragraphs(p)))
    if ext == ".xlsx":
        return _page(title, h + "".join(f"<h2>{html.escape(n)}</h2>{_table(rows)}" for n, rows in xlsx_sheets(p)))
    if ext == ".pptx":
        return _page(title, h + "".join(
            f'<div class="slide"><b>第 {i + 1} 页</b>' + "".join(f"<p>{html.escape(t)}</p>" for t in s) + "</div>"
            for i, s in enumerate(pptx_slides(p))))
    return None
