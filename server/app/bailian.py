"""百炼 DashScope 调用：录音文件转写、短音频识别、千问对话。

测试时把 `transport` 换成 httpx.MockTransport 即可，不会真的请求百炼。
"""
import asyncio
import base64
import json
import logging
import mimetypes
from pathlib import Path

import httpx

from . import config, db

log = logging.getLogger("amy.bailian")

transport: httpx.AsyncBaseTransport | None = None  # 测试注入
POLL_INTERVAL = 3.0
POLL_TIMEOUT = 3 * 3600


class BailianError(RuntimeError):
    pass


def _client(timeout: float = 120) -> httpx.AsyncClient:
    return httpx.AsyncClient(transport=transport, timeout=timeout)


def _headers(extra: dict | None = None) -> dict:
    if not config.DASHSCOPE_API_KEY:
        raise BailianError("未配置 DASHSCOPE_API_KEY")
    h = {"Authorization": f"Bearer {config.DASHSCOPE_API_KEY}"}
    if extra:
        h.update(extra)
    return h


def _check(resp: httpx.Response) -> dict:
    try:
        data = resp.json()
    except ValueError:
        raise BailianError(f"百炼返回非 JSON（HTTP {resp.status_code}）: {resp.text[:200]}")
    if resp.status_code >= 400:
        msg = data.get("message") or data.get("error", {}).get("message") or resp.text[:200]
        raise BailianError(f"百炼请求失败（HTTP {resp.status_code}）: {msg}")
    return data


# ---------------------------------------------------------------- 花费记录

# 百炼公开单价（元）：大模型按每千 token，语音按每秒。价格变了改这里即可。
PRICES = {
    "qwen-plus": {"in": 0.0008, "out": 0.002},
    "qwen3-vl-plus": {"in": 0.001, "out": 0.01},
    "paraformer-v2": {"sec": 0.00008},
    "qwen3-asr-flash": {"sec": 0.00022},
}
MODEL_NAMES = {"qwen-plus": "写报告 / 对话", "qwen3-vl-plus": "看截图",
               "paraformer-v2": "会议转写", "qwen3-asr-flash": "语音输入"}


def record_usage(model: str, *, input_tokens: int = 0, output_tokens: int = 0, seconds: float = 0) -> None:
    """记一笔花费。记账失败不能影响正常功能。"""
    try:
        p = PRICES.get(model, {})
        cost = (input_tokens * p.get("in", 0) + output_tokens * p.get("out", 0)) / 1000 + seconds * p.get("sec", 0)
        day = db.now()[:10]
        db.execute(
            "INSERT INTO usage (day, model, calls, input_tokens, output_tokens, seconds, cost) VALUES (?,?,1,?,?,?,?) "
            "ON CONFLICT(day, model) DO UPDATE SET calls=calls+1, input_tokens=input_tokens+excluded.input_tokens, "
            "output_tokens=output_tokens+excluded.output_tokens, seconds=seconds+excluded.seconds, cost=cost+excluded.cost",
            (day, model, int(input_tokens), int(output_tokens), float(seconds), cost))
    except Exception:  # noqa: BLE001
        log.exception("记录花费失败")


# ---------------------------------------------------------------- 千问对话

async def chat(messages: list[dict], *, model: str | None = None, json_mode: bool = False,
               temperature: float = 0.3) -> str:
    body: dict = {"model": model or config.LLM_MODEL, "messages": messages, "temperature": temperature}
    if json_mode:
        body["response_format"] = {"type": "json_object"}
    async with _client(300) as c:
        r = await c.post(f"{config.DASHSCOPE_BASE}/compatible-mode/v1/chat/completions",
                         headers=_headers(), json=body)
    data = _check(r)
    u = data.get("usage") or {}
    record_usage(body["model"], input_tokens=u.get("prompt_tokens") or 0, output_tokens=u.get("completion_tokens") or 0)
    return data["choices"][0]["message"]["content"]


async def chat_json(messages: list[dict], **kw) -> dict:
    text = await chat(messages, json_mode=True, **kw)
    text = text.strip()
    if text.startswith("```"):
        text = text.strip("`")
        text = text[text.find("{"):]
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        raise BailianError(f"模型没有返回合法 JSON: {text[:200]}")


# ---------------------------------------------------------------- 百炼临时存储

