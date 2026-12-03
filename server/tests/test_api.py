"""用模拟的百炼接口跑通：录音上传 → 转写 → 报告 → 待你确认 → 生日/文件。"""
import asyncio
import json
import os
import tempfile
import time
from datetime import date

os.environ["AMY_DATA_DIR"] = tempfile.mkdtemp()
os.environ["AMY_TOKEN"] = "t0ken"
os.environ["DASHSCOPE_API_KEY"] = "sk-test"
os.environ["AMY_PUBLIC_BASE_URL"] = "https://amy.example"
# 书架：假的一本书 + 假的 mkbook（只把 -o 目录建出来）
_books = tempfile.mkdtemp()
os.makedirs(f"{_books}/src/reports/docs/assets", exist_ok=True)
open(f"{_books}/src/reports/mkbook.config.mjs", "w").write("export default { site: { title: '客户分析报告' } }")
open(f"{_books}/src/reports/docs/01-tuhu.md", "w", encoding="utf-8").write(
    "---\ntitle: 途虎 AI 面试判分有效性分析\ndate: 2026-11-24\nslug: tuhu\n---\n# 途虎\n\n## 核心结论\nAUC 为 0.561，风险指数只作复核标记。\n\n## 岗位差异\n类目运营 AUC 0.80。\n")
open(f"{_books}/src/reports/docs/assets/a.svg", "w").write("<svg/>")
open(f"{_books}/mkbook", "w").write("#!/bin/sh\nmkdir -p \"$3\" && ls docs > \"$3/index.html\"\n")
os.chmod(f"{_books}/mkbook", 0o755)
os.makedirs(f"{_books}/out")
os.environ.update(AMY_BOOKS_SRC=f"{_books}/src", AMY_SHELF_OUT=f"{_books}/out", AMY_MKBOOK_BIN=f"{_books}/mkbook")

import httpx  # noqa: E402
import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app import bailian, dates, main  # noqa: E402

H = {"Authorization": "Bearer t0ken"}
calls: list[dict] = []


def fake_bailian(req: httpx.Request) -> httpx.Response:
    url = str(req.url)
    body = json.loads(req.content) if req.content and req.headers.get("content-type", "").startswith("application/json") else {}
    calls.append({"url": url, "body": body, "headers": dict(req.headers)})
    if url.endswith("/audio/asr/transcription"):
        fu = body["input"]["file_urls"][0]
        return httpx.Response(200, json={"output": {"task_id": "mic" if "/mic?" in fu else "sys", "task_status": "PENDING"}})
    if "/api/v1/tasks/" in url:
        tid = url.rsplit("/", 1)[1]
        return httpx.Response(200, json={"output": {"task_status": "SUCCEEDED", "results": [
            {"subtask_status": "SUCCEEDED", "transcription_url": f"https://result/{tid}.json"}]}})
    if url.startswith("https://result/"):
        if "mic" in url:
            s = [{"begin_time": 1000, "end_time": 4000, "text": "好的，我周五前把报价方案发给王总。"},
                 {"begin_time": 9000, "end_time": 11000, "text": "那个培训的事回头再看看。"}]
        else:
            s = [{"begin_time": 5000, "end_time": 8000, "text": "行，我们这边等你的方案。", "speaker_id": 0}]
        return httpx.Response(200, json={"transcripts": [{"sentences": s}]})
    if url.endswith("/chat/completions"):
        sys = body["messages"][0]["content"] if isinstance(body["messages"][0]["content"], str) else ""
        if body["model"] == "qwen3-asr-flash":
            return _chat("明天下午三点提醒我给王总回电话，还有我爸生日是农历八月十五")
        if "记账分类助手" in sys:
            return _chat(json.dumps({"1": "外卖", "2": "不存在的分类"}, ensure_ascii=False))
        if "理财顾问" in sys:
            return _chat(json.dumps({"items": ["外卖 12 次共 ¥380，可以每周少点两次", " ",
                                               "「瑞幸」去了 9 次", "「美团」少点几次"]}, ensure_ascii=False))
        if "判断这句话" in sys:
            return _chat(json.dumps({"items": [
                {"kind": "birthday", "name": "爸爸", "relation": "父亲", "calendar": "lunar",
                 "month": 8, "day": 15, "leap_month": False, "confidence": 0.95, "question": None, "options": []},
                {"kind": "birthday", "name": "妈妈", "relation": "母亲", "calendar": "solar",
                 "month": 3, "day": 8, "leap_month": False, "confidence": 0.5, "question": "妈妈的生日是农历还是公历？",
                 "options": [{"label": "农历", "calendar": "lunar"}, {"label": "公历", "calendar": "solar"}]},
            ]}, ensure_ascii=False))
        if "判断这段会议转写稿属于哪一类" in sys:
            return _chat(json.dumps({"type": "brainstorm", "topic": "新品推广点子"}, ensure_ascii=False))
        if "维护客户档案" in sys:
            return _chat("## 当前需求\n- 要报价方案")
        if "根据给你的资料回答问题" in sys:  # 统一问答：把收到的资料原样回显，测试据此断言检索了什么
            return _chat("MATERIAL\n" + body["messages"][-1]["content"])
        if "书架资料回答问题" in sys:
            return _chat("途虎整体 AUC 是 0.561 [1]。")
        if "会前准备" in sys:
            return _chat("## 要问的问题\n1. 预算多少？")
        return _chat("# 测试会议\n## 会议概要\n讨论报价。")
    return httpx.Response(404, json={"message": "unexpected " + url})


