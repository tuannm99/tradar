//! MySQL/MariaDB connector: implements `QueryDriver` directly against
//! `sqlx`, and exposes it only through `opener()` --
//! nothing else in this crate is `pub`. One driver for both: MariaDB speaks
//! the same wire protocol sqlx's `mysql` feature targets, and the
//! `information_schema` queries below are plain standard SQL both servers
//! support identically -- no server-specific branching needed anywhere in
//! this file.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use async_trait::async_trait;
use futures_util::TryStreamExt;
use sqlx::mysql::{MySqlPoolOptions, MySqlRow};
use sqlx::{
    Column, Executor, MySql, MySqlConnection, MySqlPool, Row, Transaction, TypeInfo, ValueRef,
};
use tokio::sync::Mutex;

use tradar_query::CONNECT_TIMEOUT;
use tradar_query::{self as query_driver, ColumnInfo, QueryDriver, QueryResult, SchemaInfo};

struct MySqlDriver {
    connection_string: String,
    pool: Option<MySqlPool>,
    /// Held across `execute` calls between a `BEGIN` and its matching
    /// `COMMIT`/`ROLLBACK` -- see `transaction_control`. `None` means every
    /// statement runs straight against the pool and commits on its own,
    /// same as before this existed.
    transaction: Mutex<Option<Transaction<'static, MySql>>>,
    /// Mirrors whether `transaction` is currently `Some`, readable without
    /// locking it -- `QueryDriver::in_transaction` is a plain sync method
    /// the UI calls every frame, and locking an async `Mutex` from there
    /// would mean either blocking the draw or making the call async for
    /// every other driver's sake.
    in_transaction: AtomicBool,
    /// The server's connection id of the running `execute`, with a token
    /// unique to that call -- what `KILL QUERY` aims at. Same mechanism as
    /// `tradar-connector-postgres`'s `current`.
    current: std::sync::Mutex<Option<(u64, u64)>>,
    next_token: AtomicU64,
    /// The database the connection is in (`None`: the target names none).
    database: Option<String>,
    /// `data_type` of every column, from the last `list_schema`: how a value
    /// must be written depends on it, see `literal`.
    column_types: std::sync::Mutex<ColumnTypes>,
}

/// (database, table) -> column (lower case) -> `data_type`.
type ColumnTypes = HashMap<(String, String), HashMap<String, String>>;

/// `value`, as the grid shows it, as a MySQL literal for a column of
/// `data_type`. The grid's own spellings (see `stringify_column`) have to be
/// undone where MySQL would not read them back from a string: `true` in a
/// `TINYINT(1)`, `0x...` in a binary column, a number in a `BIT`.
fn literal(data_type: Option<&str>, value: &str) -> String {
    if value == "NULL" {
        return "NULL".to_string();
    }
    let is_hex = value.strip_prefix("0x").is_some_and(|h| {
        !h.is_empty() && h.len() % 2 == 0 && h.chars().all(|c| c.is_ascii_hexdigit())
    });
    let plain = match data_type.unwrap_or_default() {
        "tinyint" => value.eq_ignore_ascii_case("true") || value.eq_ignore_ascii_case("false"),
        "bit" => !value.is_empty() && value.chars().all(|c| c.is_ascii_digit()),
        "binary" | "varbinary" | "tinyblob" | "blob" | "mediumblob" | "longblob" | "geometry"
        | "point" | "linestring" | "polygon" | "multipoint" | "multilinestring"
        | "multipolygon" | "geomcollection" | "geometrycollection" => is_hex,
        _ => false,
    };
    if plain {
        return value.to_string();
    }
    // A backslash escapes inside a MySQL string.
    format!("'{}'", value.replace('\\', "\\\\").replace('\'', "''"))
}

impl MySqlDriver {
    fn new(connection_string: &str) -> Self {
        Self {
            connection_string: connection_string.to_string(),
            pool: None,
            transaction: Mutex::new(None),
            in_transaction: AtomicBool::new(false),
            current: std::sync::Mutex::new(None),
            next_token: AtomicU64::new(0),
            database: None,
            column_types: std::sync::Mutex::new(ColumnTypes::new()),
        }
    }

