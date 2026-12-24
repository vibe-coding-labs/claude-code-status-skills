#!/usr/bin/env bash
# statusbar-git-link.sh — Claude Code statusline 渲染脚本
# 输出: <模型 ID> | <启动脚本名> | <项目名> (git 远程为超链接) | [<服务名>:] <URL> ...
# 依赖: CLAUDE_PROJECT_DIR(Claude Code 注入), bash(OSC8 超链接), git(可选)
# 模型 ID 取自 stdin 会话 JSON 的 model.id(jq 优先, 缺失回退 python3, 都没有则 sed)。
# 第二段=启动脚本名(如 cc-commandcode-001), 便于区分同机并行的多套凭据/链路。
#   优先取环境变量 STATUSBAR_LAUNCHER(由启动器 export); 缺失时按 STATUSBAR_LAUNCHER_AUTO
#   (默认开)在祖先链(最多 8 层)里反查该变量或启动器 argv0; 都取不到回退主机名。
# 自包含: 运行时被复制到 $CLAUDE_DIR, 不 source 外部库。
#
# 可配置环境变量(均有默认值, 覆盖后全局生效):
#   STATUSBAR_URL_FILE        server-url.txt 文件名   (默认 server-url.txt)
#   STATUSBAR_URL_SEP         名称与 URL 分隔符        (默认 |)
#   STATUSBAR_ENTRY_SEP       多个 URL 条目的间隔符    (默认 " | "; 设为 \n 则每条一行)
#   STATUSBAR_COMMENT         注释行前缀              (默认 #)
#   STATUSBAR_LAUNCHER        显式指定启动脚本名(最可靠, 建议启动器 export 它)
#   STATUSBAR_LAUNCHER_AUTO   自动反查开关 0/1        (默认 1; 0 时只认 STATUSBAR_LAUNCHER)
#   STATUSBAR_HOST_AS_FALLBACK 启动器取不到时是否回退主机名 (默认 1; 0 则省略该段)
#   STATUSBAR_ANCHOR_MARK      vibe-anchor 托管会话在启动器段后的标记 (默认 "[va]")
#   VIBE_ANCHOR_SESSION        vibe-anchor 启动脚本注入; 有值(或 TMUX socket 名为 va)即视为托管会话

set -euo pipefail

URL_FILE="${STATUSBAR_URL_FILE:-server-url.txt}"
URL_SEP="${STATUSBAR_URL_SEP:-|}"
# ENTRY_SEP 允许写 \n(字面两字符)表示换行: 每个 URL 条目独占一行, 单行状态栏超宽被 … 截断的问题
# 在多入口项目里就不存在了。默认仍是 " | "(单行)。
ENTRY_SEP="${STATUSBAR_ENTRY_SEP:- | }"
case "$ENTRY_SEP" in
  *'\n'*) ENTRY_SEP="${ENTRY_SEP//\\n/$'\n'}" ;;
esac
COMMENT="${STATUSBAR_COMMENT:-#}"
LAUNCHER_AUTO="${STATUSBAR_LAUNCHER_AUTO:-1}"
HOST_FALLBACK="${STATUSBAR_HOST_AS_FALLBACK:-1}"
ANCHOR_MARK="${STATUSBAR_ANCHOR_MARK:- [va]}"
# 已知启动器清单(冒号分隔): 祖先链反查时用来确认 argv0 确实是本机启动器。
# 用 STATUSBAR_LAUNCHER_NAMES 覆盖; 本机新增启动器时把它加进来即可(或让启动器自己
# export STATUSBAR_LAUNCHER, 那样根本用不到这份清单)。
DEFAULT_LAUNCHER_NAMES="cc-commandcode-001:cc-commandcode-002:cc-commandcode:cc-opencode-go:cc-kimi-leyi:cc-grok:cc-xinli:cc-zhizhuo:bin-cc:st-cc:xunfei-cc:ecloud-cc"
LAUNCHER_NAMES="${STATUSBAR_LAUNCHER_NAMES:-$DEFAULT_LAUNCHER_NAMES}"

# ---------- 工具函数 ----------