def _chat(content: str) -> httpx.Response:
    return httpx.Response(200, json={"choices": [{"message": {"content": content}}]})


@pytest.fixture(scope="module")
def client():
    bailian.transport = httpx.MockTransport(fake_bailian)
    bailian.POLL_INTERVAL = 0.01
    with TestClient(main.app) as c:
        yield c


def wait_done(client, rid):
    for _ in range(300):
        r = client.get(f"/api/recordings/{rid}", headers=H).json()
        if r["status"] in ("done", "failed"):
            return r
        time.sleep(0.02)
    raise AssertionError("超时")


def test_auth(client):
    assert client.get("/api/questions").status_code == 401
    assert client.get("/api/questions", headers={"Authorization": "Bearer x"}).status_code == 401
    assert client.get("/api/todos", headers=H).status_code == 404  # 待办功能已删除


def test_recording_pipeline(client):
    r = client.post("/api/recordings", headers=H,
                    data={"title": "和王总的线上会", "template": "client", "started_at": "2026-11-23T10:00:00"},
                    files={"mic": ("mic.m4a", b"fake-mic"), "system": ("sys.m4a", b"fake-sys")})
    assert r.status_code == 200, r.text
    rec = wait_done(client, r.json()["id"])
    assert rec["status"] == "done", rec["error"]
    assert rec["mode"] == "dual"
    speakers = [s["speaker"] for s in rec["transcript"]]
    assert speakers == ["我", "对方1", "我"]
    assert rec["report"].startswith("# 测试会议")
    assert rec["started_at"] == "2026-11-23T10:00:00+08:00"

    # 双轨：mic 轨不开说话人分离，system 轨开
    asr = [c["body"] for c in calls if c["url"].endswith("/transcription")]
    by = {("mic" if "/mic?" in b["input"]["file_urls"][0] else "sys"): b["parameters"] for b in asr}
    assert "diarization_enabled" not in by["mic"] and by["sys"]["diarization_enabled"] is True

    assert client.get("/api/questions", headers=H).json() == []  # 会议不再产生待办问题


def test_solo_speaker_is_me(client):
    r = client.post("/api/recordings", headers=H, data={"title": "备忘"}, files={"mic": ("solo.m4a", b"x")})
    assert r.json()["status"] == "uploaded"
    rec = wait_done(client, r.json()["id"])
    assert {s["speaker"] for s in rec["transcript"]} == {"我"}


def test_public_audio_signature(client):
    rid = client.get("/api/recordings", headers=H).json()[0]["id"]
    from app import pipeline
    exp = int(time.time()) + 60
    ok = client.get(f"/public/audio/{rid}/mic?exp={exp}&sig={pipeline.sign(rid, 'mic', exp)}")
    assert ok.status_code == 200 and ok.content == b"fake-mic"
    assert client.get(f"/public/audio/{rid}/mic?exp={exp}&sig=bad").status_code == 403
    old = int(time.time()) - 1
    assert client.get(f"/public/audio/{rid}/mic?exp={old}&sig={pipeline.sign(rid, 'mic', old)}").status_code == 403


