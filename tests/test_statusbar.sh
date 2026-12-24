#!/usr/bin/env bash
# test_statusbar.sh — 隔离冒烟测试
# 用临时 CLAUDE_DIR 验证 install/verify/uninstall 全生命周期, 不碰真实 ~/.claude 配置。
# 覆盖: 双 JSON 后端(jq/python3)、保留已有配置、CLI 选项、--dry-run 无副作用、
#       server-url.txt 边界情形、statusbar 环境变量定制、git 远程超链接、
#       stdin 会话 JSON 的模型 ID。
# 用法: bash tests/test_statusbar.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ESC=$'\033'; BEL=$'\a'

pass() { echo "  ✔ $1"; }
fail() { echo "  ✘ $1" >&2; exit 1; }

# ---------- 1/10 安装 (jq 后端) ----------
export CLAUDE_DIR="$TMP/claude-jq"
echo "==> 1/13 安装 (CLAUDE_DIR=$CLAUDE_DIR, jq 后端)"
bash "$ROOT/scripts/install.sh" >/dev/null || fail "install.sh 失败"
[ -f "$CLAUDE_DIR/statusbar-git-link.sh" ] || fail "状态栏脚本未部署";  pass "脚本已部署"
jq -e '.statusLine.type=="command" and (.statusLine.command|contains("statusbar-git-link.sh"))' "$CLAUDE_DIR/settings.json" >/dev/null || fail "statusLine 未配置"
pass "statusLine 已写入 settings.json"
[ -L "$CLAUDE_DIR/skills/claude-code-status" ] || fail "skill 软链接未注册";  pass "skill 软链接已注册"

# ---------- 2/10 幂等 + 保留已有配置键 ----------
echo "==> 2/13 安装幂等 + 保留已有配置"
jq '.theme="solarized" | .model="opulus"' "$CLAUDE_DIR/settings.json" > "$TMP/s2.json" && mv "$TMP/s2.json" "$CLAUDE_DIR/settings.json"
bash "$ROOT/scripts/install.sh" >/dev/null || fail "重复安装失败";  pass "重复安装 OK"
[ "$(jq -r '.statusLine.command' "$CLAUDE_DIR/settings.json")" = "bash $CLAUDE_DIR/statusbar-git-link.sh" ] || fail "statusLine 指向不符"
pass "statusLine command 正确"
jq -e '.theme=="solarized" and .model=="opulus"' "$CLAUDE_DIR/settings.json" >/dev/null || fail "已有配置键被覆盖"
pass "已有配置键(theme/model)保留"

# ---------- 3/10 状态栏实际输出 ----------
echo "==> 3/13 状态栏实际输出 (带 server-url.txt)"
PROJ="$TMP/proj"; mkdir -p "$PROJ"
printf 'web|http://192.168.1.83:8080\napi|http://192.168.1.83:8081\n' > "$PROJ/server-url.txt"
out="$(CLAUDE_PROJECT_DIR="$PROJ" bash "$CLAUDE_DIR/statusbar-git-link.sh")"
case "$out" in
  *"http://192.168.1.83:8080"*"http://192.168.1.83:8081"*) pass "两个 URL 入口都在输出中" ;;
  *) fail "输出不符合预期: $out" ;;
esac
[[ "$out" == *"${ESC}]8;;http://192.168.1.83:8080${BEL}http://192.168.1.83:8080${ESC}]8;;${BEL}"* ]] \
  && pass "URL 本体为超链接(链接文本=URL, 无前缀)" \
  || fail "超链接范围不符(应只包 URL): $out"
[[ "$out" == *"web: ${ESC}]8;;"* ]] \
  && pass "名称前缀在链接外(普通文本)" \
  || fail "名称前缀进入链接: $out"

# ---------- 4/10 边界: 纯 URL / 末行无换行 / 注释空行 / 空白修剪 ----------
echo "==> 4/13 server-url.txt 边界情形"
PROJ2="$TMP/proj2"; mkdir -p "$PROJ2"
printf '# 注释行\n\n  http://192.168.1.83:9000  \napi|  http://192.168.1.83:9001\nlast|http://192.168.1.83:9002' > "$PROJ2/server-url.txt"
out2="$(CLAUDE_PROJECT_DIR="$PROJ2" bash "$CLAUDE_DIR/statusbar-git-link.sh")"
case "$out2" in
  *"http://192.168.1.83:9000"*"http://192.168.1.83:9001"*"http://192.168.1.83:9002"*) pass "纯 URL/标签 URL/末行无换行 全部渲染" ;;
  *) fail "边界输出缺失: $out2" ;;
