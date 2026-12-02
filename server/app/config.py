"""艾米后端配置，全部来自环境变量（部署时写在 .env）。"""
import os
from pathlib import Path
from zoneinfo import ZoneInfo

DATA_DIR = Path(os.getenv("AMY_DATA_DIR", "./data")).resolve()
DB_PATH = DATA_DIR / "amy.db"
AUDIO_DIR = DATA_DIR / "audio"
FILES_DIR = DATA_DIR / "files"

# 单用户鉴权：客户端请求头 Authorization: Bearer <AMY_TOKEN>
TOKEN = os.getenv("AMY_TOKEN", "")

# 百炼（直连 DashScope，不走中转站）
DASHSCOPE_API_KEY = os.getenv("DASHSCOPE_API_KEY", "")
DASHSCOPE_BASE = os.getenv("DASHSCOPE_BASE", "https://dashscope.aliyuncs.com").rstrip("/")
ASR_MODEL = os.getenv("AMY_ASR_MODEL", "paraformer-v2")          # 录音文件转写
SHORT_ASR_MODEL = os.getenv("AMY_SHORT_ASR_MODEL", "qwen3-asr-flash")  # 语音输入（短音频同步识别）
SHORT_TRANSCRIPT_CHARS = int(os.getenv("AMY_SHORT_TRANSCRIPT_CHARS", "300"))  # 短于此不套模板
VL_MODEL = os.getenv("AMY_VL_MODEL", "qwen3-vl-plus")  # 截图识别
LLM_MODEL = os.getenv("AMY_LLM_MODEL", "qwen-plus")
# ASR 热词表 id（在百炼控制台/接口创建后填入，可选）
ASR_VOCABULARY_ID = os.getenv("AMY_ASR_VOCABULARY_ID", "")

# 转写服务拉取音频的方式：
#   设置了 AMY_PUBLIC_BASE_URL（如 https://your-server.example.com/amy）→ 生成本服务的限时签名链接
#   否则 → 先上传到百炼临时存储（oss://，48 小时有效）
PUBLIC_BASE_URL = os.getenv("AMY_PUBLIC_BASE_URL", "").rstrip("/")
SIGN_SECRET = os.getenv("AMY_SIGN_SECRET", "") or TOKEN

AUDIO_RETENTION_DAYS = int(os.getenv("AMY_AUDIO_RETENTION_DAYS", "30"))
# 转写稿超过这个字数就先分段总结再汇总
LONG_TRANSCRIPT_CHARS = int(os.getenv("AMY_LONG_TRANSCRIPT_CHARS", "60000"))
# 语音记的生日置信度达到这个值就直接入库；否则进「待你确认」
TODO_AUTO_ACCEPT = float(os.getenv("AMY_TODO_AUTO_ACCEPT", "0.8"))

# 书架（/books/）：原稿目录（只读）、艾米出书的输出目录、对外地址、mkbook 命令
BOOKS_SRC = os.getenv("AMY_BOOKS_SRC", "/books-src")
SHELF_OUT = os.getenv("AMY_SHELF_OUT", "/shelf-out")
BOOKS_PUBLIC_BASE = os.getenv("AMY_BOOKS_PUBLIC_BASE", "https://your-server.example.com/books").rstrip("/")
MKBOOK_BIN = os.getenv("AMY_MKBOOK_BIN", "mkbook")

TZ = ZoneInfo(os.getenv("AMY_TZ", "Asia/Shanghai"))

for d in (DATA_DIR, AUDIO_DIR, FILES_DIR):
    d.mkdir(parents=True, exist_ok=True)