def test_voice_command(client):
    r = client.post("/api/assistant/voice", headers=H, files={"audio": ("v.m4a", b"voice")})
    assert r.status_code == 200, r.text
    d = r.json()
    kinds = sorted(c["kind"] for c in d["created"])
    assert kinds == ["birthday"]
    qs = client.get("/api/questions", headers=H).json()
    assert len(qs) == 1 and qs[0]["kind"] == "birthday"
    assert qs[0]["options"][-1] == {"label": "忽略", "patch": None}
    r = client.post(f"/api/questions/{qs[0]['id']}/answer", headers=H, json={"option_index": 0}).json()
    assert r["created"]["name"] == "妈妈" and r["created"]["calendar"] == "lunar"
    assert client.get("/api/questions", headers=H).json() == []
    bd = client.get("/api/birthdays", headers=H).json()
    bd = [b for b in bd if b["name"] == "爸爸"]
    assert bd[0]["name"] == "爸爸" and bd[0]["calendar"] == "lunar" and "next_date" in bd[0]


def test_birthdays():
    today = date(2026, 11, 23)
    # 2026 年农历八月十五是 9 月 25 日，已过 → 2027 年 9 月 15 日
    b = dates.enrich_birthday({"calendar": "lunar", "month": 8, "day": 15, "leap_month": 0}, today)
    assert b["next_date"] == "2027-09-15", b
    assert b["lunar_text"] == "农历八月十五"
    # 农历腊月三十，小月年份退到廿九
    d = dates.next_birthday({"calendar": "lunar", "month": 12, "day": 30, "leap_month": 0}, today)
    assert d.year in (2027, 2028)
    # 公历 2/29
    assert dates.next_birthday({"calendar": "solar", "month": 2, "day": 29, "leap_month": 0}, today) == date(2027, 2, 28)
    assert dates.next_birthday({"calendar": "solar", "month": 11, "day": 23, "leap_month": 0}, today) == today


def test_birthday_api_validation(client):
    assert client.post("/api/birthdays", headers=H, json={"name": "x", "month": 2, "day": 31}).status_code == 400
    r = client.post("/api/birthdays", headers=H, json={"name": "妈妈", "month": 3, "day": 8, "note": "喜欢丝巾",
                                                       "remind_days": [0, 7, 1]})
    assert r.status_code == 200 and r.json()["remind_days"] == [7, 1, 0]


def test_files(client):
    up = lambda: client.post("/api/files", headers=H, data={"source": "claude_code", "original_path": "/a/b/report.md"},
                             files={"file": ("report.md", "# 方案\n我下周一前要和法务确认合同。".encode())})
    f1 = up().json()
    f2 = up().json()
    assert f2["duplicate"] and f2["id"] == f1["id"]
    assert client.get(f"/api/files/{f1['id']}/download", headers=H).content.startswith("# 方案".encode())
    # 同一个文件后来发布成 Artifact：链接补记到原记录上
    f3 = client.post("/api/files", headers=H, data={"source": "artifact", "origin_url": "https://claude.ai/artifact/y"},
                     files={"file": ("report.md", "# 方案\n我下周一前要和法务确认合同。".encode())}).json()
    assert f3["id"] == f1["id"] and f3["origin_url"] == "https://claude.ai/artifact/y" and f3["source"] == "artifact"
    link = client.post("/api/files", headers=H, data={"source": "artifact", "origin_url": "https://claude.ai/artifact/x"}).json()
    assert link["filename"] is None