esac
[[ "$out2" != *"# 注释行"* && "$out2" != *"9000  "* ]] \
  && pass "注释行被忽略、URL 两侧空白被修剪" \
  || fail "注释/空白处理异常: $out2"
[[ "$out2" == *"api: "* ]] && pass "带名称条目正常" || fail "带名称条目缺失"

# ---------- 5/10 校验 + 卸载 (jq) ----------
echo "==> 5/13 verify + uninstall (jq)"
bash "$ROOT/scripts/verify.sh" >/dev/null || fail "verify.sh 失败";  pass "verify.sh 通过"
bash "$ROOT/scripts/uninstall.sh" >/dev/null || fail "uninstall.sh 失败"
jq -e 'has("statusLine")' "$CLAUDE_DIR/settings.json" >/dev/null && fail "卸载后 statusLine 仍在";  pass "statusLine 已移除"
jq -e '.theme=="solarized"' "$CLAUDE_DIR/settings.json" >/dev/null || fail "卸载误删已有配置";  pass "已有配置键保留"
[ -f "$CLAUDE_DIR/statusbar-git-link.sh" ] && fail "卸载后脚本仍在";  pass "脚本已删除"
[ -L "$CLAUDE_DIR/skills/claude-code-status" ] && fail "卸载后 skill 链接仍在";  pass "skill 软链接已移除"

# ---------- 6/13 python3 后端完整生命周期 ----------
export CLAUDE_DIR="$TMP/claude-py"
echo "==> 6/13 python3 后端完整生命周期"
export CCS_JSON_BACKEND=python3
bash "$ROOT/scripts/install.sh" >/dev/null || fail "[py] 安装失败"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["statusLine"]["command"]=="bash %s/statusbar-git-link.sh" % sys.argv[2]' "$CLAUDE_DIR/settings.json" "$CLAUDE_DIR" || fail "[py] settings 写入异常"
pass "[py] 安装 + settings 写入"
bash "$ROOT/scripts/verify.sh" >/dev/null || fail "[py] verify 失败";  pass "[py] verify 通过"
bash "$ROOT/scripts/uninstall.sh" >/dev/null || fail "[py] 卸载失败"
python3 -c 'import json,sys; assert "statusLine" not in json.load(open(sys.argv[1]))' "$CLAUDE_DIR/settings.json" || fail "[py] 卸载后 statusLine 仍在"
pass "[py] 卸载成功"
unset CCS_JSON_BACKEND

# ---------- 7/13 statusbar 环境变量定制 ----------
# 7-9 节直接跑仓库里的脚本(不经安装, 与安装状态解耦)
echo "==> 7/13 statusbar 环境变量定制"
PROJ3="$TMP/proj3"; mkdir -p "$PROJ3"
printf '; 分号注释\nweb@http://192.168.1.83:7001\napi@http://192.168.1.83:7002\n' > "$PROJ3/urls.txt"
out3="$(STATUSBAR_URL_FILE=urls.txt STATUSBAR_URL_SEP='@' STATUSBAR_ENTRY_SEP=';;' STATUSBAR_COMMENT=';' CLAUDE_PROJECT_DIR="$PROJ3" bash "$ROOT/scripts/statusbar-git-link.sh")"
case "$out3" in
  *"http://192.168.1.83:7001"*";;"*"http://192.168.1.83:7002"*) pass "自定义 URL_FILE/URL_SEP/ENTRY_SEP 生效" ;;
  *) fail "环境变量定制未生效: $out3" ;;
esac
[[ "$out3" != *"分号注释"* ]] && pass "自定义注释字符生效" || fail "自定义注释字符未生效: $out3"

