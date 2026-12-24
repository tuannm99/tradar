DOCKER_SERVICES := postgres mysql redis mongo elasticsearch5 elasticsearch7 elasticsearch8 clickhouse cassandra rabbitmq kafka

.PHONY: help build build-slim run fmt fmt-check clippy check \
	test test-unit test-docker test-nvim test-nvim-postgres test-nvim-mysql \
	test-core test-sqlite test-socket test-kafka-server test-postgres test-mysql test-redis test-mongo test-elasticsearch test-cassandra test-clickhouse \
	up down ps

CARGO := cargo
COMPOSE := docker compose

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-20s %s\n", $$1, $$2}'
	@printf "  %-20s %s\n" "up-<service>" "Start one docker-compose service, e.g. \`make up-postgres\`"
	@printf "  %-20s %s\n" "down-<service>" "Stop and remove one docker-compose service, e.g. \`make down-postgres\`"
	@printf "  %-20s %s\n" "" "  -> $(DOCKER_SERVICES)"

build: ## cargo build --workspace (every default feature enabled)
	$(CARGO) build --workspace

build-slim: ## Build `tradar-server` with only the connectors in FEATURES, e.g. `make build-slim FEATURES=mongo,elasticsearch` -- skips every other connector's own dependencies entirely (no scylla/sqlx pulled in for a build that doesn't need them)
	$(CARGO) build -p tradar-server --no-default-features --features $(FEATURES)

run: ## cargo run (tradar-server, the headless server)
	$(CARGO) run

fmt: ## Apply cargo fmt to the whole workspace
	$(CARGO) fmt --all

fmt-check: ## Check formatting without writing changes
	$(CARGO) fmt --all -- --check

clippy: ## Lint the whole workspace, warnings as errors
	$(CARGO) clippy --all-targets --workspace -- -D warnings

check: fmt-check clippy test-unit ## Fast pre-commit gate: fmt + clippy + tests that don't need Docker

test-nvim: ## Neovim plugin tests (nvim/tests/*_spec.lua, headless, SQLite only; needs nvim + python3). ONLY=name runs matching specs
	$(CARGO) build -p tradar-server --example greeter_fixture
	nvim/tests/run.sh $(ONLY)

test-nvim-postgres: ## Neovim plugin specs that need a real Postgres (starts a throwaway one: local binaries, else Docker)
	$(CARGO) build -p tradar-server
	nvim/tests/postgres.sh

test-nvim-mysql: ## Neovim plugin specs that need a real MySQL (starts a throwaway one: Docker, else the local mysqld)
	$(CARGO) build -p tradar-server
	nvim/tests/mysql.sh

test: ## Run every test in the workspace (needs Docker for postgres/redis/mongo/elasticsearch)
	$(CARGO) test --workspace

test-unit: ## Tests that never touch Docker or need Kafka's native toolchain (cmake/gcc/libcurl-dev): core, query, sqlite, socket, rabbitmq/http/kafka helpers, tradar-server (default features)
	$(CARGO) test --workspace \
		--exclude tradar-connector-postgres \
		--exclude tradar-connector-mysql \
		--exclude tradar-connector-redis \
		--exclude tradar-connector-mongo \
		--exclude tradar-connector-elasticsearch \
		--exclude tradar-connector-cassandra \
		--exclude tradar-connector-clickhouse

test-docker: test-postgres test-mysql test-redis test-mongo test-elasticsearch test-cassandra test-clickhouse test-kafka-server ## Every connector whose tests need a Docker daemon (testcontainers)

test-core: ## tradar-core only (connections.toml)
	$(CARGO) test -p tradar-core --lib

test-sqlite: ## tradar-connector-sqlite only (real temp-file DB, no Docker)
	$(CARGO) test -p tradar-connector-sqlite --lib

test-socket: ## tradar-connector-socket only (real local TcpListener, no Docker)
	$(CARGO) test -p tradar-connector-socket --lib

test-postgres: ## tradar-connector-postgres only -- needs Docker (testcontainers)
	$(CARGO) test -p tradar-connector-postgres --lib

test-mysql: ## tradar-connector-mysql only -- needs Docker (testcontainers-modules)
	$(CARGO) test -p tradar-connector-mysql --lib

test-redis: ## tradar-connector-redis only -- needs Docker (testcontainers)
	$(CARGO) test -p tradar-connector-redis --lib

test-mongo: ## tradar-connector-mongo only -- needs Docker (testcontainers)
	$(CARGO) test -p tradar-connector-mongo --lib

test-elasticsearch: ## tradar-connector-elasticsearch only -- needs Docker (testcontainers)
	$(CARGO) test -p tradar-connector-elasticsearch --lib

test-cassandra: ## tradar-connector-cassandra only -- needs Docker (testcontainers, GenericImage since no testcontainers-modules support)
	$(CARGO) test -p tradar-connector-cassandra --lib

test-clickhouse: ## tradar-connector-clickhouse only -- needs Docker (testcontainers-modules)
	$(CARGO) test -p tradar-connector-clickhouse --lib

test-kafka-server: ## tradar-server's kafka.* end to end -- needs Docker + the `kafka` feature; set TRADAR_DOCKER_HOST_NETWORK=1 on a Docker without a bridge network
	$(CARGO) test -p tradar-server --features kafka --test rpc_kafka

# --- docker-compose (docker-compose.yml) ---
# These are long-lived dev instances for manually running `tradar` against,
# separate from `cargo test`: the testcontainers-based tests above (postgres/
# redis/mongo/elasticsearch) spin up and tear down their own throwaway
# containers regardless of whether anything here is running.
# Valid names: postgres redis mongo elasticsearch5 elasticsearch7
# elasticsearch8 clickhouse cassandra rabbitmq kafka

up: ## Start every docker-compose service
	$(COMPOSE) up -d

down: ## Stop and remove every docker-compose service
	$(COMPOSE) down

ps: ## Show docker-compose service status
	$(COMPOSE) ps

up-%: ## Start one service, e.g. `make up-postgres` -- see the service list above
	$(COMPOSE) up -d $*

down-%: ## Stop and remove one service, e.g. `make down-postgres`
	$(COMPOSE) down $*