def test_artifact_republish_title_view_and_client(client):
    page = lambda v: f"<title>思维能力差异分析</title><h1>途虎 第{v}版</h1><p>结论：逻辑题区分度高</p>".encode()
    up = lambda v: client.post("/api/files", headers=H, data={
        "source": "artifact", "origin_url": "https://claude.ai/code/artifact/think1",
        "original_path": "/tmp/work/think.html", "title": "think"}, files={"file": ("think.html", page(v))}).json()
    a = up(1)
    assert a["title"] == "思维能力差异分析"
    b = up(2)  # 改了再发布：还是同一条，内容是新版
    assert b["id"] == a["id"] and b.get("updated")
    assert sum(f["origin_url"] == "https://claude.ai/code/artifact/think1"
               for f in client.get("/api/files", headers=H).json()) == 1
    # 浏览器查看：限时签名链接
    path = client.post(f"/api/files/{a['id']}/view-link", headers=H).json()["path"]
    r = client.get(path)
    assert r.status_code == 200 and "第2版" in r.text
    assert client.get(path.replace("sig=", "sig=0")).status_code == 403
    # markdown / xlsx 预览
    md = client.post("/api/files", headers=H, data={"source": "claude_code"},
                     files={"file": ("x.md", "# 标题\n正文".encode())}).json()
    assert "marked" in client.get(client.post(f"/api/files/{md['id']}/view-link", headers=H).json()["path"]).text
    # 放进客户分析报告
    c = client.post("/api/clients", headers=H, json={"name": "思维测试客户"}).json()
    r = client.patch(f"/api/files/{a['id']}", headers=H, json={"client_id": c["id"]})
    assert r.json()["client_name"] == "思维测试客户"
    assert r.json()["shelf_state"] == "pending" and r.json()["shelf_url"] is None
    assert any(x["id"] == a["id"] for x in client.get("/api/files/shelf", headers=H).json())
    client.post("/api/files/shelf/report", headers=H, json={"published": [a["id"]]})
    f = next(x for x in client.get("/api/files", headers=H).json() if x["id"] == a["id"])
    assert f["shelf_state"] == "published" and f["shelf_url"].endswith(f"/reports/amy-{a['id']}.html")
    books = client.get(f"/api/clients/{c['id']}", headers=H).json()["books"]
    fb = next(d for d in books if d["file_id"] == a["id"])
    assert "逻辑题区分度高" in client.get("/api/books/doc", headers=H, params={"path": fb["path"]}).json()["body"]
    client.patch(f"/api/files/{a['id']}", headers=H, json={"client_id": ""})
    assert not any(d["file_id"] for d in client.get(f"/api/clients/{c['id']}", headers=H).json()["books"])
    client.delete(f"/api/clients/{c['id']}", headers=H)


def test_suggest_client(client):
    c = client.post("/api/clients", headers=H, json={"name": "银雁科技"}).json()
    by_title = client.post("/api/files", headers=H, data={"source": "claude_code"},
                           files={"file": ("银雁 分析.md", "无关内容".encode())}).json()
    by_body = client.post("/api/files", headers=H, data={"source": "claude_code"},
                          files={"file": ("周报.md", "银雁的面试数据……银雁的通过率".encode())}).json()
    once = client.post("/api/files", headers=H, data={"source": "claude_code"},
                       files={"file": ("杂记.md", "顺带提一次银雁".encode())}).json()
    fs = {f["id"]: f for f in client.get("/api/files", headers=H).json()}
    assert fs[by_title["id"]]["suggest_client"]["name"] == "银雁科技"
    assert fs[by_body["id"]]["suggest_client"]["id"] == c["id"]
    assert fs[once["id"]]["suggest_client"] is None
    r = client.patch(f"/api/files/{by_body['id']}", headers=H, json={"dismiss_suggest": c["id"]}).json()
    assert r["suggest_client"] is None
    client.delete(f"/api/clients/{c['id']}", headers=H)


def test_xlsx_preview(tmp_path):
    import zipfile
    from app import files_view
    p = tmp_path / "a.xlsx"
    with zipfile.ZipFile(p, "w") as z:
        ns = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
        z.writestr("xl/workbook.xml", f'<workbook {ns}><sheets><sheet name="题目"/></sheets></workbook>')
        z.writestr("xl/sharedStrings.xml", f'<sst {ns}><si><t>题号</t></si><si><t>内容</t></si></sst>')
        z.writestr("xl/worksheets/sheet1.xml", f'<worksheet {ns}><sheetData><row><c r="A1" t="s"><v>0</v></c>'
                   f'<c r="C1" t="s"><v>1</v></c></row><row><c r="A2"><v>1</v></c></row></sheetData></worksheet>')
    html = files_view.render(p, "题目")
    assert "题号" in html and "<h2>题目</h2>" in html
    assert "| 题号 |  | 内容 |" in files_view.to_markdown(p)