# ---------- 7b/13 ENTRY_SEP=\n 每条 URL 独占一行 ----------
# 状态栏是单行时超宽会被 … 截断; 多入口项目把分隔符设为 \n 即可每行一条, 每条都能完整可点。
echo "==> 7b/13 STATUSBAR_ENTRY_SEP=\\n 让每条 URL 独占一行"
PROJ3b="$TMP/proj3b"; mkdir -p "$PROJ3b"
printf 'web|https://sophia.example.cn\nlan|http://192.168.1.83:8321\n' > "$PROJ3b/server-url.txt"
out3b="$(STATUSBAR_ENTRY_SEP='\n' CLAUDE_PROJECT_DIR="$PROJ3b" bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
case "$out3b" in
  *$'\nlan: '*) pass "两条入口分处两行(第二行以 lan: 开头)" ;;
  *) fail "ENTRY_SEP 换行未生效: $out3b" ;;
esac
[[ "$out3b" == *"web: ${ESC}]8;;https://sophia.example.cn${BEL}https://sophia.example.cn${ESC}]8;;${BEL}"* ]] \
  && pass "分行后超链接仍完整" \
  || fail "分行后超链接异常: $out3b"
# 默认仍是单行
out3c="$(CLAUDE_PROJECT_DIR="$PROJ3b" bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out3c" == *" | lan: "* && "$out3c" != *$'\n'* ]] \
  && pass "默认仍为单行 ' | ' 分隔" \
  || fail "默认分隔被改变: $out3c"


# ---------- 8/13 git 远程 → 超链接 ----------
echo "==> 8/13 git 远程转超链接"
if command -v git >/dev/null 2>&1; then
  PROJ4="$TMP/proj4"; mkdir -p "$PROJ4"; git -C "$PROJ4" init -q
  git -C "$PROJ4" remote add origin git@github.com:acme/demo.git
  out4="$(CLAUDE_PROJECT_DIR="$PROJ4" bash "$ROOT/scripts/statusbar-git-link.sh")"
  [[ "$out4" == *"${ESC}]8;;https://github.com/acme/demo${BEL}proj4${ESC}]8;;${BEL}"* ]] \
    && pass "git@ SSH 远程 → https 超链接(项目名可点击)" \
    || fail "git 超链接不符: $out4"
else
  pass "git 不可用, 跳过"
fi

# ---------- 9/13 无 server-url.txt 时正常 ----------
echo "==> 9/13 无 server-url.txt 时输出正常"
PROJ5="$TMP/proj5"; mkdir -p "$PROJ5"
out5="$(CLAUDE_PROJECT_DIR="$PROJ5" bash "$ROOT/scripts/statusbar-git-link.sh")"
[[ "$out5" == *" | proj5" && "$out5" != *"://"* ]] && pass "无 URL 文件时仅显示启动器段+项目名" || fail "无 URL 文件输出异常: $out5"

# ---------- 10/13 CLI 选项与 --dry-run 无副作用 ----------
echo "==> 10/13 CLI 选项与 --dry-run 无副作用"
export CLAUDE_DIR="$TMP/claude-cli"
bash "$ROOT/scripts/install.sh" --version | grep -Eq '^claude-code-status [0-9]+\.[0-9]+\.[0-9]+' || fail "--version 输出异常: $(bash "$ROOT/scripts/install.sh" --version)"
pass "--version 输出版本号"
bash "$ROOT/scripts/install.sh" --help | grep -q '用法' || fail "--help 未输出用法"
pass "--help 输出用法"
# dry-run 安装: 不产生任何文件
bash "$ROOT/scripts/install.sh" --dry-run >/dev/null || fail "dry-run 安装失败"
[ -e "$CLAUDE_DIR" ] && fail "dry-run 安装产生了文件/目录" || pass "dry-run 安装无副作用"
# 真实安装后 dry-run 卸载: 不动任何东西
bash "$ROOT/scripts/install.sh" >/dev/null || fail "真实安装失败"
bash "$ROOT/scripts/uninstall.sh" --dry-run >/dev/null || fail "dry-run 卸载失败"
[ -f "$CLAUDE_DIR/statusbar-git-link.sh" ] || fail "dry-run 卸载误删脚本"
jq -e 'has("statusLine")' "$CLAUDE_DIR/settings.json" >/dev/null || fail "dry-run 卸载误删 statusLine"
pass "dry-run 卸载无副作用"
# 未知参数告警但不失败
bash "$ROOT/scripts/install.sh" --bogus >/dev/null 2>&1 || fail "未知参数不应导致失败"
pass "未知参数仅告警不失败"