    /// `literal` for the columns of `table` (as `edit_source` names it).
    fn literal_for(&self, table: &str) -> impl Fn(&str, &str) -> String + use<> {
        let key = match table.rsplit_once('.') {
            Some((database, table)) => (database.to_string(), table.to_string()),
            None => (self.database.clone().unwrap_or_default(), table.to_string()),
        };
        let types = self
            .column_types
            .lock()
            .unwrap()
            .get(&key)
            .cloned()
            .unwrap_or_default();
        move |column, value| literal(types.get(&column.to_lowercase()).map(String::as_str), value)
    }

    /// Runs `query` on `conn`, with `self.current` naming that connection
    /// meanwhile. Failing to learn the id only means this call cannot be
    /// killed.
    async fn run_tracked(
        &self,
        conn: &mut MySqlConnection,
        query: &str,
    ) -> anyhow::Result<QueryResult> {
        let token = self.next_token.fetch_add(1, Ordering::Relaxed);
        if let Ok(id) = sqlx::query_scalar::<_, u64>("SELECT CONNECTION_ID()")
            .fetch_one(&mut *conn)
            .await
        {
            *self.current.lock().unwrap() = Some((token, id));
        }
        let result = run(&mut *conn, query).await;
        let result = with_empty_columns(conn, query, result).await;
        let mut current = self.current.lock().unwrap();
        if matches!(*current, Some((t, _)) if t == token) {
            *current = None;
        }
        result
    }

    /// Handles a `BEGIN`/`COMMIT`/`ROLLBACK` statement by driving the held
    /// transaction directly, rather than sending the literal text to the
    /// server -- see `transaction_control`'s doc comment for why that
    /// wouldn't work against a connection pool anyway. Idempotent: a
    /// `BEGIN` while already in one, or a `COMMIT`/`ROLLBACK` with nothing
    /// open, is a harmless no-op rather than an error -- the UI gates F8/F9
    /// on `in_transaction()`, so a mismatch here means the grid is already
    /// showing stale state, not that the user did anything wrong.
    async fn handle_transaction_control(
        &self,
        control: query_driver::TransactionControl,
    ) -> anyhow::Result<QueryResult> {
        let pool = self.pool.as_ref().expect("connect() must be called first");
        let mut guard = self.transaction.lock().await;
        match control {
            query_driver::TransactionControl::Begin => {
                if guard.is_none() {
                    *guard = Some(pool.begin().await?);
                    self.in_transaction.store(true, Ordering::Relaxed);
                }
            }
            query_driver::TransactionControl::Commit => {
                if let Some(tx) = guard.take() {
                    tx.commit().await?;
                }
                self.in_transaction.store(false, Ordering::Relaxed);
            }
            query_driver::TransactionControl::Rollback => {
                if let Some(tx) = guard.take() {
                    tx.rollback().await?;
                }
                self.in_transaction.store(false, Ordering::Relaxed);
            }
        }
        Ok(QueryResult::Affected { rows: 0 })
    }
}

/// Formats a MySQL/MariaDB error the same `LINE N: ... ^` shape
/// `tradar-connector-postgres`'s `format_pg_error` produces, when there's a
/// token in the message to point at. Neither server reports a structured
/// character position the way Postgres's wire protocol does, but a syntax
/// error's message conventionally quotes the exact offending token as
/// `... right syntax to use near 'X' at line N` -- enough to recover *a*
/// position to point at after the fact, via `near_token_marker`, the same
/// trick `tradar-connector-sqlite`'s `format_sqlite_error` plays against
/// SQLite's differently-quoted `near "X": ...` message. Anything that
/// doesn't match that shape (a constraint violation, "table doesn't exist",
/// a dropped connection) falls straight through to `sqlx::Error`'s own
/// `Display` unchanged -- there's no token to search for.
fn format_mysql_error(error: sqlx::Error, query: &str) -> anyhow::Error {
    let Some(db_error) = error.as_database_error() else {
        return error.into();
    };
    let message = db_error.message().to_string();
    let Some(marker) = near_token_marker(&message, query) else {
        return error.into();
    };
    anyhow::anyhow!("{message}\n{marker}")
}