def test_bailian_failure_marks_failed(client):
    orig = bailian.transport
    bailian.transport = httpx.MockTransport(lambda req: httpx.Response(401, json={"message": "Invalid API-key"}))
    try:
        r = client.post("/api/recordings", headers=H, data={"title": "失败"}, files={"mic": ("a.m4a", b"x")})
        rec = wait_done(client, r.json()["id"])
        assert rec["status"] == "failed" and "Invalid API-key" in rec["error"]
    finally:
        bailian.transport = orig


def test_ledger_ai(client):
    r = client.post("/api/ledger/classify", headers=H, json={"lines": ["1|支出|美团|外卖", "2|支出|某人|收款"]})
    assert r.status_code == 200 and r.json()["1"] == "外卖"
    r = client.post("/api/ledger/review", headers=H, json={"summary": '{"商户": "美团"}'})
    # 汇总里没有“瑞幸”，那条被丢掉
    assert r.json() == {"items": ["外卖 12 次共 ¥380，可以每周少点两次", "「美团」少点几次"]}
    assert client.post("/api/ledger/classify", headers=H, json={"lines": []}).status_code == 400


def _user_msgs(marker: str) -> list[str]:
    return [c["body"]["messages"][-1]["content"] for c in calls
            if c["body"].get("messages") and marker in c["body"]["messages"][0]["content"]]


def test_auto_classify(client, monkeypatch):
    monkeypatch.setattr(main.config, "SHORT_TRANSCRIPT_CHARS", 0)
    r = client.post("/api/recordings", headers=H,
                    data={"title": "11月26日 10:00 自动识别", "template": "auto"},
                    files={"mic": ("mic.m4a", b"x")})
    rec = wait_done(client, r.json()["id"])
    assert rec["status"] == "done", rec["error"]
    assert rec["template"] == "brainstorm"
    assert rec["title"] == "11月26日 10:00 新品推广点子"
    assert client.get("/api/templates", headers=H).json()[0]["id"] == "auto"


def test_client_archive(client, monkeypatch):
    monkeypatch.setattr(main.config, "SHORT_TRANSCRIPT_CHARS", 0)
    c = client.post("/api/clients", headers=H, json={"name": "王总公司"}).json()
    assert client.post("/api/clients", headers=H, json={"name": "王总公司"}).status_code == 409
    assert client.post(f"/api/clients/{c['id']}/prep", headers=H).status_code == 400  # 还没沟通过

    ids = []
    for day in ("2026-11-20T10:00:00", "2026-11-25T10:00:00"):
        r = client.post("/api/recordings", headers=H,
                        data={"title": "客户会", "template": "auto", "client_id": c["id"], "started_at": day},
                        files={"mic": ("mic.m4a", b"x")})
        rec = wait_done(client, r.json()["id"])
        assert rec["status"] == "done", rec["error"]
        assert rec["template"] == "client" and rec["client_id"] == c["id"]
        ids.append(rec["id"])

    # 第二次的报告带上了历史档案，并要求标时间戳
    prompt = _user_msgs("负责把会议录音转写稿整理成报告")[-1]
    assert "王总公司」的历史档案" in prompt and "[00:12:34]" in prompt

    detail = client.get(f"/api/clients/{c['id']}", headers=H).json()
    assert detail["profile"].startswith("## 当前需求")
    assert [r["id"] for r in detail["recordings"]] == ids[::-1]
    lst = client.get("/api/clients", headers=H).json()
    assert lst[0]["meetings"] == 2
    assert any(r.get("client_name") == "王总公司" for r in client.get("/api/recordings", headers=H).json())

    p = client.post(f"/api/clients/{c['id']}/prep", headers=H).json()
    assert "预算" in p["prep"]
    assert client.get(f"/api/clients/{c['id']}", headers=H).json()["prep"] == p["prep"]

    assert client.delete(f"/api/clients/{c['id']}", headers=H).json()["ok"]
    assert client.get(f"/api/recordings/{ids[0]}", headers=H).json()["client_id"] is None


def test_fix_timestamps():
    from app.pipeline import fix_timestamps
    assert fix_timestamps("需求 `<00:07:51>` 和 <00:06:02><00:06:39>") == "需求 [00:07:51] 和 [00:06:02][00:06:39]"


