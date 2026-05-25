#!/usr/bin/env bash
# Arches WSL dev environment health check.
# Checks; does not install or configure. Run after cloning and after each step of onboarding.md.
# Exit 0 = all required checks pass. Exit 1 = one or more [FAIL] checks.
set -uo pipefail

PASS=0; FAIL=0; WARN=0

if [ -t 1 ]; then
  C_GREEN="\033[0;32m"; C_RED="\033[0;31m"; C_YELLOW="\033[0;33m"
  C_CYAN="\033[0;36m";  C_BOLD="\033[1m";   C_RESET="\033[0m"
else
  C_GREEN=""; C_RED=""; C_YELLOW=""; C_CYAN=""; C_BOLD=""; C_RESET=""
fi

ok()      { printf "${C_GREEN}[OK]${C_RESET}   %s\n" "$1"; PASS=$((PASS+1)); }
fail()    { printf "${C_RED}[FAIL]${C_RESET} %s\n" "$1"; FAIL=$((FAIL+1))
            [ -n "${2:-}" ] && printf "       ${C_YELLOW}→ %s${C_RESET}\n" "$2"; }
warn()    { printf "${C_YELLOW}[WARN]${C_RESET} %s\n" "$1"; WARN=$((WARN+1))
            [ -n "${2:-}" ] && printf "       → %s\n" "$2"; }
info()    { printf "${C_CYAN}[INFO]${C_RESET} %s\n" "$1"; }
section() { printf "\n${C_BOLD}── %s ──${C_RESET}\n" "$1"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "$REPO_ROOT" || { echo "Cannot cd to repo root $REPO_ROOT"; exit 2; }

# ─── 1. ENVIRONMENT ───────────────────────────────────────────────────────────

section "Environment"
info "User:        $(whoami)"
info "Shell:       ${SHELL:-unknown}"
info "Working dir: $REPO_ROOT"

ON_WSL=false
if grep -qi microsoft /proc/version 2>/dev/null; then
  DISTRO=$(grep -oP 'Ubuntu[^ ]+' /proc/version 2>/dev/null || echo "Linux")
  info "Platform:    WSL ($DISTRO)"
  ON_WSL=true
else
  info "Platform:    native Linux"
fi

# ─── 2. RUNTIMES ──────────────────────────────────────────────────────────────

section "Runtimes"

if command -v uv &>/dev/null; then
  UV_VER=$(uv --version 2>/dev/null | awk '{print $2}')
  ok "uv $UV_VER"
else
  fail "uv not installed" "curl -LsSf https://astral.sh/uv/install.sh | sh  (then restart shell)"
fi

if command -v uv &>/dev/null; then
  PY_VER=$(uv run python --version 2>/dev/null | awk '{print $2}' || echo "0.0")
  PY_MINOR=$(echo "$PY_VER" | cut -d. -f2)
  if [ "${PY_MINOR:-0}" -ge 12 ]; then
    ok "Python $PY_VER (>= 3.12)"
  else
    fail "Python $PY_VER — need >= 3.12" "uv python install 3.12"
  fi
fi

if [ -d ".venv" ]; then
  ok ".venv exists"
else
  fail ".venv not found — Python deps not installed" "uv sync --group dev"
fi

if command -v node &>/dev/null; then
  NODE_VER=$(node --version | sed 's/v//')
  NODE_MAJOR=$(echo "$NODE_VER" | cut -d. -f1)
  if [ "${NODE_MAJOR:-0}" -ge 18 ]; then
    ok "Node $NODE_VER (>= 18)"
  else
    fail "Node $NODE_VER is too old — need >= 18" "Install Node 22.x via NodeSource — see onboarding.md"
  fi
else
  fail "node not found" "curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash - && sudo apt-get install -y nodejs"
fi

if [ -d "node_modules" ]; then
  ok "node_modules exists"
else
  fail "node_modules not found" "npm ci"
fi

# ─── 3. DOCKER & CONTAINERS ───────────────────────────────────────────────────

section "Docker & Containers"

DOCKER_CMD=""
if docker info &>/dev/null 2>&1; then
  DOCKER_CMD="docker"
elif sudo -n docker info &>/dev/null 2>&1; then
  DOCKER_CMD="sudo docker"
else
  if [ -S /var/run/docker.sock ]; then
    warn "Docker socket found but requires password" \
         "Either: sudo usermod -aG docker \$USER && newgrp docker  OR  sudo service docker start"
  elif $ON_WSL; then
    fail "Docker daemon not running" "sudo service docker start"
  else
    fail "Docker daemon not running" "sudo systemctl start docker"
  fi
fi

# vm.max_map_count — Elasticsearch 8.x hard requirement
MAP_COUNT=$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo 0)
if [ "$MAP_COUNT" -ge 262144 ]; then
  ok "vm.max_map_count = $MAP_COUNT (>= 262144 required by Elasticsearch)"