/// The `LINE N: ... ^` marker for the token a `near 'X' at line N` message
/// quotes, found by the token's first occurrence in `query` -- approximate
/// (the real mistake could in principle be a later occurrence of the same
/// token, e.g. a repeated typo), but still the closest thing to a position
/// MySQL/MariaDB's own message offers; the explicit line number the message
/// also carries is ignored in favor of `line_and_caret` recomputing it from
/// the token's own position, to stay consistent with the Postgres/SQLite
/// callers of that function. `None` when the message isn't shaped that way,
/// or the token it names doesn't actually occur in `query` (nothing to
/// point at either way).
fn near_token_marker(message: &str, query: &str) -> Option<String> {
    let start = message.find("near '")? + "near '".len();
    let after = &message[start..];
    let end = after.find('\'')?;
    let token = &after[..end];
    if token.is_empty() {
        return None;
    }
    let byte_index = query.find(token)?;
    // `line_and_caret` wants a 1-based *character* index, matching
    // Postgres's own convention -- counting chars up to the byte offset
    // `find` returns, so multi-byte UTF-8 ahead of the token doesn't throw
    // the caret off.
    let char_index = query[..byte_index].chars().count() + 1;
    query_driver::line_and_caret(query, char_index)
}

/// The body of `execute`, generic over what it runs against -- the pool
/// directly, or a held transaction when one is open. Identical either way
/// from here down; only `execute` itself decides which `Executor` to pass.
async fn run<'e, E>(executor: E, query: &'e str) -> anyhow::Result<QueryResult>
where
    E: Executor<'e, Database = MySql>,
{
    // A write reports how many rows it changed; fetching it as a result
    // set would just yield zero rows and look like a SELECT that matched
    // nothing.
    if !query_driver::returns_rows(query) {
        let result = sqlx::query(query)
            .execute(executor)
            .await
            .map_err(|e| format_mysql_error(e, query))?;
        return Ok(QueryResult::Affected {
            rows: result.rows_affected(),
        });
    }

    // Streamed and capped rather than `fetch_all`: the point is to never
    // pull an unbounded result set into memory. One row past the cap is
    // read purely to know whether there were more.
    //
    // `raw_sql`, not `query`: it uses MySQL's text protocol (`COM_QUERY`),
    // so every value arrives as the server's own text -- see
    // `stringify_column`.
    let mut stream = sqlx::raw_sql(query).fetch(executor);
    let mut columns: Vec<String> = Vec::new();
    let mut rows: Vec<Vec<String>> = Vec::new();
    let mut truncated = false;
    let mut budget = query_driver::RowBudget::default();
    while let Some(row) = stream
        .try_next()
        .await
        .map_err(|e| format_mysql_error(e, query))?
    {
        if columns.is_empty() {
            columns = row.columns().iter().map(|c| c.name().to_string()).collect();
        }
        if budget.is_full() {
            truncated = true;
            break;
        }
        let cells: Vec<String> = (0..row.len()).map(|i| stringify_column(&row, i)).collect();
        budget.keep(&cells);
        rows.push(cells);
    }

    Ok(QueryResult::Table {
        columns,
        rows,
        truncated,
    })
}

/// A `SELECT` that matched nothing streams no rows, and the column names
/// only ever arrive with a row -- so the grid would show no header at all.
/// Ask the database to describe the statement (prepare, don't run) instead.
/// Best effort: any failure just leaves the empty result as it was.
async fn with_empty_columns(
    conn: &mut MySqlConnection,
    query: &str,
    result: anyhow::Result<QueryResult>,
) -> anyhow::Result<QueryResult> {
    match result {
        Ok(QueryResult::Table {
            columns,
            rows,
            truncated,
        }) if columns.is_empty() && rows.is_empty() => {
            let columns = match conn.describe(query).await {
                Ok(described) => described
                    .columns()
                    .iter()
                    .map(|c| c.name().to_string())
                    .collect(),
                Err(_) => columns,
            };
            Ok(QueryResult::Table {
                columns,
                rows,
                truncated,
            })
        }
        other => other,
    }
}

mod cheatsheet;