# ---------- 11/13 status.sh 安装状态与同步检查 ----------
export CLAUDE_DIR="$TMP/claude-status"
echo "==> 11/13 status.sh 安装状态与同步检查"
if bash "$ROOT/scripts/status.sh" >/dev/null 2>&1; then fail "未安装时 status.sh 应非零退出"; else pass "未安装时 status.sh 报告缺失(非零)"; fi
bash "$ROOT/scripts/install.sh" >/dev/null || fail "安装失败"
bash "$ROOT/scripts/status.sh" >/dev/null || fail "安装后 status.sh 应为零退出"
pass "安装后 status.sh 报告就绪"
# 篡改已装脚本 → status 报告过期、verify 失败(提示重装)
printf '\n# drift\n' >> "$CLAUDE_DIR/statusbar-git-link.sh"
if bash "$ROOT/scripts/status.sh" >/dev/null 2>&1; then fail "脚本漂移时 status.sh 应非零"; else pass "脚本漂移时 status.sh 报告过期(非零)"; fi
if bash "$ROOT/scripts/verify.sh" >/dev/null 2>&1; then fail "脚本漂移时 verify 应失败"; else pass "脚本漂移时 verify 失败(提示重装)"; fi

# ---------- 12/13 模型 ID(stdin 会话 JSON) ----------
echo "==> 12/13 模型 ID(stdin 会话 JSON 的 model.id)"
PROJ6="$TMP/proj6"; mkdir -p "$PROJ6"
printf 'web|http://192.168.1.83:8080\n' > "$PROJ6/server-url.txt"
JSON6='{"model":{"id":"claude-opus-5","display_name":"Opus"},"workspace":{"project_dir":"'"$PROJ6"'"}}'
# jq 后端: 模型 ID 位于行首, 其后是项目名与 URL
out6="$(printf '%s' "$JSON6" | CLAUDE_PROJECT_DIR="$PROJ6" bash "$ROOT/scripts/statusbar-git-link.sh")"
[[ "$out6" == "claude-opus-5 | "*" | web: "* && "$out6" == *"proj6 | web: "* ]] \
  && pass "jq 后端渲染 model.id(位于行首)" \
  || fail "模型 ID 输出不符: $out6"
# 无 stdin(终端场景): 不出现模型段, 原有输出不变
out6b="$(CLAUDE_PROJECT_DIR="$PROJ6" bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out6b" == *"proj6 | web: "* && "$out6b" != *"claude-opus-5"* ]] \
  && pass "无 stdin 时不显示模型段" \
  || fail "无 stdin 输出异常: $out6b"
# python3 后端: 从 PATH 去掉 jq 所在目录
no_jq_path="$PATH"
if jq_bin="$(command -v jq)"; then
  no_jq_path="$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$(dirname "$jq_bin")" | paste -sd: -)"
fi
out6c="$(printf '%s' "$JSON6" | PATH="$no_jq_path" CLAUDE_PROJECT_DIR="$PROJ6" bash "$ROOT/scripts/statusbar-git-link.sh")"
[[ "$out6c" == *"claude-opus-5"* ]] && pass "python3 后端渲染 model.id" || fail "python3 后端未取到模型 ID: $out6c"
# 无 CLAUDE_PROJECT_DIR: 从 JSON 的 workspace.project_dir 回退
out6d="$(printf '%s' "$JSON6" | env -u CLAUDE_PROJECT_DIR bash "$ROOT/scripts/statusbar-git-link.sh")"
[[ "$out6d" == "claude-opus-5 | "*" | proj6"* ]] \
  && pass "项目目录从会话 JSON 回退且模型 ID 在行首" \
  || fail "JSON 回退项目目录失败: $out6d"

# ---------- 13/13 第二段: 启动脚本名 ----------
echo "==> 13/13 启动脚本名(STATUSBAR_LAUNCHER)与回退"
# 测试可能被包在带 STATUSBAR_LAUNCHER 的会话里(如在 statusline 自身的会话中), 先清掉再测回退
unset STATUSBAR_LAUNCHER STATUSBAR_LAUNCHER_AUTO
PROJ7="$TMP/proj7"; mkdir -p "$PROJ7"
# 显式变量优先, 取 basename
out7="$(CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER=/opt/tools/cc-commandcode-001 \
        bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out7" == "cc-commandcode-001 | proj7"* ]] \
  && pass "第二段显示 STATUSBAR_LAUNCHER 的脚本名(basename)" \
  || fail "启动器名未生效: $out7"