else
  fail "vm.max_map_count = $MAP_COUNT — Elasticsearch will crash" \
       "sudo sysctl -w vm.max_map_count=262144  (add to /etc/sysctl.conf to persist)"
fi

check_container() {
  local name="$1" hint_start="$2" hint_missing="$3"
  if [ -z "$DOCKER_CMD" ]; then
    warn "Skipping container check for '$name' — Docker not accessible"
    return
  fi
  local status
  status=$($DOCKER_CMD inspect "$name" --format '{{.State.Status}}' 2>/dev/null || echo "missing")
  case "$status" in
    running)  ok  "Container $name: running" ;;
    exited)   fail "Container $name: exited"    "$hint_start" ;;
    missing)  fail "Container $name: not found" "$hint_missing" ;;
    *)        fail "Container $name: $status"   "$hint_start" ;;
  esac
}

check_container "db"            \
  "cd $REPO_ROOT && sudo docker compose up -d" \
  "cd $REPO_ROOT && sudo docker compose up -d"

check_container "elasticsearch" \
  "cd $REPO_ROOT && sudo docker compose up -d" \
  "cd $REPO_ROOT && sudo docker compose up -d"

check_container "redis"         \
  "cd $REPO_ROOT && sudo docker compose up -d" \
  "cd $REPO_ROOT && sudo docker compose up -d"

# Warn if db container has no named volume — data loss risk on recreate
if [ -n "$DOCKER_CMD" ]; then
  DB_VOL=$($DOCKER_CMD inspect db --format '{{range .Mounts}}{{.Name}}{{end}}' 2>/dev/null || echo "")
  if [ -z "$DB_VOL" ]; then
    warn "No named volume mounted on 'db' container — data will be lost if container is recreated"
  fi
fi

# ─── 4. SERVICE CONNECTIVITY ──────────────────────────────────────────────────

section "Service Connectivity"

check_tcp() {
  local host="$1" port="$2" label="$3" hint="$4"
  if timeout 2 bash -c "echo >/dev/tcp/$host/$port" 2>/dev/null; then
    ok "$label responding on $host:$port"
    return 0
  else
    fail "$label not reachable at $host:$port" "$hint"
    return 1
  fi
}

check_tcp localhost 5432 "PostgreSQL" "sudo docker start db"
check_tcp localhost 6379 "Redis"      "sudo docker start redis"

if check_tcp localhost 9200 "Elasticsearch" "sudo docker start elasticsearch"; then
  ES_STATUS=$(curl -s --max-time 3 "http://localhost:9200/_cluster/health" 2>/dev/null \
    | grep -o '"status":"[^"]*"' | head -1 || echo "")
  case "$ES_STATUS" in
    *green*)  ok "Elasticsearch cluster status: green" ;;
    *yellow*) warn "Elasticsearch cluster status: yellow (normal for single-node dev)" ;;
    *red*)    fail "Elasticsearch cluster status: red" "sudo docker logs elasticsearch | tail -20" ;;
    *)        warn "Elasticsearch port open but health status unavailable" ;;
  esac
fi

# ─── 5. CONFIGURATION ─────────────────────────────────────────────────────────

section "Configuration"

SETTINGS_LOCAL="arches/settings_local.py"

if [ -f "$SETTINGS_LOCAL" ]; then
  ok "arches/settings_local.py exists"

  # DB password — settings.py defaults to "postgis" but Docker container uses "postgres"
  if grep -q '"postgis"' "$SETTINGS_LOCAL" 2>/dev/null; then
    fail "DB PASSWORD appears to be 'postgis' (the stale default)" \
         "Change PASSWORD to 'postgres' in $SETTINGS_LOCAL — the kartoza Docker image uses POSTGRES_PASS=postgres"
  else
    ok "DB PASSWORD is not the stale default 'postgis'"
  fi

  # Elasticsearch scheme — settings.py defaults to https, local Docker uses plain http
  if grep -q '"scheme".*"http"' "$SETTINGS_LOCAL" 2>/dev/null; then
    ok "Elasticsearch scheme: http (correct for local Docker without TLS)"
  else
    fail "Elasticsearch host config missing 'scheme' or uses 'https'" \
         "Set: ELASTICSEARCH_HOSTS = [{\"scheme\": \"http\", \"host\": \"localhost\", \"port\": 9200}]"
  fi

  # user_permission cache — Arches 8.2 requires this named cache entry explicitly
  if grep -q '"user_permission"' "$SETTINGS_LOCAL" 2>/dev/null; then
    ok "CACHES: user_permission backend defined"
  else
    fail "CACHES missing 'user_permission' key — Arches will raise InvalidCacheBackendError" \
         "Add user_permission Redis entry to CACHES in $SETTINGS_LOCAL — see onboarding.md"
  fi