# 去除首尾空白
sb_trim() {
  printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# 将 URL 包成 OSC8 超链接, 显示文本=URL 本体
# (Terminator 用 BEL 结尾, 与 Claude Code 文档示例一致)
sb_oschlink() {
  printf '\e]8;;%s\a%s\e]8;;\a' "$1" "$1"
}

# 读取 stdin 的会话 JSON(Claude Code 传入)到 SB_JSON。
# 带超时: statusline 每次刷新都会跑本脚本, stdin 管道在数据写完后不一定关闭,
# 无限等待会让状态栏一直挂起; 超时内没读到就当没有会话 JSON。
# 必须在主 shell 调用一次: 函数若跑在命令替换的子 shell 里, 读到的内容会随子 shell 丢失。
sb_read_session_json() {
  SB_JSON=""
  if [ ! -t 0 ]; then
    IFS= read -r -t 1 SB_JSON || true
  fi
}

# 从会话 JSON 取字段值(点路径, 如 model.id); 解析失败或字段缺失返回空。
sb_json_get() {
  local json="$1" path="$2" val=""
  [ -n "$json" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    val="$(printf '%s' "$json" | jq -r --arg p "$path" 'getpath($p / ".") // empty' 2>/dev/null || true)"
  elif command -v python3 >/dev/null 2>&1; then
    val="$(printf '%s' "$json" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for k in sys.argv[1].split("."):
    if not isinstance(d, dict) or k not in d:
        sys.exit(0)
    d = d[k]
if isinstance(d, (str, int, float)) and not isinstance(d, bool):
    print(d)
' "$path" 2>/dev/null || true)"
  else
    # 最后兜底: 只支持单层对象内的字符串字段(如 "id":"...")
    local key="${path##*.}"
    val="$(printf '%s' "$json" | sed -n "s/.*\"${key}\":\"\([^\"]*\)\".*/\1/p" | head -n1)"
  fi
  printf '%s' "$val"
}

# 从 CLAUDE_PROJECT_DIR 解析项目目录; 无则尝试从会话 JSON 的 workspace.project_dir 解析
sb_project_dir() {
  local dir="${CLAUDE_PROJECT_DIR:-}"
  if [ -n "$dir" ]; then
    printf '%s' "$dir"; return 0
  fi
  dir="$(sb_json_get "${SB_JSON:-}" "workspace.project_dir")"
  if [ -n "$dir" ]; then
    printf '%s' "$dir"
  else
    echo "(no project)"; return 1
  fi
}

# 当前会话正在使用的模型 ID(stdin JSON 的 model.id); 取不到返回空
sb_model_id() {
  sb_json_get "${SB_JSON:-}" "model.id"
}

# ---------- 启动脚本名 ----------

# 读指定进程的某环境变量值; 无权/不存在返回空
sb_proc_env() {
  local pid="$1" key="$2" line=""
  [ -r "/proc/$pid/environ" ] || return 0
  line="$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep -m1 "^${key}=" || true)"
  printf '%s' "${line#*=}"
}

# 显式指定的名字: 只做 basename + 去空白(完全信任调用方)
sb_clean_name() {
  local v="$1"
  v="${v##*/}"
  sb_trim "$v"
}

# 反查得到的名字要像启动器(丢弃 claude 本体/中间层/过短的名字)
sb_looks_like_launcher() {
  local v="$1"
  [ "${#v}" -ge 4 ] || return 1
  case "$v" in
    claude|claude.exe|node|bash|sh|python*|sub2api-claude|sub2api-cc-group|claude-code) return 1 ;;
  esac
  return 0
}

# 读进程 cmdline 的某一字段(0=argv0)
sb_proc_arg() {
  local pid="$1" idx="$2"
  [ -r "/proc/$pid/cmdline" ] || return 0
  tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | sed -n "$((idx + 1))p"
}

# 父进程 PID: 读 /proc/PID/stat 的 ppid 字段(比 fork ps 快得多)
sb_proc_ppid() {
  local pid="$1" stat
  stat="$(cat "/proc/$pid/stat" 2>/dev/null)" || return 0
  # 第 2 字段 comm 可能含空格/括号, 以最后一个 ') ' 切分后第 2 项才是 ppid
  stat="${stat##*) }"
  printf '%s' "${stat%% *}"
}

# 该 pid 是否自己就是一个启动器: argv0 像启动器, 或者 "bash /path/cc-xxx" 形式的脚本
sb_pid_launcher_name() {
  local pid="$1" a0 a1
  a0="$(sb_clean_name "$(sb_proc_arg "$pid" 0)")"
  if [ -n "$a0" ] && sb_looks_like_launcher "$a0"; then
    printf '%s' "$a0"; return 0
  fi
  case "$a0" in
    bash|sh|dash|zsh)
      a1="$(sb_clean_name "$(sb_proc_arg "$pid" 1)")"
      [ -n "$a1" ] && sb_looks_like_launcher "$a1" && printf '%s' "$a1"
      ;;
  esac
}

# 反查启动脚本名: 走祖先链(最多 8 层), 依次看 STATUSBAR_LAUNCHER 环境变量
# (启动器 export 的, exec 后仍保留) 与进程自身是不是启动器(argv0 或解释器后的脚本)。
# 全程只读 /proc, 不 fork 外部命令, 保证状态栏刷新够快。
sb_launcher_from_procs() {
  local pid="$PPID" i=0 v
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null && [ "$i" -lt 8 ]; do
    v="$(sb_clean_name "$(sb_proc_env "$pid" STATUSBAR_LAUNCHER)")"
    if [ -n "$v" ] && sb_looks_like_launcher "$v"; then printf '%s' "$v"; return 0; fi
    v="$(sb_pid_launcher_name "$pid")"
    if [ -n "$v" ] && sb_known_launcher "$v"; then printf '%s' "$v"; return 0; fi
    pid="$(sb_proc_ppid "$pid")"
    i=$((i + 1))
  done
  return 0
}