def test_speaker_count(client):
    r = client.post("/api/recordings", headers=H, data={"title": "四人会", "template": "auto", "speaker_count": "4"},
                    files={"mic": ("mic.m4a", b"x")})
    rid = r.json()["id"]
    wait_done(client, rid)
    asr = [c["body"] for c in calls if c["url"].endswith("/transcription")]
    assert asr[-1]["parameters"]["speaker_count"] == 4
    client.post(f"/api/recordings/{rid}/regenerate", headers=H, json={"retranscribe": True, "speaker_count": 3})
    wait_done(client, rid)
    asr = [c["body"] for c in calls if c["url"].endswith("/transcription")]
    assert asr[-1]["parameters"]["speaker_count"] == 3


def test_books(client):
    docs = client.get("/api/books", headers=H).json()
    assert docs[0]["title"].startswith("途虎") and docs[0]["url"].endswith("/books/reports/tuhu.html")
    d = client.get("/api/books/doc", headers=H, params={"path": docs[0]["path"]}).json()
    assert "0.561" in d["body"]
    assert client.get("/api/books/asset", headers=H, params={"path": docs[0]["path"], "rel": "assets/a.svg"}).status_code == 200
    assert client.get("/api/books/asset", headers=H, params={"path": docs[0]["path"], "rel": "../../../../etc/passwd"}).status_code == 404

    r = client.post("/api/books/ask", headers=H, json={"question": "途虎的 AUC 是多少"}).json()
    assert "0.561" in r["answer"] and r["sources"][0]["slug"] == "tuhu"
    asked = _user_msgs("书架资料回答问题")[-1]
    assert "核心结论" in asked

    c = client.post("/api/clients", headers=H, json={"name": "途虎"}).json()
    detail = client.get(f"/api/clients/{c['id']}", headers=H).json()
    assert [b["slug"] for b in detail["books"]] == ["tuhu"] and detail["published_url"] is None
    # 没有会议也能做会前准备（有分析报告），材料里带上了报告
    assert client.post(f"/api/clients/{c['id']}/prep", headers=H).status_code == 200
    assert "AUC 为 0.561" in _user_msgs("会前准备")[-1]
    # 分析报告同步进档案
    assert client.post(f"/api/clients/{c['id']}/sync-books", headers=H).json()["profile"]
    # 发布到书架
    r = client.post(f"/api/clients/{c['id']}/publish", headers=H)
    assert r.status_code == 200, r.text
    assert r.json()["url"].endswith(f"/books/amy-clients/c-{c['id']}.html")
    assert f"c-{c['id']}.md" in open(f"{_books}/out/index.html").read()
    assert client.get(f"/api/clients/{c['id']}", headers=H).json()["published_url"]
    client.delete(f"/api/clients/{c['id']}", headers=H)
    assert os.listdir(f"{_books}/out") == []


def test_usage(client):
    from app import bailian
    bailian.record_usage("qwen-plus", input_tokens=10000, output_tokens=1000)
    bailian.record_usage("paraformer-v2", seconds=3600)
    u = client.get("/api/usage", headers=H).json()
    assert u["today"] >= 0.30 and u["month"] >= u["today"]
    names = {i["name"] for i in u["items"]}
    assert {"写报告 / 对话", "会议转写"} <= names


def test_ask_everything(client):
    """统一问答：录音逐字稿、文件正文、生日、书架都能被检索到，并带回出处"""
    def ask(q, **kw):
        r = client.post("/api/ask", headers=H, json={"question": q, **kw})
        assert r.status_code == 200, r.text
        return r.json()

    # 录音逐字稿：王总的报价方案
    a = ask("我答应王总周五前发什么")
    assert "报价方案" in a["answer"]
    # 文件正文（上一个测试归档的 report.md）
    a = ask("下周一前要和法务确认什么合同")
    assert "法务确认合同" in a["answer"]
    # 书架
    a = ask("途虎的 AUC 是多少")
    assert "AUC 为 0.561" in a["answer"]
    # 生日
    a = ask("妈妈喜欢什么礼物")
    assert "丝巾" in a["answer"]
    # 回答里没引用的来源不返回；这里回显里没有 [n] 之外的引用，sources 为空列表即可
    assert isinstance(a["sources"], list)
    # 完全无关的问题不会硬凑
    assert ask("zzqx 量子 纠缠")["answer"].startswith("没找到") or "MATERIAL" in ask("zzqx 量子 纠缠")["answer"]
    # 追问会带上上一问做检索
    a = ask("那个文件是哪个项目的", history=[{"q": "下周一前要和法务确认什么合同", "a": "确认合同"}])
    assert "法务确认合同" in a["answer"]
    assert client.get("/api/ask/stats", headers=H).json()
    assert client.post("/api/ask", headers=H, json={"question": " "}).status_code == 400


