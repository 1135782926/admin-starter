#!/usr/bin/env bash
# =============================================================================
# lerd-init.sh —— 一条命令初始化 Laravel + web 前端，并挂到 lerd 的 .test 域名
#
# 用法（在 WSL 里、项目根目录执行）：
#   ./lerd-init.sh                 # 交互式，回车即用默认值
#   ./lerd-init.sh -y              # 全默认，不提问（脚本/CI 用）
#   ./lerd-init.sh --force-clone   # 重新 clone 前端，覆盖 web/
#   ./lerd-init.sh --skip-install  # 只做配置，不跑 pnpm install（依赖需自行在宿主装好）
#   ./lerd-init.sh --skip-db       # 跳过建库 / migrate / db:seed（只配域名和环境）
#   ./lerd-init.sh --no-group      # web 用独立域名，不挂成 Laravel 的子域名
#   ./lerd-init.sh --help
#
# 数据库初始化（第 7 步）：lerd db:create + php artisan migrate + db:seed，
# 三步都幂等，重跑脚本不会丢数据。种子只在 APP_ENV=local|testing 时建 admin/admin。
# admin:bootstrap 需要交互输入密码，脚本不代跑，收尾会给出命令。
#
# 依赖装在宿主，且在问域名之前就装好（第 2 步）：composer install / pnpm install
# 都在 WSL 宿主跑；web/ 会 bind-mount 进容器，容器里只跑 vite（不再自己装依赖）。
#
# 你会被问三件事：
#   1) 项目名称     默认 = 当前目录名（admin-starter）
#   2) Laravel 域名 默认 = <项目名>.test
#   3) web 二级域名 默认 = web，自动拼成 web.<主域名> → web.admin-starter.test
#      （也可直接填完整域名，如 web.test）
#
# 站点组：web 域名是 Laravel 域名的子域时，脚本最后自动执行
#   lerd group add <Laravel 站> <二级域名>，即 web.admin-starter.test 挂在 admin-starter.test 之下。
#   站点名也由域名自动拼：web.admin-starter → 站点名 web-admin-starter。--no-group 可关掉分组。
#
# 目录结构（就地初始化，当前目录就是 Laravel 根）：
#   <root>/            ← Laravel（artisan / composer.json / .lerd.yaml）
#   <root>/web/        ← 前端（art-design-pro / Vite）
# =============================================================================
set -euo pipefail

# ----------------------------- 默认值（按需改） ------------------------------
DEFAULT_PHP_VERSION="8.5"        # 没装 lerd 版本文件时用这个
DEFAULT_NODE_VERSION="22"        # 同上；已有 .node-version 会优先沿用
FRONTEND_REPO="https://github.com/Daymychen/art-design-pro"
WEB_DIR_NAME="web"
DEFAULT_WEB_LABEL="web"          # 前端二级域名默认值 → web.test

# ----------------------------- 输出小工具 ------------------------------------
if [[ -t 1 ]]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_CYN=$'\033[36m'
  C_BLD=$'\033[1m';  C_DIM=$'\033[2m';  C_RST=$'\033[0m'
else
  C_RED=; C_GRN=; C_YEL=; C_CYN=; C_BLD=; C_DIM=; C_RST=
fi
step() { printf '\n%s▶ %s%s\n' "$C_CYN" "$*" "$C_RST"; }
ok()   { printf '  %s✓%s %s\n' "$C_GRN" "$C_RST" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_YEL" "$C_RST" "$*"; }
die()  { printf '\n%s✗ %s%s\n' "$C_RED" "$*" "$C_RST" >&2; exit 1; }

# ----------------------------- 参数 ------------------------------------------
ASSUME_YES=0; FORCE_CLONE=0; SKIP_INSTALL=0; SKIP_DB=0; GROUP=1
for arg in "$@"; do
  case "$arg" in
    -y|--yes)        ASSUME_YES=1 ;;
    --force-clone)   FORCE_CLONE=1 ;;
    --skip-install)  SKIP_INSTALL=1 ;;
    --skip-db)       SKIP_DB=1 ;;
    --no-group)      GROUP=0 ;;
    # 打印文件头注释（到 set -euo pipefail 之前），不用写死行号
    -h|--help)       awk 'NR>2 { if ($0 ~ /^set -euo pipefail/) exit; if ($0 ~ /^# =+$/) next; sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *)               die "未知参数：$arg（用 --help 查看）" ;;
  esac