# 变量缺失 + 自动反查关闭 → 回退主机名
out7b="$(CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER_AUTO=0 \
         bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out7b" == "$(hostname -s) | proj7"* ]] \
  && pass "无变量时回退主机名" \
  || fail "主机名回退异常: $out7b"
# 变量缺失 + 自动反查关闭 + 禁止回退 → 该段省略
out7c="$(CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER_AUTO=0 STATUSBAR_HOST_AS_FALLBACK=0 \
         bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out7c" == "proj7" || "$out7c" == "proj7 | "* ]] \
  && pass "禁止回退时省略第二段" \
  || fail "省略第二段异常: $out7c"
# 祖先链反查: 用一个假启动器脚本(名为 cc-kimi-leyi)包住状态栏脚本
FAKE_BIN="$TMP/fakebin"; mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/cc-kimi-leyi" <<FAKE
#!/usr/bin/env bash
CLAUDE_PROJECT_DIR="$PROJ7" bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null
FAKE
chmod +x "$FAKE_BIN/cc-kimi-leyi"
out7d="$(STATUSBAR_LAUNCHER_NAMES=cc-kimi-leyi "$FAKE_BIN/cc-kimi-leyi")"
[[ "$out7d" == "cc-kimi-leyi | proj7"* ]] \
  && pass "未设变量时从祖先进程(argv0)反查到启动器名" \
  || fail "祖先链反查失败: $out7d"
# "bash /path/cc-xxx" 形式(解释器 + 脚本参数)也能认出
cat > "$FAKE_BIN/wrapper" <<FAKE
#!/usr/bin/env bash
exec bash "$FAKE_BIN/cc-kimi-leyi"
FAKE
chmod +x "$FAKE_BIN/wrapper"
out7e="$(STATUSBAR_LAUNCHER_NAMES=cc-kimi-leyi "$FAKE_BIN/wrapper")"
[[ "$out7e" == "cc-kimi-leyi | proj7"* ]] \
  && pass "解释器+脚本名形式的祖先也能识别" \
  || fail "解释器形式反查失败: $out7e"
# STATUSBAR_LAUNCHER_AUTO=0 时不做反查
out7f="$(STATUSBAR_LAUNCHER_NAMES=cc-kimi-leyi STATUSBAR_LAUNCHER_AUTO=0 "$FAKE_BIN/cc-kimi-leyi")"
[[ "$out7f" == "$(hostname -s) | proj7"* ]] \
  && pass "STATUSBAR_LAUNCHER_AUTO=0 时不反查" \
  || fail "关闭反查未生效: $out7f"

# vibe-anchor 托管会话标记: VIBE_ANCHOR_SESSION 存在时在启动器段追加 [va]
out8="$(env -u TMUX CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER=cc-opendesign-003 VIBE_ANCHOR_SESSION=va-proj7-abc12345 \
        bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out8" == "cc-opendesign-003 [va] | proj7"* ]] \
  && pass "vibe-anchor 托管会话在启动器段追加 [va]" \
  || fail "vibe-anchor 标记异常: $out8"
# 非托管会话不加标记（显式清空 VIBE_ANCHOR_SESSION 与 TMUX）
out8b="$(env -u TMUX -u VIBE_ANCHOR_SESSION CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER=cc-opendesign-003 \
         bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out8b" == "cc-opendesign-003 | proj7"* && "$out8b" != *"[va]"* ]] \
  && pass "非托管会话不加 [va] 标记" \
  || fail "非托管会话误加标记: $out8b"
# 兜底: TMUX 指向 va socket 时也识别为托管
out8c="$(env -u VIBE_ANCHOR_SESSION TMUX="/tmp/tmux-1000/va,123,0" CLAUDE_PROJECT_DIR="$PROJ7" STATUSBAR_LAUNCHER=cc-opendesign-003 \
         bash "$ROOT/scripts/statusbar-git-link.sh" </dev/null)"
[[ "$out8c" == "cc-opendesign-003 [va] | proj7"* ]] \
  && pass "TMUX=va socket 兜底识别为托管会话" \
  || fail "va socket 兜底失败: $out8c"

echo ""
echo "✔ 冒烟测试全部通过 (15/15)"