#[async_trait]
impl QueryDriver for MySqlDriver {
    async fn connect(&mut self) -> anyhow::Result<()> {
        // sqlx's own default here is 30s, which against an unreachable
        // host made the client look hung rather than reporting a failed
        // connect -- same fix as `tradar-connector-postgres`'s `connect()`.
        self.pool = Some(
            MySqlPoolOptions::new()
                .acquire_timeout(CONNECT_TIMEOUT)
                .connect(&self.connection_string)
                .await?,
        );
        let pool = self.pool.as_ref().expect("just connected");
        self.database = sqlx::query_scalar("SELECT CAST(DATABASE() AS CHAR)")
            .fetch_one(pool)
            .await?;
        Ok(())
    }

    fn cheatsheet(&self) -> &'static [tradar_query::CheatEntry] {
        crate::cheatsheet::ENTRIES
    }

    fn keywords(&self) -> &'static [&'static str] {
        query_driver::SQL_KEYWORDS
    }

    fn split_statements(&self, text: &str) -> Vec<query_driver::Statement> {
        query_driver::split_sql_statements(text)
    }

    fn edit_sql(&self, edit: &query_driver::RowEdit) -> Option<String> {
        Some(query_driver::build_sql_edit_with(
            edit,
            query_driver::quote_identifier_backtick,
            &self.literal_for(&edit.table),
        ))
    }

    fn insert_sql(&self, table: &str, values: &[(String, String)]) -> Option<String> {
        Some(query_driver::build_sql_insert_with(
            table,
            values,
            query_driver::quote_identifier_backtick,
            &self.literal_for(table),
        ))
    }

    /// A bare name is a table of the connected database; it is only spelled
    /// out when another database has a table of that name too.
    fn edit_source(&self, query: &str) -> Option<String> {
        let table = query_driver::single_table_source(query)?;
        let Some(database) = self.database.as_ref().filter(|_| !table.contains('.')) else {
            return Some(table);
        };
        let types = self.column_types.lock().unwrap();
        let shared = types.keys().any(|(d, t)| d != database && *t == table);
        Some(if shared {
            format!("{database}.{table}")
        } else {
            table
        })
    }

    fn column_sources(&self, query: &str, columns: &[String]) -> Option<Vec<Option<String>>> {
        Some(query_driver::joined_column_sources(query, columns))
    }

    fn crud_snippet(
        &self,
        entry: &SchemaInfo,
        op: tradar_query::CrudOp,
        columns: &[String],
    ) -> Option<String> {
        // A table of another database is only found by its full name.
        let mut entry = entry.clone();
        if let Some(schema) = entry.schema.as_deref()
            && self.database.as_deref() != Some(schema)
            && !entry.name.contains('.')
        {
            entry.name = format!("{schema}.{}", entry.name);
        }
        Some(query_driver::build_crud_snippet_with(
            &entry,
            op,
            columns,
            query_driver::quote_identifier_backtick,
        ))
    }

    async fn ping(&self) -> anyhow::Result<()> {
        let pool = self.pool.as_ref().expect("connect() must be called first");
        sqlx::query("SELECT 1").execute(pool).await?;
        Ok(())
    }

    async fn list_schema(&self) -> anyhow::Result<Vec<SchemaInfo>> {
        let pool = self.pool.as_ref().expect("connect() must be called first");
        // Every string column is `CAST(.. AS CHAR)`: on recent MySQL the
        // `information_schema` views report them as VARBINARY, which sqlx
        // refuses to decode as `String` -- found by running against a real
        // server (the schema browser and completion came back empty).
        //
        // Tables/views and their columns in one round trip, ordered so the
        // grouping below can just walk the rows -- same join shape as
        // `tradar-connector-postgres`'s `list_schema`, grouped by (schema,
        // name) since two different databases can each have their own
        // "users". Primary keys ride along for free here: unlike Postgres,
        // MySQL's `information_schema.columns` already carries
        // `column_key = 'PRI'` directly, no extra join needed.
        let rows: Vec<(String, String, String, String, String, String)> = sqlx::query_as(
            "SELECT CAST(c.table_schema AS CHAR), CAST(c.table_name AS CHAR), \
                    CAST(t.table_type AS CHAR), CAST(c.column_name AS CHAR), \
                    CAST(c.data_type AS CHAR), CAST(c.column_key AS CHAR) \
             FROM information_schema.columns c \
             JOIN information_schema.tables t \
               ON t.table_schema = c.table_schema AND t.table_name = c.table_name \
             WHERE c.table_schema NOT IN ('information_schema', 'mysql', 'performance_schema', 'sys') \
             ORDER BY c.table_schema, c.table_name, c.ordinal_position",
        )
        .fetch_all(pool)
        .await?;

        // Foreign keys, one more round trip -- unlike Postgres's
        // `information_schema`, MySQL's own `key_column_usage` already
        // carries the referenced (table, column) directly on each FK row,
        // no `table_constraints`/`constraint_column_usage` join needed:
        // `referenced_table_name IS NOT NULL` is exactly what distinguishes
        // a foreign-key entry from the primary/unique-key entries this same
        // view also lists. A table of another database keeps that database's
        // name: its bare name would find a different table, or none.
        let fk_rows: Vec<(String, String, String, String, String)> = sqlx::query_as(
            "SELECT CAST(table_schema AS CHAR), CAST(table_name AS CHAR), \
                    CAST(column_name AS CHAR), \
                    CAST(IF(referenced_table_schema <=> DATABASE(), referenced_table_name, \
                            CONCAT(referenced_table_schema, '.', referenced_table_name)) AS CHAR), \
                    CAST(referenced_column_name AS CHAR) \
             FROM information_schema.key_column_usage \
             WHERE referenced_table_name IS NOT NULL",
        )
        .fetch_all(pool)
        .await?;
        let mut foreign_keys: std::collections::HashMap<
            (String, String, String),
            query_driver::ForeignKeyRef,
        > = std::collections::HashMap::new();
        for (fk_schema, fk_table, fk_column, ref_table, ref_column) in fk_rows {
            foreign_keys.insert(
                (fk_schema, fk_table, fk_column),
                query_driver::ForeignKeyRef {
                    table: ref_table,
                    column: ref_column,
                },
            );
        }

        let mut types = ColumnTypes::new();
        for (table_schema, table, _, column, type_name, _) in &rows {
            types
                .entry((table_schema.clone(), table.clone()))
                .or_default()
                .insert(column.to_lowercase(), type_name.to_lowercase());
        }
        *self.column_types.lock().unwrap() = types;

        let mut schema: Vec<SchemaInfo> = Vec::new();
        for (table_schema, table, table_type, column, type_name, column_key) in rows {
            let same_as_last = schema.last().is_some_and(|s| {
                s.schema.as_deref() == Some(table_schema.as_str()) && s.name == table
            });
            if !same_as_last {
                schema.push(SchemaInfo {
                    schema: Some(table_schema.clone()),
                    object_kind: Some(
                        if table_type == "VIEW" {
                            "view"
                        } else {
                            "table"
                        }
                        .to_string(),
                    ),
                    ..SchemaInfo::new(table.clone())
                });
            }
            let foreign_key = foreign_keys
                .get(&(table_schema, table, column.clone()))
                .cloned();
            let entry = schema.last_mut().expect("just pushed");
            entry.columns.push(ColumnInfo {
                name: column,
                type_name,
                primary_key: column_key == "PRI",
                foreign_key,
                indexed: false,
            });
        }

        // Functions/procedures have no columns of their own -- a second,
        // unrelated round trip rather than trying to force them into the
        // tables/columns join above.
        let routines: Vec<(String, String, String)> = sqlx::query_as(
            "SELECT CAST(routine_schema AS CHAR), CAST(routine_name AS CHAR), \
                    CAST(routine_type AS CHAR) \
             FROM information_schema.routines \
             WHERE routine_schema NOT IN ('information_schema', 'mysql', 'performance_schema', 'sys') \
             ORDER BY routine_schema, routine_name",
        )
        .fetch_all(pool)
        .await?;
        for (routine_schema, name, routine_type) in routines {
            schema.push(SchemaInfo {
                schema: Some(routine_schema),
                object_kind: Some(
                    if routine_type == "PROCEDURE" {
                        "procedure"
                    } else {
                        "function"
                    }
                    .to_string(),
                ),
                ..SchemaInfo::new(name)
            });
        }

        // Only the rare same-name-in-two-schemas entry gets qualified --
        // see the function's own doc comment for why a bare name has to
        // stay bare whenever it's already unambiguous.
        query_driver::qualify_colliding_names(&mut schema);
        Ok(schema)
    }

    async fn execute(&self, query: &str) -> anyhow::Result<QueryResult> {
        if let Some(control) = query_driver::transaction_control(query) {
            return self.handle_transaction_control(control).await;
        }

        // A held transaction takes every statement until it's closed --
        // the whole point is that they share one connection and see each
        // other's uncommitted changes. Otherwise, straight to the pool,
        // same as before transactions existed.
        let mut guard = self.transaction.lock().await;
        if let Some(tx) = guard.as_mut() {
            return self.run_tracked(tx, query).await;
        }
        drop(guard);
        let pool = self.pool.as_ref().expect("connect() must be called first");
        let mut conn = pool.acquire().await?;
        self.run_tracked(&mut conn, query).await
    }

    async fn cancel_query(&self) -> anyhow::Result<()> {
        let Some((_, id)) = *self.current.lock().unwrap() else {
            return Ok(());
        };
        let pool = self.pool.as_ref().expect("connect() must be called first");
        // Not preparable, hence `raw_sql`; `id` is a number.
        sqlx::raw_sql(&format!("KILL QUERY {id}"))
            .execute(pool)
            .await?;
        Ok(())
    }

    fn in_transaction(&self) -> bool {
        self.in_transaction.load(Ordering::Relaxed)
    }
}

