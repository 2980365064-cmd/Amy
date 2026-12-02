#!/usr/bin/env python3
"""从 DavidPlus 源码和文档生成「AI 面试产品能力手册」，给艾米的产品顾问用。只在 Mac 本地跑，不上传。

  python3 product_handbook.py build     全量生成（提炼 → 按章节合并 → 覆盖索引）
  python3 product_handbook.py reduce    只重新合并（提炼结果已在 notes/ 里）

产物：~/.amy/product/handbook.md（手册）、coverage.md（每个来源被哪些章节收录）、notes/（逐个来源的提炼）
"""
from __future__ import annotations

import concurrent.futures as cf
import json
import re
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
REPO = HOME / "Desktop" / "DavidPlus"
OUT = HOME / ".amy" / "product"
NOTES = OUT / "notes"
CLAUDE = str(HOME / ".local" / "bin" / "claude")
MODEL = "haiku"
WORKERS = 8

CHAPTERS = {
    "01": "产品定位与整体流程",
    "02": "测评方法论与胜任力模型",
    "03": "题本方案、题库与出题",
    "04": "AI 面试官 Agent 与追问",
    "05": "判分、评分口径与判分效果",
    "06": "防作弊与风险指数",
    "07": "报告、数据看板与分析",
    "08": "岗位与场景覆盖",
    "09": "对接集成与开放接口",
    "10": "交付、运营与客户服务",
    "11": "已知限制、不支持与边界",
    "12": "效果证据与客户案例数据",
    "99": "内部实现（不对外）",
}
CH_LIST = "\n".join(f"[{k}] {v}" for k, v in CHAPTERS.items())

MAP_PROMPT = """你在为「牛客 AI 面试」的解决方案顾问整理产品能力手册。只读，不要修改任何文件。
请完整阅读下面这些来源（文件很长就分段读完，不要只看开头）：
{paths}

把其中对「给企业客户讲方案、回答客户问题、判断能不能做」有用的事实全部提取出来：
- 能力点（能做什么）、可配置项和选项、默认值、数值口径/阈值/档位、流程步骤
- 限制、不支持、边界条件、前置依赖、需要定制/人工的地方
- 效果数据（准确率、AUC、一致性等）及其样本口径
- 支持的岗位/题型/语言/终端/对接方式等枚举，尽量列全，不要用「等」省略
每条一行，格式严格为：
- [章节号] 事实描述（出处：相对路径）
章节号从下面选一个最贴切的：
{chapters}
纯开发运维细节（日志、部署、表结构、脚本）归入 [99]，一句话概括即可。
没有任何相关内容就只输出：- [99] 无产品相关内容（出处：{first}）
只输出要点列表，不要前言和总结。"""

REDUCE_PROMPT = """下面是从「牛客 AI 面试」产品文档和源码里逐份提炼出的要点，都属于手册章节「{title}」。
把它们合并成这一章的正文：
- 去重、合并同义项，但**不要丢掉任何独立的事实、枚举项、数值和限制**
- 按小主题用 ### 分组，要点用列表；每条末尾保留出处（多个出处合并写）
- 枚举类信息（作弊类型、题型、岗位、维度等）尽量整理成表格或完整列表
- 不要编造要点里没有的内容
- 直接从第一个 ### 开始输出，不要写章节大标题、前言和总结

要点：
{notes}"""


def sources() -> list[tuple[str, list[str]]]:
    """[(名字, [相对路径...])]，每一项交给一次 Claude 提炼"""
    out: list[tuple[str, list[str]]] = [("CLAUDE", ["CLAUDE.md"])]
    for f in sorted((REPO / "frontend" / "docs").rglob("*.md")):
        if "node_modules" not in f.parts and ".vitepress" not in f.parts:
            out.append((f"doc-{f.stem}", [str(f.relative_to(REPO))]))
    src = REPO / "src" / "david"
    for f in sorted((src / "routers").glob("*.py")):
        if not f.name.startswith("_"):
            out.append((f"router-{f.stem}", [str(f.relative_to(REPO))]))
    # services 按文件名前缀分组（同一业务域放一起），每组不超过 ~120KB
    groups: dict[str, list[Path]] = {}
    for f in sorted((src / "services").rglob("*.py")):
        if f.name.startswith("_"):
            continue
        groups.setdefault(f.stem.split("_")[0], []).append(f)
    for k, fs in groups.items():
        chunk, size, i = [], 0, 0
        for f in fs:
            sz = f.stat().st_size
            if chunk and size + sz > 120_000:
                out.append((f"service-{k}-{i}", [str(p.relative_to(REPO)) for p in chunk]))
                chunk, size, i = [], 0, i + 1
            chunk.append(f)
            size += sz
        if chunk:
            out.append((f"service-{k}-{i}", [str(p.relative_to(REPO)) for p in chunk]))
    # 顶层领域模块
    top = {
        "plan": sorted(src.glob("plan_*.py")),
        "dimension": sorted(src.glob("dimension_*.py")) + [src / "dimension_question_pool"],
        "question": sorted(src.glob("question_*.py")) + [src / "question_taxonomy"],
        "cheat": [src / "cheat_types.py", src / "rerun_detect_service.py", src / "pic_detect_service.py"],
        "agent": [src / "agent"],
        "external": [src / "external"],
        "judge": [src / "judge_perf", src / "paper_eval_report"],
        "flows": [src / "flows"],
        "openapi": [src / "david_open_api.py", src / "open_auth.py"],
        "voice": [src / "tencent_asr.py", src / "media_matrix_service.py", src / "qmp_service.py"],
        "misc": [src / "scheduler.py", src / "entity_types.py", src / "hr_coupons.py", src / "fxiaoke.py"],
    }
    for k, ps in top.items():
        ps = [p for p in ps if p.exists()]
        if ps:
            out.append((f"module-{k}", [str(p.relative_to(REPO)) for p in ps]))
    return out


