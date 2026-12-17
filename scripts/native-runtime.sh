#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNTIME_HOME="${BOTTLECRM_RUNTIME_HOME:-$HOME/.local/share/bottlecrm-native}"
TOOLS="$RUNTIME_HOME/tools"
PGROOT="$TOOLS/postgresql16"
PGDATA="$RUNTIME_HOME/data/postgresql16"
PGSOCKET="$RUNTIME_HOME/run/postgresql"
REDIS_DATA="$RUNTIME_HOME/data/redis"
RUN_DIR="$RUNTIME_HOME/run"
LOG_DIR="$RUNTIME_HOME/logs"
PG_CTL="$PGROOT/usr/lib/postgresql/16/bin/pg_ctl"
REDIS_SERVER="$TOOLS/redis/bin/redis-server"
REDIS_CLI="$TOOLS/redis/bin/redis-cli"
PYTHON="$ROOT/backend/.venv/bin/python"
GUNICORN="$ROOT/backend/.venv/bin/gunicorn"
CELERY="$ROOT/backend/.venv/bin/celery"
NODE="$TOOLS/node/bin/node"
FRONTEND_BUILD="$ROOT/frontend/build/index.js"

export LD_LIBRARY_PATH="$PGROOT/usr/lib/x86_64-linux-gnu:$PGROOT/usr/lib/postgresql/16/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

fail() {
  printf 'BottleCRM: %s\n' "$*" >&2
  exit 1
}

pid_file() {
  printf '%s/%s.pid' "$RUN_DIR" "$1"
}

process_marker() {
  case "$1" in
    backend) printf 'crm.wsgi:application' ;;
    worker) printf 'celery -A crm worker' ;;
    beat) printf 'celery -A crm beat' ;;
    frontend) printf 'frontend/build/index.js' ;;
    *) return 1 ;;
  esac
}

process_running() {
  local name="$1" file pid marker
  file="$(pid_file "$name")"
  [[ -s "$file" ]] || return 1
  pid="$(<"$file")"
  marker="$(process_marker "$name")"
  if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && \
     [[ -r "/proc/$pid/cmdline" ]] && tr '\0' ' ' <"/proc/$pid/cmdline" | grep -Fq -- "$marker"; then
    return 0
  fi
  rm -f "$file"
  return 1
}

start_process() {
  local name="$1" workdir="$2"; shift 2
  local file pid
  file="$(pid_file "$name")"
  if process_running "$name"; then
    printf '%s already running (pid %s)\n' "$name" "$(<"$file")"
    return
  fi
  (
    cd "$workdir"
    nohup "$@" >>"$LOG_DIR/$name.log" 2>&1 </dev/null &
    printf '%s\n' "$!" >"$file"
  )
  sleep 1
  if process_running "$name"; then
    printf '%s started (pid %s)\n' "$name" "$(<"$file")"
  else
    tail -n 40 "$LOG_DIR/$name.log" >&2 || true
    fail "$name did not stay running"
  fi
}