else
  fail "arches/settings_local.py not found" \
       "Create it — full contents in docs/SITREP/onboarding.md"
fi

# ─── 6. DATABASE ──────────────────────────────────────────────────────────────

section "Database"

if command -v pg_isready &>/dev/null; then
  if pg_isready -h localhost -p 5432 -U postgres -q 2>/dev/null; then
    ok "pg_isready: PostgreSQL accepting connections"
  else
    fail "PostgreSQL not accepting connections" "sudo docker start db && wait a few seconds"
  fi
fi

if command -v psql &>/dev/null; then
  DB_TABLE_COUNT=$(PGPASSWORD=postgres psql -h localhost -U postgres -d arches \
    -c "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public';" \
    -tA 2>/dev/null || echo "error")
  if [ "$DB_TABLE_COUNT" = "error" ]; then
    fail "Cannot connect to 'arches' database — may not exist or setup_db not run yet" \
         "uv run python manage.py setup_db --force"
  elif [ "${DB_TABLE_COUNT:-0}" -gt 10 ]; then
    ok "arches database schema initialized ($DB_TABLE_COUNT public tables)"
  else
    warn "arches database has only ${DB_TABLE_COUNT:-0} public tables — setup may be incomplete" \
         "uv run python manage.py setup_db --force"
  fi
else
  warn "psql not found — skipping schema check" "sudo apt-get install -y postgresql-client-16"
fi

# ─── 7. FRONTEND ASSETS ───────────────────────────────────────────────────────

section "Frontend Assets"

# This file is auto-generated by Django's AppConfig.ready() — must exist before webpack can run
if [ -f "frontend_configuration/webpack-metadata.json" ]; then
  ok "frontend_configuration/webpack-metadata.json exists"
else
  fail "frontend_configuration/webpack-metadata.json missing — webpack cannot run without it" \
       "Run any Django management command first: uv run python manage.py shell -c \"pass\""
fi

# webpack-stats.json is generated by the webpack build — required for Django to serve pages
if [ -f "webpack/webpack-stats.json" ]; then
  ok "webpack/webpack-stats.json exists"
else
  fail "webpack/webpack-stats.json missing — frontend not compiled" \
       "npx cross-env webpack --config ./webpack/webpack.config.dev.js"
fi

# ─── 8. SERVER PORT ───────────────────────────────────────────────────────────

section "Server Port"

if timeout 1 bash -c "echo >/dev/tcp/localhost/8000" 2>/dev/null; then
  PID_8000=$(lsof -ti :8000 2>/dev/null | head -1 || echo "")
  if [ -n "$PID_8000" ]; then
    CMD_8000=$(ps -p "$PID_8000" -o args= 2>/dev/null || echo "unknown process")
    if echo "$CMD_8000" | grep -q "manage.py"; then
      ok "Port 8000: Django dev server already running (PID $PID_8000)"
    else
      fail "Port 8000 in use by: $CMD_8000" "kill $PID_8000  (or use a different port)"
    fi
  else
    warn "Port 8000 appears in use (could not identify PID)"
  fi
else
  ok "Port 8000 is free"
fi

# ─── 9. FRAMEWORK CHECK ───────────────────────────────────────────────────────

section "Framework Check"

if command -v uv &>/dev/null && [ -f ".venv/bin/python" ] && [ -f "$SETTINGS_LOCAL" ]; then
  CHECK_OUT=$(uv run python manage.py check 2>&1)
  CHECK_EXIT=$?
  if [ $CHECK_EXIT -eq 0 ]; then
    ok "manage.py check: no errors"
  else
    fail "manage.py check returned errors" "Fix errors listed below"
    echo "$CHECK_OUT" | tail -15 | sed 's/^/  /'
  fi
else
  warn "Skipping manage.py check — prerequisites (uv / .venv / settings_local.py) not all ready"
fi

# ─── SUMMARY ──────────────────────────────────────────────────────────────────

printf "\n%s\n" "─────────────────────────────────────────────"
printf "  ${C_GREEN}[OK]${C_RESET} %d   ${C_RED}[FAIL]${C_RESET} %d   ${C_YELLOW}[WARN]${C_RESET} %d\n" \
  "$PASS" "$FAIL" "$WARN"
printf "%s\n" "─────────────────────────────────────────────"

if [ $FAIL -eq 0 ]; then
  printf "\n${C_GREEN}${C_BOLD}All required checks passed.${C_RESET}\n"
  printf "Start the server:\n"
  printf "  cd %s\n" "$REPO_ROOT"
  printf "  uv run python manage.py runserver\n\n"
  exit 0
else
  printf "\n${C_RED}${C_BOLD}%d check(s) failed. Fix each [FAIL] before starting the server.${C_RESET}\n" "$FAIL"
  printf "Setup reference: docs/SITREP/onboarding.md\n\n"
  exit 1
fi