async def upload_temp(path: Path, model: str) -> str:
    """把本地文件传到百炼临时存储（48 小时有效），返回 oss:// 地址。"""
    async with _client(600) as c:
        r = await c.get(f"{config.DASHSCOPE_BASE}/api/v1/uploads",
                        params={"action": "getPolicy", "model": model}, headers=_headers())
        p = _check(r)["data"]
        key = f"{p['upload_dir']}/{path.name}"
        form = {
            "OSSAccessKeyId": p["oss_access_key_id"],
            "Signature": p["signature"],
            "policy": p["policy"],
            "x-oss-object-acl": p["x_oss_object_acl"],
            "x-oss-forbid-overwrite": p["x_oss_forbid_overwrite"],
            "key": key,
            "success_action_status": "200",
        }
        with path.open("rb") as f:
            r = await c.post(p["upload_host"], data=form, files={"file": (path.name, f)})
        if r.status_code != 200:
            raise BailianError(f"上传百炼临时存储失败（HTTP {r.status_code}）: {r.text[:200]}")
    return f"oss://{key}"


# ---------------------------------------------------------------- 录音文件转写

async def transcribe(file_url: str, *, diarization: bool, speaker_count: int | None = None) -> list[dict]:
    """提交录音文件转写任务并等待结果。返回 [{start, end, speaker, text}]，时间单位秒。"""
    extra = {"X-DashScope-Async": "enable", "Content-Type": "application/json"}
    if file_url.startswith("oss://"):
        extra["X-DashScope-OssResourceResolve"] = "enable"
    params: dict = {"language_hints": ["zh", "en"]}
    if diarization:
        params["diarization_enabled"] = True
        if speaker_count:
            params["speaker_count"] = speaker_count
    if config.ASR_VOCABULARY_ID:
        params["vocabulary_id"] = config.ASR_VOCABULARY_ID
    body = {"model": config.ASR_MODEL, "input": {"file_urls": [file_url]}, "parameters": params}

    async with _client() as c:
        r = await c.post(f"{config.DASHSCOPE_BASE}/api/v1/services/audio/asr/transcription",
                         headers=_headers(extra), json=body)
        task_id = _check(r)["output"]["task_id"]
        log.info("ASR 任务已提交 %s", task_id)

        waited = 0.0
        while True:
            await asyncio.sleep(POLL_INTERVAL)
            waited += POLL_INTERVAL
            r = await c.get(f"{config.DASHSCOPE_BASE}/api/v1/tasks/{task_id}", headers=_headers())
            out = _check(r)["output"]
            status = out.get("task_status")
            if status == "SUCCEEDED":
                break
            if status in ("FAILED", "CANCELED", "UNKNOWN"):
                raise BailianError(f"转写失败: {out.get('code')} {out.get('message')}")
            if waited > POLL_TIMEOUT:
                raise BailianError("转写超时")

        result = (out.get("results") or [{}])[0]
        if result.get("subtask_status") != "SUCCEEDED":
            raise BailianError(f"转写失败: {result.get('code')} {result.get('message')}")
        r = await c.get(result["transcription_url"])
        r.raise_for_status()
        data = r.json()

    ms = (data.get("properties") or {}).get("original_duration_in_milliseconds")
    if ms is None:  # 没有时长字段就用最后一句的结束时间估算
        ms = max((s.get("end_time", 0) for t in data.get("transcripts", []) for s in t.get("sentences", [])), default=0)
    record_usage(config.ASR_MODEL, seconds=ms / 1000)

    segments = []
    for t in data.get("transcripts", []):
        for s in t.get("sentences", []):
            text = (s.get("text") or "").strip()
            if not text:
                continue
            segments.append({
                "start": s.get("begin_time", 0) / 1000,
                "end": s.get("end_time", 0) / 1000,
                "speaker": s.get("speaker_id"),
                "text": text,
            })
    return segments


# ---------------------------------------------------------------- 短音频识别（语音输入）

async def recognize_short(path: Path) -> str:
    mime = mimetypes.guess_type(path.name)[0] or "audio/mp4"
    b64 = base64.b64encode(path.read_bytes()).decode()
    body = {
        "model": config.SHORT_ASR_MODEL,
        "messages": [{"role": "user", "content": [
            {"type": "input_audio", "input_audio": {"data": f"data:{mime};base64,{b64}"}},
        ]}],
        "stream": False,
        "asr_options": {"language": "zh", "enable_itn": True},
    }
    async with _client() as c:
        r = await c.post(f"{config.DASHSCOPE_BASE}/compatible-mode/v1/chat/completions",
                         headers=_headers(), json=body)
    data = _check(r)
    record_usage(config.SHORT_ASR_MODEL, seconds=(data.get("usage") or {}).get("seconds") or 0)
    return (data["choices"][0]["message"]["content"] or "").strip()