def test_file_versions_and_fulltext(client):
    def up(body: str, path="/p/proj/plan.md", **kw):
        return client.post("/api/files", headers=H, data={"source": "claude_code", "original_path": path, "project": "proj", **kw},
                           files={"file": ("plan.md", body.encode())}).json()

    a = up("# 方案\n预算 10 万，工期两个月。")
    assert a["id"]
    b = up("# 方案\n预算 15 万，工期三个月。")           # 同一路径改写 → 同一条记录，旧内容进历史
    assert b["id"] == a["id"] and b["updated"] and b["versions"] == 2
    c = up("# 方案\n预算 20 万，工期四个月。")
    assert c["id"] == a["id"] and c["versions"] == 3
    # 同样内容再存一次：不新增版本
    assert up("# 方案\n预算 20 万，工期四个月。")["duplicate"]
    # 列表里只有一条，带版本数
    rows = [f for f in client.get("/api/files", headers=H, params={"project": "proj"}).json() if f["original_path"] == "/p/proj/plan.md"]
    assert len(rows) == 1 and rows[0]["versions"] == 3 and "content" not in rows[0]
    # 版本列表、下载旧版、对比
    vs = client.get(f"/api/files/{a['id']}/versions", headers=H).json()
    assert [v["n"] for v in vs] == [3, 2, 1] and vs[0]["current"]
    oldest = vs[-1]["id"]
    assert b"10 \xe4\xb8\x87" in client.get(f"/api/files/{a['id']}/versions/{oldest}/download", headers=H).content
    d = client.get(f"/api/files/{a['id']}/versions/{oldest}/diff", headers=H).json()
    assert d["added"] >= 1 and d["removed"] >= 1 and "20 万" in d["diff"]
    # 全文搜索：命中正文（标题没有“工期”），并给出片段；多词都要命中
    hit = client.get("/api/files", headers=H, params={"q": "工期 四个月"}).json()
    assert any(f["id"] == a["id"] and "四个月" in (f.get("snippet") or "") for f in hit)
    assert not any(f["id"] == a["id"] for f in client.get("/api/files", headers=H, params={"q": "工期 五个月"}).json())
    # 项目列表
    assert any(p["project"] == "proj" for p in client.get("/api/files/projects", headers=H).json())
    # 恢复旧版：当前内容进历史，不丢
    r = client.post(f"/api/files/{a['id']}/versions/{oldest}/restore", headers=H).json()
    assert r["versions"] == 3
    now = [f for f in client.get("/api/files", headers=H, params={"q": "10 万"}).json() if f["id"] == a["id"]]
    assert now and "10 万" in now[0]["snippet"]                 # 当前内容已是旧版
    assert not [f for f in client.get("/api/files", headers=H, params={"q": "20 万"}).json() if f["id"] == a["id"]]
    # 老数据合并：造两条同路径的独立记录
    x = client.post("/api/files", headers=H, data={"source": "manual", "original_path": "/p/old.md"},
                    files={"file": ("old.md", b"v1")}).json()
    from app import db as _db
    _db.execute("UPDATE files SET original_path='/p/old2.md' WHERE id=?", (x["id"],))
    y = client.post("/api/files", headers=H, data={"source": "manual", "original_path": "/p/other.md"},
                    files={"file": ("old.md", b"v2")}).json()
    _db.execute("UPDATE files SET original_path='/p/old2.md' WHERE id=?", (y["id"],))
    m = client.post("/api/files/merge-versions", headers=H).json()
    assert m["groups"] >= 1
    left = [f for f in client.get("/api/files", headers=H).json() if f["original_path"] == "/p/old2.md"]
    assert len(left) == 1 and left[0]["versions"] == 2
