# CLAUDE.md

Guidance for Claude Code (claude.ai/code) in this repository.

## Project state

**Interface: Neovim + `tradar-server`** (`nvim/`, `crates/tradar-server`). `tradar-server` is a headless JSON-RPC server (unix socket) that holds every open connection; Neovim is the editor/navigation/vim-motion layer, and several Neovim sessions share one server. Shape, traits and protocol: `docs/architecture.md`. What's open: `docs/roadmap.md`. The old TUI (`tradar-app`, `tradar-query-workbench`, `tradar-connector-spi`) was removed on 2026-12-23; it lives on in git history only.

## Workspace

Cargo workspace; `cargo run`/`build`/`test` need no `-p` (`default-members = ["crates/tradar-server"]`, binary `tradar-server`). Crates under `crates/`:

- `tradar-query` (`QueryDriver`, result/schema types, statement splitting, completion, edit helpers, `DriverOpener`; no UI, no workspace deps), `tradar-core` (storage: `connections.toml`).
- `tradar-connector-<name>` ×12: `postgres mysql sqlite mongo elasticsearch redis cassandra clickhouse` implement `QueryDriver` and export `opener()`; `kafka rabbitmq http socket` only hold small shared helpers (`tail`/`api`/`request`/`preview`) used by the server's own modules. gRPC lives only in `tradar-server`.
- `tradar-server` (headless server).

Large crates are split by topic (e.g. `QueryDriver` in `query_driver/*`, Mongo in `shell|run|driver|snippets|...`, server in `grpc/` and `server/`, Neovim plugin in `nvim/lua/tradar/*` sharing `ctx.lua`); keep new code in the matching module and tests beside it (`tests.rs` / `tests/`) rather than growing `lib.rs`.

Connectors are gated by Cargo features of `tradar-server` named after the connector id; `default` enables all but `kafka`. Slim build: `cargo build -p tradar-server --no-default-features --features mongo,elasticsearch` (or `make build-slim FEATURES=…`) — skips e.g. `rdkafka`, which needs `cmake`/`gcc`/`libcurl-dev`.

## Rules that matter

- A query connector crate implements `QueryDriver` and exports `opener()` (server). It depends on `tradar-query`, never on another connector; nothing shared depends on a concrete connector. This is what lets new databases be added without touching core.
- Prefer interfaces over concrete types. Keyboard-first; fast startup; large results must paginate rather than load everything.
- Keep each backend's native query language (SQL, Mongo shell JS, ES Query DSL) — no invented unified language.
- Additive protocol changes bump the minor in `protocol::PROTOCOL_VERSION`; mirror the number in `docs/architecture.md`.
- Tests: unit tests for core logic, integration tests per driver, and an `nvim/tests/*_spec.lua` for user-visible plugin behavior (don't leave plugin checks as ad-hoc scripts). Update docs when behavior changes — concisely; history and "why" go to `docs/backlog/` (index: `docs/backlog/README.md`), not into `docs/architecture.md`.

## Commands

- `cargo build` / `cargo run` / `cargo test [name]` / `cargo clippy --all-targets --workspace -- -D warnings` / `cargo fmt`
- `make test-nvim` (or `nvim/tests/run.sh [filter]`): the Neovim plugin's tests -- each `nvim/tests/*_spec.lua` runs in its own headless Neovim against its own `tradar-server` and an empty SQLite database (`nvim/tests/helpers.lua`). Needs `nvim`, `python3` and (first run) network for telescope/plenary, cloned pinned into `.deps/` by `nvim/tests/deps.sh`; no Docker. CI (`.github/workflows/ci.yml`) runs `make check` + `make test-nvim` + `make test-nvim-postgres` + `make test-nvim-mysql` on every push.
- `make test-nvim-postgres` (`nvim/tests/postgres.sh`): specs marked `-- needs: postgres`, against a throwaway real Postgres (local `/usr/lib/postgresql/*` binaries, else Docker; `TRADAR_TEST_POSTGRES=<url>` uses that server and **drops its `public`/`other` schemas**). `make test-nvim` skips them.
- `make test-nvim-mysql` (`nvim/tests/mysql.sh`): same for `-- needs: mysql` (Docker, else the local `mysqld`; needs the `mysql` client; `TRADAR_TEST_MYSQL=<url>` uses that server and **drops its `tradar_test`/`tradar_other` databases**).
- Seven connectors' tests (Postgres, MySQL, Redis, Mongo, Elasticsearch, Cassandra, ClickHouse) start a real backend via `testcontainers` and need a Docker daemon. Without Docker: `make test-unit`. With: `make test-docker` (includes `make test-kafka-server`; set `TRADAR_DOCKER_HOST_NETWORK=1` on Docker without a bridge network).

## Documentation

Docs (`docs/*.md`, `README.md`, `docs/wiki/`) are in Vietnamese; keep technical terms (crate/trait/function names, commands, paths, code) untranslated. Reply to the user in Vietnamese with the same rule. This file stays in English.

- User guide: `docs/wiki/` (laid out for GitHub Wiki) — update the relevant page on any user-visible change; `nvim/README.md` is the plugin reference.

## Non-obvious dependency notes

- `tradar-connector-sqlite` uses `libsqlite3-sys` for `cancel_query` (`sqlite3_interrupt` on a raw handle cached at `connect()`; sqlx's safe API is unreachable while its worker thread is blocked).
- `tradar-connector-mongo` enables `serde_json`'s `preserve_order` so BSON field order survives (Cargo feature unification makes it workspace-wide).
- `reqwest` is shared by Elasticsearch, RabbitMQ (Management API), HTTP and ClickHouse (`FORMAT JSON`).