stop_process() {
  local name="$1" file pid marker i
  file="$(pid_file "$name")"
  [[ -s "$file" ]] || return
  pid="$(<"$file")"
  marker="$(process_marker "$name")"
  if [[ ! "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null || \
     [[ ! -r "/proc/$pid/cmdline" ]] || ! tr '\0' ' ' <"/proc/$pid/cmdline" | grep -Fq -- "$marker"; then
    rm -f "$file"
    return
  fi
  kill -TERM "$pid"
  for i in {1..20}; do
    if ! kill -0 "$pid" 2>/dev/null; then
      rm -f "$file"
      printf '%s stopped\n' "$name"
      return
    fi
    sleep 1
  done
  kill -KILL "$pid" 2>/dev/null || true
  rm -f "$file"
  printf '%s stopped\n' "$name"
}

start() {
  local bind_host public_api_url
  [[ -f "$ROOT/backend/.env" ]] || fail "backend/.env is missing"
  [[ -x "$PYTHON" && -x "$GUNICORN" && -x "$CELERY" ]] || fail "backend environment is missing"
  [[ -x "$NODE" && -f "$FRONTEND_BUILD" ]] || fail "Node runtime or frontend build is missing"
  [[ -x "$PG_CTL" && -d "$PGDATA" ]] || fail "isolated PostgreSQL 16 cluster is missing"
  [[ -x "$REDIS_SERVER" && -x "$REDIS_CLI" ]] || fail "isolated Redis runtime is missing"
  bind_host="$("$PYTHON" -c 'from dotenv import dotenv_values; import sys; print(dotenv_values(sys.argv[1]).get("BOTTLECRM_BIND_HOST", "127.0.0.1"))' "$ROOT/backend/.env")"
  public_api_url="$("$PYTHON" -c 'from dotenv import dotenv_values; import sys; print(dotenv_values(sys.argv[1]).get("PUBLIC_DJANGO_API_URL", "http://localhost:8000"))' "$ROOT/backend/.env")"
  [[ "$bind_host" =~ ^[A-Za-z0-9.-]+$ ]] || fail "BOTTLECRM_BIND_HOST is invalid"
  [[ "$public_api_url" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || fail "PUBLIC_DJANGO_API_URL is invalid"
  mkdir -p "$RUN_DIR" "$LOG_DIR" "$REDIS_DATA"

  if ! "$PG_CTL" -D "$PGDATA" status >/dev/null 2>&1; then
    "$PG_CTL" -D "$PGDATA" -l "$LOG_DIR/postgresql16.log" \
      -o "-h 127.0.0.1 -p 15432 -k $PGSOCKET -c max_connections=80 -c shared_buffers=256MB" start
  fi
  "$PGROOT/usr/lib/postgresql/16/bin/pg_isready" -h 127.0.0.1 -p 15432 >/dev/null || fail "PostgreSQL 16 is not ready"

  if ! "$REDIS_CLI" -h 127.0.0.1 -p 16379 ping >/dev/null 2>&1; then
    "$REDIS_SERVER" --bind 127.0.0.1 --port 16379 --protected-mode yes \
      --daemonize yes --dir "$REDIS_DATA" --pidfile "$RUN_DIR/redis.pid" \
      --logfile "$LOG_DIR/redis.log" --save '' --appendonly no --loglevel notice
  fi
  [[ "$("$REDIS_CLI" -h 127.0.0.1 -p 16379 ping)" == PONG ]] || fail "Redis is not ready"

  cd "$ROOT/backend"
  "$PYTHON" manage.py migrate --noinput
  "$PYTHON" manage.py collectstatic --noinput
  start_process backend "$ROOT/backend" "$GUNICORN" crm.wsgi:application --bind "$bind_host:8000" --workers 2 --threads 4 --timeout 60
  start_process worker "$ROOT/backend" "$CELERY" -A crm worker --loglevel=INFO --concurrency=2
  start_process beat "$ROOT/backend" "$CELERY" -A crm beat --loglevel=INFO \
    --pidfile "$RUN_DIR/celerybeat-internal.pid" --schedule "$RUN_DIR/celerybeat-schedule.db"
  start_process frontend "$ROOT/frontend" env HOST="$bind_host" PORT=5181 NODE_ENV=production PUBLIC_DJANGO_API_URL="$public_api_url" "$NODE" "$FRONTEND_BUILD"
}

stop() {
  stop_process frontend
  stop_process beat
  stop_process worker
  stop_process backend
  if "$REDIS_CLI" -h 127.0.0.1 -p 16379 ping >/dev/null 2>&1; then
    "$REDIS_CLI" -h 127.0.0.1 -p 16379 shutdown nosave >/dev/null
  fi
  if [[ -x "$PG_CTL" && -d "$PGDATA" ]] && "$PG_CTL" -D "$PGDATA" status >/dev/null 2>&1; then
    "$PG_CTL" -D "$PGDATA" -m fast stop
  fi
}

status() {
  local name result=0
  for name in backend worker beat frontend; do
    if process_running "$name"; then
      printf '%s running (pid %s)\n' "$name" "$(<"$(pid_file "$name")")"
    else
      printf '%s stopped\n' "$name"
      result=1
    fi
  done
  if "$PGROOT/usr/lib/postgresql/16/bin/pg_isready" -h 127.0.0.1 -p 15432 >/dev/null 2>&1; then
    printf 'PostgreSQL 16 ready on 127.0.0.1:15432\n'
  else
    printf 'PostgreSQL 16 stopped\n'
    result=1
  fi
  if [[ "$("$REDIS_CLI" -h 127.0.0.1 -p 16379 ping 2>/dev/null || true)" == PONG ]]; then
    printf 'Redis ready on 127.0.0.1:16379\n'
  else
    printf 'Redis stopped\n'
    result=1
  fi
  return "$result"
}

build_frontend() {
  local bind_host
  [[ -f "$ROOT/backend/.env" ]] || fail "backend/.env is missing"
  bind_host="$("$PYTHON" -c 'from dotenv import dotenv_values; import sys; print(dotenv_values(sys.argv[1]).get("BOTTLECRM_BIND_HOST", "127.0.0.1"))' "$ROOT/backend/.env")"
  [[ "$bind_host" =~ ^[A-Za-z0-9.-]+$ ]] || fail "BOTTLECRM_BIND_HOST is invalid"
  cd "$ROOT/frontend"
  PATH="$TOOLS/node/bin:$TOOLS/pnpm/bin:$PATH" \
    CAM_FRONTEND_ORIGIN="http://$bind_host:5181" \
    pnpm run build
}

case "${1:-}" in
  build) build_frontend ;;
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  status) status ;;
  *) printf 'Usage: %s {build|start|stop|restart|status}\n' "$0" >&2; exit 2 ;;
esac