def claude(prompt: str, timeout: int = 900) -> str:
    cmd = [CLAUDE, "-p", prompt, "--model", MODEL, "--tools", "Read,Grep,Glob", "--allowedTools", "Read,Grep,Glob",
           "--permission-mode", "dontAsk", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
           "--no-session-persistence", "--output-format", "json"]
    r = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    d = json.loads(r.stdout)
    if d.get("is_error"):
        raise RuntimeError(d.get("result"))
    return d["result"]


def map_one(item: tuple[str, list[str]]) -> tuple[str, str]:
    name, paths = item
    out = NOTES / f"{name}.md"
    if out.exists() and out.stat().st_size > 0:
        return name, "已有"
    for attempt in range(3):
        try:
            text = claude(MAP_PROMPT.format(paths="\n".join(f"- {p}" for p in paths), chapters=CH_LIST, first=paths[0]))
            out.write_text(f"<!-- {json.dumps(paths, ensure_ascii=False)} -->\n{text}\n", encoding="utf-8")
            return name, "完成"
        except Exception as e:  # noqa: BLE001
            err = str(e)[:200]
            time.sleep(5 * (attempt + 1))
    return name, f"失败 {err}"


LINE = re.compile(r"^\s*[-*]\s*\[(\d{2})\]\s*(.+)$")


def collect() -> tuple[dict[str, list[str]], dict[str, set[str]]]:
    by_ch: dict[str, list[str]] = {k: [] for k in CHAPTERS}
    cover: dict[str, set[str]] = {}
    for f in sorted(NOTES.glob("*.md")):
        cover.setdefault(f.stem, set())
        for line in f.read_text(encoding="utf-8").splitlines():
            m = LINE.match(line)
            if m and m.group(1) in by_ch:
                by_ch[m.group(1)].append(m.group(2).strip())
                if "无产品相关内容" not in line:
                    cover[f.stem].add(m.group(1))
    return by_ch, cover


def reduce_chapter(k: str, notes: list[str]) -> str:
    if not notes:
        return "（暂无内容）"
    # 太长就分批合并，再合并一次
    batches, cur, size = [], [], 0
    for n in notes:
        if cur and size + len(n) > 60_000:
            batches.append(cur)
            cur, size = [], 0
        cur.append(n)
        size += len(n)
    batches.append(cur)
    parts = [claude(REDUCE_PROMPT.format(title=CHAPTERS[k], notes="\n".join(f"- {n}" for n in b))) for b in batches]
    if len(parts) > 1:
        return claude(REDUCE_PROMPT.format(title=CHAPTERS[k], notes="\n".join(parts)))
    return parts[0]


def reduce() -> None:
    by_ch, cover = collect()
    chapters = [k for k in CHAPTERS if k != "99"]
    with cf.ThreadPoolExecutor(WORKERS) as ex:
        bodies = dict(zip(chapters, ex.map(lambda k: reduce_chapter(k, by_ch[k]), chapters)))
    head = (f"# 牛客 AI 面试 · 产品能力手册\n\n> 由艾米从 DavidPlus 文档与源码自动生成（{time.strftime('%Y-%m-%d %H:%M')}，"
            f"{len(cover)} 个来源）。每条带出处，回答客户前可按出处到源码核实。\n\n## 目录\n"
            + "".join(f"- {k} {CHAPTERS[k]}\n" for k in chapters))
    body = "".join(f"\n\n## {k} {CHAPTERS[k]}\n\n{bodies[k].strip()}\n" for k in chapters)
    (OUT / "handbook.md").write_text(head + body, encoding="utf-8")
    rows = ["| 来源 | 收录到章节 |", "| --- | --- |"]
    missing = []
    for name in sorted(cover):
        chs = sorted(cover[name] - {"99"})
        rows.append(f"| {name} | {', '.join(chs) or '—（仅内部实现或无产品内容）'} |")
        if not cover[name]:
            missing.append(name)
    (OUT / "coverage.md").write_text(
        f"# 手册覆盖索引\n\n来源 {len(cover)} 个；未提炼出任何要点 {len(missing)} 个：{', '.join(missing) or '无'}\n\n"
        + "\n".join(rows) + "\n", encoding="utf-8")
    print(f"手册 {len(head + body)} 字；来源 {len(cover)}；各章要点数：",
          {k: len(by_ch[k]) for k in CHAPTERS})


def build() -> None:
    NOTES.mkdir(parents=True, exist_ok=True)
    items = sources()
    print(f"来源 {len(items)} 份，并行 {WORKERS}", flush=True)
    t = time.time()
    with cf.ThreadPoolExecutor(WORKERS) as ex:
        for i, (name, st) in enumerate(ex.map(map_one, items), 1):
            print(f"[{i}/{len(items)}] {name} {st}", flush=True)
    print(f"提炼用时 {int(time.time() - t)}s", flush=True)
    reduce()
    print(f"总用时 {int(time.time() - t)}s")


if __name__ == "__main__":
    {"build": build, "reduce": reduce}.get(sys.argv[1] if len(sys.argv) > 1 else "", lambda: print(__doc__))()