# 名字是否属于已知启动器清单
sb_known_launcher() {
  local name="$1" n
  local IFS=':'
  for n in $LAUNCHER_NAMES; do
    [ -n "$n" ] && [ "$name" = "$n" ] && return 0
  done
  return 1
}

# 当前 Claude 会话是否由 vibe-anchor 托管:
#   1) vibe-anchor 的启动脚本 export 了 VIBE_ANCHOR_SESSION=va-...；
#   2) 兜底看 TMUX socket 路径是否是 vibe-anchor 的独立 server（/tmp/tmux-<uid>/va）。
sb_is_anchored() {
  [ -n "${VIBE_ANCHOR_SESSION:-}" ] && return 0
  case "${TMUX:-}" in
    */va,*) return 0 ;;
  esac
  return 1
}

# 状态栏第二段文本: 启动脚本名; 取不到时按配置回退主机名(默认)或省略该段(空)。
# 若会话由 vibe-anchor 托管，在段尾追加标记（默认 [va]），一眼区分托管与否。
sb_launcher_label() {
  local v="" mark=""
  if sb_is_anchored; then mark="$ANCHOR_MARK"; fi
  if [ -n "${STATUSBAR_LAUNCHER:-}" ]; then
    v="$(sb_clean_name "$STATUSBAR_LAUNCHER")"
  elif [ "$LAUNCHER_AUTO" = 1 ]; then
    v="$(sb_launcher_from_procs)"
  fi
  if [ -z "$v" ] && [ "$HOST_FALLBACK" = 1 ]; then hostname -s 2>/dev/null || true; fi
  [ -n "$mark" ] && { printf '%s%s' "$v" "$mark"; return 0; }
  printf '%s' "$v"
}

# 解析 git remote.origin.url → 可点击的 https 链接(支持 worktree/submodule 的 .git 文件)
sb_git_repourl() {
  local project_dir="$1" remote
  git -C "$project_dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
  remote="$(git -C "$project_dir" config --get remote.origin.url 2>/dev/null || true)"
  [ -n "$remote" ] || return 0
  if [[ "$remote" == git@* ]]; then            # git@host:owner/repo.git → https://host/owner/repo
    printf '%s' "$remote" | sed 's/:/\//g; s/git@/https:\/\//; s/\.git$//'
  elif [[ "$remote" == https://* ]]; then      # https://host/owner/repo.git → 去掉 .git
    printf '%s' "$remote" | sed 's/\.git$//'
  fi
}

# 读取 server-url.txt, 输出由 ENTRY_SEP 连接的 URL 条目(含 OSC8 超链接)
# 格式: 每行一个入口, 注释/空行忽略; 支持 名称|URL 标签(名称在链接外, URL 本体为超链接)
sb_server_urls() {
  local project_dir="$1" urlfile line name url link out=""
  urlfile="$project_dir/$URL_FILE"
  [ -f "$urlfile" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(sb_trim "$line")"
    [ -n "$line" ] || continue                            # 空行忽略
    case "$line" in "$COMMENT"*) continue ;; esac          # 注释忽略
    name=""
    url="$line"
    if [[ "$line" == *"$URL_SEP"* ]]; then                 # 名称|URL 标签格式
      name="${line%%"$URL_SEP"*}"
      url="${line#*"$URL_SEP"}"
      name="$(sb_trim "$name")"
    fi
    url="$(sb_trim "$url")"
    [ -n "$url" ] || continue
    link="$(sb_oschlink "$url")"
    if [ -n "$name" ]; then                                 # 名称前缀为普通文本, 不在链接内
      link="${name}: ${link}"
    fi
    out="${out}${out:+$ENTRY_SEP}${link}"
  done < "$urlfile" || true
  printf '%s' "$out"
}

# ---------- 主流程 ----------
sb_read_session_json
project_dir="$(sb_project_dir)" || { echo "$(sb_launcher_label) | ${project_dir:-}"; exit 0; }
base="$(basename "$project_dir")"
ctx="$(sb_launcher_label)"
repourl="$(sb_git_repourl "$project_dir")"
model="$(sb_model_id)"
extra="$(sb_server_urls "$project_dir")"

# 主体: 启动脚本名(取不到为主机名) | 项目名(有 git 远程时项目名为超链接)
if [ -n "$repourl" ]; then
  body="$(printf '%s | \e]8;;%s\a%s\e]8;;\a' "$ctx" "$repourl" "$base")"
else
  body="${ctx} | ${base}"
fi
[ -n "$ctx" ] || body="${base}"    # 两段都取不到时不留空段

# 模型 ID 在最前, URL 条目在最后, 各段用 " | " 连接
out=""
[ -n "$model" ] && out="$model"
out="${out:+$out | }$body"
[ -n "$extra" ] && out="$out | $extra"
printf '%s\n' "$out"
