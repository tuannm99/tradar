use super::*;

#[test]
fn crud_snippet_delegates_to_the_shared_sql_builder() {
    let driver = MySqlDriver::new("mysql://user:pass@127.0.0.1:1/db");
    let entry = SchemaInfo::new("users");

    assert_eq!(
        driver.crud_snippet(&entry, tradar_query::CrudOp::Read, &[]),
        Some("SELECT * FROM \"users\" LIMIT 100;".to_string())
    );
}

#[test]
fn table_ddl_is_not_supported_at_v1() {
    // Unlike Postgres, this driver doesn't override `table_ddl`: the
    // dialect-specific DDL hasn't been built for MySQL/MariaDB yet, so it
    // falls back to the `QueryDriver` trait's own default.
    let driver = MySqlDriver::new("mysql://user:pass@127.0.0.1:1/db");

    assert_eq!(
        driver.table_ddl(&query_driver::TableDesignerOp::RenameTable {
            table: "users".to_string(),
            new_name: "accounts".to_string(),
        }),
        None
    );
}
