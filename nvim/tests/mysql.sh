#!/usr/bin/env bash
# Runs the specs marked `-- needs: mysql` against a real, throwaway MySQL: a
# container when Docker is running, else the local `mysqld`.
# TRADAR_TEST_MYSQL=mysql://user[:password]@host:port/ uses that server
# instead (the specs drop and recreate the databases `tradar_test` and
# `tradar_other` in it!). Usage: nvim/tests/mysql.sh [name-filter]
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
filter=${1:-mysql}
command -v mysql >/dev/null || { echo "the mysql client is needed to seed and check the database" >&2; exit 2; }

if [ -z "${TRADAR_TEST_MYSQL:-}" ]; then
  port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  if docker info >/dev/null 2>&1; then
    id=$(docker run -d --rm -e MYSQL_ALLOW_EMPTY_PASSWORD=1 -p "127.0.0.1:$port:3306" mysql:8.0)
    trap 'docker stop -t 0 "$id" >/dev/null' EXIT
  else
    dir=$(mktemp -d /tmp/tradar-my.XXXXXX)
    user=$(id -un)
    # mysqld refuses to run as root.
    if [ "$user" = root ]; then user=mysql; chown mysql "$dir"; fi
    trap 'kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -rf "$dir"' EXIT
    pid=
    mysqld --no-defaults --initialize-insecure --user="$user" --datadir="$dir/data" --log-error="$dir/init.log"
    mysqld --no-defaults --user="$user" --datadir="$dir/data" --log-error="$dir/log" --bind-address=127.0.0.1 --port="$port" \
      --socket="$dir/s.sock" --pid-file="$dir/pid" --mysqlx=0 --skip-log-bin --innodb-flush-log-at-trx-commit=0 &
    pid=$!
  fi
  up=
  for _ in $(seq 120); do
    if mysql --no-defaults -h 127.0.0.1 -P "$port" -u root -e 'select 1' >/dev/null 2>&1; then up=1; break; fi
    sleep 0.5
  done
  [ -n "$up" ] || { echo "MySQL did not come up" >&2; exit 1; }
  export TRADAR_TEST_MYSQL="mysql://root@127.0.0.1:$port/"
fi
"$ROOT/nvim/tests/run.sh" "$filter"
