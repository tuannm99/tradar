use super::*;

#[test]
fn crud_snippet_delegates_to_the_shared_sql_builder() {
    let driver = MySqlDriver::new("mysql://user:pass@127.0.0.1:1/db");
    let entry = SchemaInfo::new("users");

    assert_eq!(
        driver.crud_snippet(&entry, tradar_query::CrudOp::Read, &[]),
        Some("SELECT * FROM `users` LIMIT 100;".to_string())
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

#[test]
fn a_value_is_written_the_way_its_column_reads_it() {
    for (data_type, value, want) in [
        ("varchar", "it's c:\\new", "'it''s c:\\\\new'"),
        ("int", "42", "'42'"),
        ("varchar", "NULL", "NULL"),
        ("tinyint", "true", "true"),
        ("varchar", "true", "'true'"),
        ("binary", "0xff00", "0xff00"),
        ("varchar", "0xff00", "'0xff00'"),
        ("blob", "0xnope", "'0xnope'"),
        ("bit", "5", "5"),
    ] {
        assert_eq!(literal(Some(data_type), value), want, "{data_type} {value}");
    }
}

#[test]
fn row_edits_use_backticks() {
    let driver = MySqlDriver::new("mysql://user:pass@127.0.0.1:1/db");
    let edit = query_driver::RowEdit {
        table: "shop.Order Items".to_string(),
        key: vec![("id".to_string(), "1".to_string())],
        change: query_driver::RowChange::SetValue {
            column: "a`b".to_string(),
            value: "x".to_string(),
        },
    };
    assert_eq!(
        driver.edit_sql(&edit).as_deref(),
        Some("UPDATE `shop`.`Order Items` SET `a``b` = 'x' WHERE `id` = '1'")
    );
    assert_eq!(
        driver
            .insert_sql("users", &[("name".to_string(), "ann".to_string())])
            .as_deref(),
        Some("INSERT INTO `users` (`name`) VALUES ('ann')")
    );
}