/// Renders one cell as text for the results grid. Same rationale as
/// `tradar-connector-postgres`'s `stringify_column`: rows come from
/// `sqlx::raw_sql`, i.e. MySQL's text protocol, where the server sends every
/// value already formatted as text -- what the `mysql` client prints. The
/// binary protocol `sqlx::query()` uses needs a typed decoder per type, and
/// an earlier version of this function listed the common ones and showed
/// `NULL` for the rest -- indistinguishable from a real null, and wrong for
/// `DECIMAL` (where money lives), `ENUM`, `SET`, `BLOB`/`BINARY`, `BIT`,
/// `YEAR` and geometry types.
///
/// Presentation over the raw text: a real SQL null is `NULL`; `BOOLEAN`
/// (`TINYINT(1)`) reads `true`/`false`; a `BIT` is its number; bytes that are not valid UTF-8
/// (a `BLOB`, a `BINARY`) show as `0x<hex>` instead of mangled text.
fn stringify_column(row: &MySqlRow, index: usize) -> String {
    let raw = row.try_get_raw(index).expect("valid column index");
    if raw.is_null() {
        return "NULL".to_string();
    }
    // `unchecked`: skip sqlx's "is this Rust type compatible with that
    // column type" gate (which is exactly what rejected DECIMAL/ENUM/SET) --
    // under the text protocol the bytes are the text, whatever the type.
    let Ok(bytes) = row.try_get_unchecked::<&[u8], _>(index) else {
        return "NULL".to_string();
    };
    if raw.type_info().name() == "BIT" && bytes.len() <= 8 {
        // Big-endian bytes even in the text protocol.
        let number = bytes.iter().fold(0u64, |n, b| (n << 8) | u64::from(*b));
        return number.to_string();
    }
    let Ok(text) = std::str::from_utf8(bytes) else {
        let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
        return format!("0x{hex}");
    };
    if raw.type_info().name() == "BOOLEAN" {
        return match text {
            "1" => "true".to_string(),
            "0" => "false".to_string(),
            _ => text.to_string(),
        };
    }
    text.to_string()
}

/// Opens a connected driver for `tradar-server`.
pub fn opener() -> Box<dyn tradar_query::DriverOpener> {
    Box::new(Opener)
}

struct Opener;

#[async_trait]
impl tradar_query::DriverOpener for Opener {
    fn id(&self) -> &'static str {
        "mysql"
    }

    fn keywords(&self) -> &'static [&'static str] {
        query_driver::SQL_KEYWORDS
    }

    async fn open(&self, target: &str) -> anyhow::Result<std::sync::Arc<dyn QueryDriver>> {
        let mut driver = MySqlDriver::new(target);
        tradar_query::with_connect_timeout(target, driver.connect()).await?;
        Ok(std::sync::Arc::new(driver))
    }
}

#[cfg(test)]
mod tests;
