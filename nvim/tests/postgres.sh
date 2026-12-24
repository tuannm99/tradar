#!/usr/bin/env bash
# Runs the specs marked `-- needs: postgres` against a real, throwaway
# Postgres: the local server binaries when installed, else a container.
# TRADAR_TEST_POSTGRES=postgres://... uses that server instead (the specs
# drop and recreate the schemas `public` and `other` in it!).
# Usage: nvim/tests/postgres.sh [name-filter]
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
filter=${1:-postgres}

if [ -z "${TRADAR_TEST_POSTGRES:-}" ]; then
  port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  bin=$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1 || true)
  bin=${bin:-$(dirname "$(command -v initdb 2>/dev/null || echo /none/x)")}
  if [ -x "$bin/initdb" ]; then
    dir=$(mktemp -d /tmp/tradar-pg.XXXXXX)
    as=()
    # Postgres refuses to run as root.
    if [ "$(id -u)" = 0 ]; then chown postgres "$dir"; as=(runuser -u postgres --); fi
    trap '(cd / && "${as[@]}" "$bin/pg_ctl" -D "$dir/data" -m immediate stop >/dev/null 2>&1) || true; rm -rf "$dir"' EXIT
    (cd / && "${as[@]}" "$bin/initdb" -D "$dir/data" -U postgres -A trust -E UTF8 --locale=C.UTF-8 --no-sync >/dev/null)
    (cd / && "${as[@]}" "$bin/pg_ctl" -D "$dir/data" -w -l "$dir/log" \
      -o "-p $port -c listen_addresses=127.0.0.1 -c unix_socket_directories=$dir -c fsync=off" start >/dev/null)
    export PATH="$bin:$PATH"
  else
    id=$(docker run -d --rm -e POSTGRES_HOST_AUTH_METHOD=trust -p "127.0.0.1:$port:5432" postgres:16-alpine)
    trap 'docker stop -t 0 "$id" >/dev/null' EXIT
    # -h: the init phase listens on the unix socket only.
    for _ in $(seq 60); do docker exec "$id" pg_isready -q -h 127.0.0.1 && break; sleep 0.5; done
  fi
  export TRADAR_TEST_POSTGRES="postgres://postgres@127.0.0.1:$port/postgres"
fi
command -v psql >/dev/null || { echo "psql is needed to seed and check the database" >&2; exit 2; }
"$ROOT/nvim/tests/run.sh" "$filter"
