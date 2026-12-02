# 艾米 Amy · 个人助手

| 目录 | 内容 |
|---|---|
| `server/` | 后端（Python FastAPI + SQLite），部署在自己的云服务器 `/opt/amy` |
| `app/` | 客户端（Flutter，一套代码出 Android + macOS） |
| `mac-agent/` | Claude 文件自动归档（Claude Code hook + 监听 ~/Downloads） |

## 功能

- **录音 → 转写 → 报告**：线下会议用麦克风；Mac 上线上会议同时录系统声音（对方）和麦克风（我），分轨转写，自动区分“我/对方”。
  转写用百炼 paraformer-v2（说话人分离），报告用 qwen-plus，三种模板：通用会议纪要 / 客户沟通 / 面谈记录。
- **待你确认**：艾米拿不准的事（比如生日是农历还是公历）出选择题问你。
- **家人生日**：支持农历（每年自动换算、闰月、小月没有三十）；提前 7 天 / 1 天 / 当天通知，带礼物备注。
- **Claude 文件归档**：Claude Code 写的文档、脚本生成的 docx/pptx/xlsx/pdf、发布的 Artifact、claude.ai 下载的文件。

## 部署后端

```bash
# 本机（把 your-server.example.com 换成你自己的服务器）
COPYFILE_DISABLE=1 tar czf - --no-xattrs --exclude .venv --exclude data --exclude .env -C server . | ssh root@your-server.example.com 'tar xzf - -C /opt/amy'
# 服务器
cd /opt/amy && cp .env.example .env && vi .env     # 填 AMY_TOKEN、DASHSCOPE_API_KEY
mkdir -p data && chown 1000 data
docker compose up -d --build
```

推荐方式：容器 `amy` 加入已有反代的 docker 网络，Caddy 用 `handle_path /amy/*` 反代过来（见 `server/deploy/Caddyfile.snippet`），
对外地址形如 `https://your-server.example.com/amy`，不需要额外开端口。改 Caddyfile 前记得先备份。
百炼（DashScope）API Key 填在服务器的 `.env` 里，不要提交到仓库。

## 客户端

```bash
export PATH=~/development/flutter/bin:$PATH
export PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export JAVA_HOME=$(ls -d ~/development/jdk-17*/Contents/Home)
cd app
flutter build apk --release        # 安卓：build/app/outputs/flutter-apk/app-release.apk
# Mac：用 Xcode（App Store），插件走 Swift Package Manager（系统 Ruby 太旧装不了 CocoaPods）
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
flutter config --enable-swift-package-manager
flutter build macos --release      # 产物 build/macos/Build/Products/Release/amy.app
ditto build/macos/Build/Products/Release/amy.app /Applications/艾米.app
```

首次打开 → 设置 → 填服务器地址和令牌 → 保存并测试连接 → 按提示开通知、精确闹钟、电池无限制。

### 安卓提醒为什么可靠
- 生日同步下来后，用 `AlarmManager` 精确闹钟在本机预约**系统通知**，断网也会准时弹。
- 通知渠道重要性设为最高，会弹横幅；锁屏可见；开机后自动重新预约。
- WorkManager 每 15 分钟后台同步一次，Mac 上新加的生日也能被手机预约上。
- 国产 ROM（小米/华为/OPPO/vivo）需要手动给艾米：**自启动、电池无限制、锁屏通知**，设置页有引导。

## Claude 文件归档

```bash
cd mac-agent && ./install.sh https://your-server.example.com/amy <AMY_TOKEN>
```
- 会修改 `~/.claude/settings.json`（先自动备份），加一个 PostToolUse hook；卸载：`./uninstall.sh`
- hook 在后台子进程里上传，不拖慢 Claude Code；断网时进 `~/.amy/queue.jsonl`，之后自动重传
- `~/Downloads` 只收**下载来源是 claude.ai** 的文件（读 macOS 记录的下载来源）
- claude.ai 网页里的 Artifact 没有公开接口，需要下载下来或在 App 里手动加链接

## 测试

```bash
cd server && .venv/bin/python -m pytest -q    # 用模拟的百炼接口跑全流程
```