done

ask() {  # ask "提示" "默认值" → 结果放 REPLY_ANS
  local prompt="$1" def="$2" ans=""
  if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then REPLY_ANS="$def"; return 0; fi
  printf '  %s%s%s [%s%s%s]: ' "$C_DIM" "$prompt" "$C_RST" "$C_CYN" "$def" "$C_RST" >&2
  read -r ans || true
  REPLY_ANS="${ans:-$def}"
}

slugify()       { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+|-+$//g'; }
normalize_domain() {  # web → web.test；web.admin-starter → web.admin-starter.test；a.test 原样
  local d="${1// /}"
  d="${d#http://}"; d="${d#https://}"; d="${d%%/*}"; d="${d%/}"
  d="$(printf '%s' "$d" | tr '[:upper:]' '[:lower:]')"
  [[ -n "$d" ]] || return 0
  [[ "$d" == *.test ]] || d="$d.test"
  printf '%s' "$d"
}
domain_label()  { printf '%s' "${1%.test}"; }

set_env() {  # set_env <file> <KEY> <VALUE>：有则替换，无则追加
  local f="$1" k="$2" v="$3"
  [[ -f "$f" ]] || return 0
  grep -qE "^[[:space:]]*${k}=" "$f" && sed -i -E "/^[[:space:]]*${k}=/d" "$f"
  printf '%s=%s\n' "$k" "$v" >> "$f"
}

# ----------------------------- 1. 环境检查 ------------------------------------
step "检查运行环境"
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$ROOT"
case "$ROOT" in
  /mnt/*) die "项目在 Windows 盘符下（$ROOT），请放到 WSL 家目录（如 ~/admin-starter）再跑" ;;
esac

command -v lerd >/dev/null 2>&1 || die "找不到 lerd，请先安装 lerd（lerd install）"
LERD_BIN_DIR="${LERD_BIN_DIR:-$HOME/.local/share/lerd/bin}"
[[ -d "$LERD_BIN_DIR" ]] && export PATH="$LERD_BIN_DIR:$PATH" || true

for c in composer git php; do
  command -v "$c" >/dev/null 2>&1 || die "缺少 $c（lerd 没装好？试 lerd install 或 lerd php:use $DEFAULT_PHP_VERSION）"
done
command -v node >/dev/null 2>&1 || warn "找不到 node，pnpm install 可能失败"
ok "lerd      $(lerd --version 2>/dev/null | head -1)"
ok "composer  $(composer --version 2>/dev/null | head -1 | awk '{print $1,$2,$3}')"
ok "php       $(php -v 2>/dev/null | head -1 | awk '{print $1,$2}')"
ok "node      $(node -v 2>/dev/null)"

# 包管理器：必须是 WSL 原生 pnpm（Windows 版在 systemd 里跑不起来 → 502）
PNPM=""
if [[ -x "$LERD_BIN_DIR/pnpm" ]]; then
  PNPM="$LERD_BIN_DIR/pnpm"
  ok "pnpm      $PNPM（lerd 自带）"
elif command -v pnpm >/dev/null 2>&1; then
  PNPM="$(command -v pnpm)"
  case "$PNPM" in
    /mnt/*)
      warn "pnpm 解析到 Windows 版（$PNPM），装不了依赖；请在 /etc/wsl.conf 里设 appendWindowsPath = false，或 export LERD_BIN_DIR=~/.local/share/lerd/bin"
      PNPM=""
      ;;
    *) ok "pnpm      $PNPM（$("$PNPM" --version 2>/dev/null)）" ;;
  esac
elif command -v corepack >/dev/null 2>&1; then
  corepack enable >/dev/null 2>&1 || true
  corepack prepare pnpm@latest --activate >/dev/null 2>&1 || true
  PNPM="$(command -v pnpm || true)"
  [[ -n "$PNPM" ]] && ok "pnpm      $PNPM（$("$PNPM" --version 2>/dev/null)）" || warn "corepack 启用 pnpm 失败"
else
  warn "找不到 pnpm 和 corepack，前端依赖装不了"
fi

# 版本沿用仓库里已有的，没有才用默认值（文件不存在时 cat 会失败，别让 set -e 直接退出）
PHP_VER="$(cat "$ROOT/.php-version" 2>/dev/null | tr -d '[:space:]' || true)"
NODE_VER="$(cat "$ROOT/.node-version" 2>/dev/null | tr -d '[:space:]' || true)"
[[ -n "$PHP_VER"  ]] || PHP_VER="$DEFAULT_PHP_VERSION"
[[ -n "$NODE_VER" ]] || NODE_VER="$DEFAULT_NODE_VERSION"
ok "PHP $PHP_VER / Node $NODE_VER（来自 .php-version / .node-version）"

# ----------------------------- 2. 装依赖（宿主） -----------------------------
# 耗时的网络操作先做完：装失败能立刻发现，之后重跑脚本改域名不用再等安装。
step "安装依赖（都在宿主执行）"

# 2.1 Laravel 依赖：composer install 幂等，没东西可装时几秒就结束，
#     所以不管骨架是否已存在都跑一次，保证 vendor/ 跟 composer.lock 一致。
step "Laravel 依赖"
if [[ -f "$ROOT/artisan" ]]; then
  ok "已是 Laravel 项目"
elif [[ -f "$ROOT/composer.json" ]]; then
  ok "发现 composer.json"
else
  ok "目录里还没有 Laravel，用 composer create-project 生成骨架"
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  composer create-project laravel/laravel "$TMP_DIR/app" --no-interaction --prefer-dist
  shopt -s dotglob nullglob
  mv "$TMP_DIR/app"/* "$ROOT"/
  shopt -u dotglob nullglob
  ok "Laravel 骨架已就位"
fi

if [[ -f "$ROOT/composer.json" ]]; then
  if [[ ! -f "$ROOT/vendor/autoload.php" ]]; then
    ok "vendor/ 缺失，执行 composer install"
  else
    ok "执行 composer install（没东西可装时会直接跳过）"
  fi
  composer install --no-interaction --prefer-dist \
    || warn "composer install 失败；检查网络/代理后重试：composer install"
fi

# 2.2 前端代码：没有才 clone
step "准备前端 $WEB_DIR_NAME/"
WEB="$ROOT/$WEB_DIR_NAME"
if [[ -f "$WEB/package.json" && $FORCE_CLONE -eq 0 ]]; then
  ok "$WEB_DIR_NAME/ 已有前端代码，复用（要覆盖请加 --force-clone）"
elif [[ -n "$(ls -A "$WEB" 2>/dev/null || true)" && $FORCE_CLONE -eq 0 ]]; then
  warn "$WEB_DIR_NAME/ 非空但没有 package.json，跳过 clone"
else
  rm -rf "$WEB"; mkdir -p "$WEB"
  git clone --depth 1 "$FRONTEND_REPO" "$WEB" || die "clone 失败，检查网络或代理后重试"
  ok "已 clone $FRONTEND_REPO"
fi

# 2.3 前端依赖：容器不再自己装，全靠宿主
if [[ $SKIP_INSTALL -eq 0 ]]; then
  [[ -n "$PNPM" ]] || die "pnpm 不可用，装不了前端依赖；装好 pnpm 后重试，或加 --skip-install 跳过"
  step "安装前端依赖（pnpm install，宿主）"
  if ( cd "$WEB" && "$PNPM" install ); then
    ok "依赖安装完成"
  else
    warn "pnpm install 失败；常见原因是 ERR_PNPM_IGNORED_BUILDS，需在 pnpm-workspace.yaml 里 allowBuilds 后重试"
  fi
else
  warn "--skip-install：跳过 pnpm install，依赖需自行在宿主安装"
fi

# 容器启动时会检查这个文件，缺了会直接退出并提示去宿主装依赖
if [[ -f "$WEB/node_modules/vite/bin/vite.js" ]]; then
  ok "web/node_modules 就绪，容器可直接启动"
else
  warn "找不到 $WEB/node_modules/vite/bin/vite.js；前端容器会启动失败，请先 cd $WEB && pnpm install"
fi

# ----------------------------- 3. 问三件事 ------------------------------------
step "项目信息（回车 = 用默认值）"
def_name="$(slugify "$(basename "$ROOT")")"
[[ -n "$def_name" ]] || def_name="admin-starter"

ask "项目名称" "$def_name"
SLUG="$(slugify "$REPLY_ANS")"
[[ -n "$SLUG" ]] || die "项目名称不能为空"

ask "Laravel 域名" "$SLUG"
API_DOMAIN="$(normalize_domain "$REPLY_ANS")"
[[ -n "$API_DOMAIN" ]] || API_DOMAIN="$(normalize_domain "$SLUG")"
API_LABEL="$(domain_label "$API_DOMAIN")"          # admin-starter.test → admin-starter

# web 域名 = <二级域名标签>.<主域名>，默认 web → web.admin-starter.test
ask "web 前端二级域名（拼在主域名后，默认 web）" "$DEFAULT_WEB_LABEL"
WEB_INPUT="$(printf '%s' "$REPLY_ANS" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
WEB_INPUT="${WEB_INPUT#http://}"; WEB_INPUT="${WEB_INPUT#https://}"
WEB_INPUT="${WEB_INPUT%%/*}"; WEB_INPUT="${WEB_INPUT%.}"
[[ -n "$WEB_INPUT" ]] || WEB_INPUT="$DEFAULT_WEB_LABEL"
case "$WEB_INPUT" in
  *.test)            WEB_DOMAIN="$(normalize_domain "$WEB_INPUT")" ;;            # 直接给了完整域名
  *".$API_LABEL")    WEB_DOMAIN="$(normalize_domain "$WEB_INPUT")" ;;            # 已经带了主域名
  *)                 WEB_DOMAIN="$(normalize_domain "$WEB_INPUT.$API_LABEL")" ;; # 拼接主域名
esac
WEB_LABEL="$(domain_label "$WEB_DOMAIN")"
[[ "$API_DOMAIN" != "$WEB_DOMAIN" ]] || die "Laravel 和 web 不能用同一个域名"
ok "Laravel → https://$API_DOMAIN"
ok "web     → https://$WEB_DOMAIN"

# ----------------------------- 4. 配置 Laravel -------------------------------
step "配置 Laravel"
printf '%s\n' "$PHP_VER"  > "$ROOT/.php-version"
printf '%s\n' "$NODE_VER" > "$ROOT/.node-version"

# .lerd.yaml：没有才写，避免覆盖你已调好的 services / workers
if [[ ! -f "$ROOT/.lerd.yaml" ]]; then
  cat > "$ROOT/.lerd.yaml" <<EOF
php_version: "$PHP_VER"
node_version: "$NODE_VER"
services:
  - mysql
  - redis
EOF
  ok "生成 .lerd.yaml（PHP $PHP_VER / Node $NODE_VER / mysql+redis）"
else
  ok ".lerd.yaml 已存在，保留原配置"
fi

# Laravel .env
if [[ ! -f "$ROOT/.env" && -f "$ROOT/.env.example" ]]; then
  cp "$ROOT/.env.example" "$ROOT/.env"
  ok "由 .env.example 生成 .env"
fi
if [[ -f "$ROOT/.env" ]]; then
  DB_NAME="$(printf '%s' "$SLUG" | tr '-' '_')"
  set_env "$ROOT/.env" APP_URL "https://$API_DOMAIN"
  set_env "$ROOT/.env" DB_DATABASE "$DB_NAME"
  ok "APP_URL=https://$API_DOMAIN"
  if ! grep -qE '^APP_KEY=base64:' "$ROOT/.env"; then
    php artisan key:generate --force --ansi >/dev/null 2>&1 && ok "已生成 APP_KEY" || warn "key:generate 失败，稍后手动跑 php artisan key:generate"
  fi
fi

# ----------------------------- 5. 前端环境变量 -------------------------------
step "写前端环境变量"
cd "$WEB"
if [[ ! -f .env && -f .env.example ]]; then
  cp .env.example .env
  ok "由 .env.example 生成 .env"
fi

# 容器模式下前端跑在 podman 容器里，回源要走 host.docker.internal；否则走 127.0.0.1
detect_api_target() {
  if grep -qE '^[[:space:]]*container:' "${1:-.lerd.yaml}" 2>/dev/null; then
    printf 'http://host.docker.internal'
  else
    printf 'http://127.0.0.1'
  fi
}
API_TARGET="$(detect_api_target .lerd.yaml)"

set_env .env VITE_LERD_WEB_HOST  "$WEB_DOMAIN"    # → vite allowedHosts
set_env .env VITE_LERD_API_HOST  "$API_DOMAIN"    # → 反代时覆写 Host 头
set_env .env VITE_API_URL        "/"
set_env .env VITE_API_PROXY_URL  "$API_TARGET"
ok "VITE_LERD_WEB_HOST=$WEB_DOMAIN"
ok "VITE_LERD_API_HOST=$API_DOMAIN"
ok "VITE_API_PROXY_URL=$API_TARGET"

# ----------------------------- 6. 挂到 lerd ----------------------------------
step "挂到 lerd（生成 nginx vhost + HTTPS 证书）"
( cd "$ROOT" && lerd link "$SLUG" ) || warn "Laravel 站点 link 失败；若已存在可先 lerd unlink"

# 站点名由 web 域名自动拼：web.admin-starter → web-admin-starter
# （直接叫 web 会和别处已注册的 "web" 撞名，lerd 会退化成 web-2）
WEB_SITE_NAME="$(slugify "$WEB_LABEL")"
[[ -n "$WEB_SITE_NAME" ]] || WEB_SITE_NAME="$(slugify "${SLUG}-web")"

# web 域名是 Laravel 域名的子域（web.admin-starter.test ⊂ admin-starter.test）→ 走站点组
WEB_SUB=""
case "$WEB_DOMAIN" in
  *".$API_DOMAIN") WEB_SUB="${WEB_DOMAIN%".$API_DOMAIN"}" ;;
esac

if [[ -n "$WEB_SUB" && $GROUP -eq 1 ]]; then
  ok "web 作为 $API_LABEL 的子域名（站点组）"
  # 站点名用 <project>-web：直接叫 web 会和别处已注册的 "web" 撞名，lerd 会退化成 web-2
  ( cd "$WEB" && lerd link "$WEB_SITE_NAME" ) || warn "web 站点 link 失败；若已存在可先 cd $WEB && lerd unlink"

  step "加入站点组（$API_LABEL ↳ $WEB_SUB）"
  if ( cd "$WEB" && lerd group add "$API_LABEL" "$WEB_SUB" ); then
    ok "已分组：https://$WEB_DOMAIN"
  else
    # 重跑脚本时可能已经是组员了，先摘掉再挂一次
    ( cd "$WEB" && lerd group remove ) >/dev/null 2>&1 || true
    if ( cd "$WEB" && lerd group add "$API_LABEL" "$WEB_SUB" ); then
      ok "已重新分组：https://$WEB_DOMAIN"
    else
      warn "lerd group add 失败（版本不支持或域名被占用），退回独立域名"
      ( cd "$WEB" && lerd domain add "$WEB_LABEL" >/dev/null 2>&1 ) || true
      warn "可手动补：cd $WEB && lerd group add $API_LABEL $WEB_SUB"
    fi
  fi
else
  ( cd "$WEB" && lerd link "$WEB_LABEL" ) || warn "web 站点 link 失败；若已存在可先 cd $WEB && lerd unlink"
  ( cd "$WEB" && lerd domain add "$WEB_LABEL" >/dev/null 2>&1 ) || true
fi
( cd "$ROOT" && lerd domain add "$API_LABEL" >/dev/null 2>&1 ) || true

# 组状态与域名复查，直接打在终端上，省得你另开一条命令
if [[ -n "$WEB_SUB" && $GROUP -eq 1 ]]; then
  printf '\n'
  ( cd "$ROOT" && lerd group list ) || warn "lerd group list 没有输出（版本较老？可用 lerd sites 查看）"
fi

# link 之后 lerd 可能才生成/改写 web/.lerd.yaml（例如切成容器模式），这里再校正一次回源地址
NEW_TARGET="$(detect_api_target "$WEB/.lerd.yaml")"
if [[ "$NEW_TARGET" != "$API_TARGET" ]]; then
  set_env "$WEB/.env" VITE_API_PROXY_URL "$NEW_TARGET"
  ok "lerd link 生成的是容器模式，VITE_API_PROXY_URL 已改为 $NEW_TARGET"
fi

cd "$ROOT"

# ----------------------------- 7. 初始化应用数据 ----------------------------
# 建库 + 迁移 + 种子，三步都幂等：重跑脚本不会丢数据，也不会重复建菜单/账号。
# admin:bootstrap 要交互输入两次密码（≥12 位），脚本无法代跑，只在收尾给命令。
if [[ $SKIP_DB -eq 1 ]]; then
  warn "--skip-db：跳过建库 / migrate / db:seed"
elif [[ ! -f "$ROOT/artisan" ]]; then
  warn "没有 artisan，跳过数据库初始化"
else
  step "初始化数据库（建库 + 迁移 + 种子）"

  if ( cd "$ROOT" && lerd db:create ) >/dev/null 2>&1; then
    ok "数据库已就绪（${DB_NAME:-见 .env 的 DB_DATABASE}）"
  else
    warn "lerd db:create 没成功（可能库已存在）；继续迁移，失败再手动跑 lerd db:create"
  fi

  if ( cd "$ROOT" && php artisan migrate --force --no-interaction ); then
    ok "迁移完成"
  else
    warn "migrate 失败；确认数据库可连后重试：php artisan migrate --force"
  fi

  if ( cd "$ROOT" && php artisan db:seed --force --no-interaction ); then
    APP_ENV_VALUE="$(grep -E '^[[:space:]]*APP_ENV=' "$ROOT/.env" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '[:space:]' || true)"
    if [[ "$APP_ENV_VALUE" == "local" || "$APP_ENV_VALUE" == "testing" ]]; then
      ok "种子完成（内置菜单 + 本地超管 admin / admin）"
    else
      ok "种子完成（内置菜单；APP_ENV=${APP_ENV_VALUE:-未知}，不创建账号）"
    fi
  else
    warn "db:seed 失败；可手动跑 php artisan db:seed --force"
  fi
fi

# ----------------------------- 8. 重启服务 -----------------------------------
step "重启 lerd 服务"
if command -v systemctl >/dev/null 2>&1 && systemctl --user list-units >/dev/null 2>&1; then
  UNITS="$(systemctl --user list-units --type=service --all --no-legend 'lerd-*' 2>/dev/null | awk '{print $1}')" || true
  if [[ -n "$UNITS" ]]; then
    for u in $UNITS; do
      systemctl --user reset-failed "$u" >/dev/null 2>&1 || true
      systemctl --user restart "$u"      >/dev/null 2>&1 || true
      ok "重启 $u"
    done
  else
    warn "还没有 lerd-* 服务，首次访问 https://$WEB_DOMAIN 时 lerd 会自动拉起"
  fi
else
  warn "当前环境没有 systemd --user，跳过重启"
fi

# ----------------------------- 9. 收尾 ---------------------------------------
SECURE_HINT=""
if [[ -n "$WEB_SUB" && $GROUP -eq 1 ]]; then
  SECURE_HINT="   # 主站开 HTTPS，子站会跟着一起"
fi

cat <<EOF

${C_BLD}初始化完成${C_RST}
  Laravel  https://$API_DOMAIN
  前端 web https://$WEB_DOMAIN
  项目目录 $ROOT
EOF

if [[ -n "$WEB_SUB" && $GROUP -eq 1 ]]; then
  printf '  域名关系 %s%s ↳ %s%s（站点组）\n' "$C_CYN" "$API_LABEL" "$WEB_SUB" "$C_RST"
fi

cat <<EOF

${C_DIM}常用命令${C_RST}
  lerd sites                      # 看都登记了哪些站点（组员会带 ↳）
  lerd group list                 # 看站点组
  lerd domain list                # 看当前站点域名
  lerd secure $API_LABEL$SECURE_HINT
  systemctl --user status lerd-*-web.service --no-pager
  journalctl --user -u lerd-*-web.service -n 50 --no-pager

${C_DIM}如果前端 502 / 白屏，按顺序查${C_RST}
  1) journalctl 里是不是 env: 'pnpm': No such file or directory  → 容器已不装 pnpm，确认用的是新版 Containerfile.lerd（lerd rebuild）
  2) 是不是 Blocked request ... not allowed                      → 确认 .env 里 VITE_LERD_WEB_HOST=$WEB_DOMAIN
  3) 依赖没装好或 lockfile 变了                                  → 宿主执行 cd $WEB && pnpm install，再 lerd restart

${C_DIM}账号${C_RST}
  本地超管 admin / admin（db:seed 创建，仅 APP_ENV=local|testing）
  生产建超管 / 重置密码：php artisan admin:bootstrap <username>（交互输入两次密码，≥12 位）

${C_DIM}生产部署提醒${C_RST} lerd 的 host-proxy 只用于开发；上线请 pnpm build 出 dist/ 再交给 nginx。
EOF
