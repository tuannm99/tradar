use super::*;

#[test]
fn a_plain_select_reports_the_table_it_reads() {
    assert_eq!(
        single_table_source("SELECT * FROM users"),
        Some("users".to_string())
    );
    assert_eq!(
        single_table_source("select id, name from public.users where id = 1 order by id"),
        Some("public.users".to_string())
    );
    assert_eq!(
        single_table_source("SELECT * FROM users u WHERE u.id = 1"),
        Some("users".to_string()),
        "an alias doesn't change which table the rows came from"
    );
    assert_eq!(
        single_table_source("-- yesterday's numbers\nSELECT * FROM users"),
        Some("users".to_string())
    );
}

#[test]
fn a_result_that_is_not_one_table_has_no_editable_source() {
    for sql in [
        "SELECT * FROM users JOIN orders ON orders.user_id = users.id",
        "SELECT * FROM users, orders",
        "SELECT * FROM users UNION SELECT * FROM admins",
        "SELECT count(*) FROM users GROUP BY country",
        "SELECT DISTINCT country FROM users",
        "SELECT * FROM (SELECT * FROM users) t",
        "SELECT * FROM users WHERE id IN (SELECT user_id FROM orders)",
        "INSERT INTO users VALUES (1)",
        "UPDATE users SET name = 'x'",
        "SELECT 1",
    ] {
        assert_eq!(
            single_table_source(sql),
            None,
            "must not be editable: {sql}"
        );
    }
}

#[test]
fn a_keyword_inside_parentheses_does_not_disqualify_the_source() {
    assert_eq!(
        single_table_source("SELECT coalesce(name, 'x') FROM users WHERE id = 1"),
        Some("users".to_string())
    );
}

#[test]
fn joined_column_sources_resolves_explicitly_qualified_columns() {
    let columns = ["id".to_string(), "total".to_string(), "name".to_string()];
    assert_eq!(
        joined_column_sources(
            "SELECT o.id, o.total, u.name FROM orders o JOIN users u ON u.id = o.user_id",
            &columns,
        ),
        vec![
            Some("orders".to_string()),
            Some("orders".to_string()),
            Some("users".to_string()),
        ]
    );
}

#[test]
fn joined_column_sources_leaves_unqualified_or_computed_columns_unresolved() {
    let columns = ["id".to_string(), "cnt".to_string()];
    assert_eq!(
        joined_column_sources(
            "SELECT id, count(*) AS cnt FROM orders o JOIN users u ON u.id = o.user_id",
            &columns,
        ),
        vec![None, None],
        "a bare name is ambiguous across joined tables without the schema, \
         and an expression has no one table to point at"
    );
}

#[test]
fn joined_column_sources_does_not_mistake_count_star_for_a_select_star() {
    let columns = ["id".to_string(), "cnt".to_string()];
    assert_eq!(
        joined_column_sources(
            "SELECT o.id, count(*) AS cnt FROM orders o JOIN users u ON u.id = o.user_id",
            &columns,
        ),
        vec![Some("orders".to_string()), None],
        "the `*` is count's argument, not a select-list star expansion"
    );
}

#[test]
fn joined_column_sources_bails_entirely_on_a_star() {
    let columns = ["id".to_string(), "name".to_string()];
    assert_eq!(
        joined_column_sources(
            "SELECT o.*, u.name FROM orders o JOIN users u ON u.id = o.user_id",
            &columns,
        ),
        vec![None, None],
        "`*` expands to a number of columns this can't predict from the query text"
    );
}

#[test]
fn joined_column_sources_is_empty_for_a_single_table_query() {
    let columns = ["id".to_string()];
    assert_eq!(
        joined_column_sources("SELECT id FROM users", &columns),
        vec![None],
        "not wrong, just not this function's job -- single_table_source answers this"
    );
}

#[test]
fn joined_column_sources_gives_up_on_a_subquery_or_union() {
    let columns = ["id".to_string()];
    for sql in [
        "SELECT o.id FROM orders o WHERE o.id IN (SELECT user_id FROM users)",
        "SELECT o.id FROM orders o UNION SELECT u.id FROM users u",
    ] {
        assert_eq!(joined_column_sources(sql, &columns), vec![None], "{sql}");
    }
}

#[test]
fn a_quoted_name_is_read_without_its_quotes() {
    for (sql, table) in [
        ("SELECT * FROM \"Order Items\" LIMIT 100", "Order Items"),
        ("SELECT * FROM \"public\".\"users\" u", "public.users"),
        (
            "SELECT * FROM public.\"Users\" WHERE id = 1",
            "public.Users",
        ),
        ("SELECT * FROM \"public\".users", "public.users"),
        ("SELECT * FROM `shop`.`orders` LIMIT 10", "shop.orders"),
        ("SELECT * FROM \"a\"\"b\"", "a\"b"),
    ] {
        assert_eq!(single_table_source(sql).as_deref(), Some(table), "{sql}");
    }
    for sql in [
        "SELECT * FROM \"a.b\"", // a dot in the name reads as schema.table
        "SELECT * FROM \"users\", \"orders\"",
        "SELECT * FROM 'users'",
        "SELECT * FROM generate_series(1, 3)",
        "SELECT * FROM public.",
    ] {
        assert_eq!(single_table_source(sql), None, "{sql}");
    }
}

#[test]
fn only_unquoted_parts_fold_to_lower_case() {
    assert_eq!(
        single_table_source_folded("SELECT * FROM Public.\"Users\"").as_deref(),
        Some("public.Users")
    );
    assert_eq!(
        single_table_source("SELECT * FROM Users").as_deref(),
        Some("Users")
    );
}

#[test]
fn a_renamed_column_has_no_editable_source() {
    for sql in [
        "SELECT person_id AS id FROM orders",
        "SELECT person_id id, total FROM orders",
        "SELECT id, max(x) \"id\" FROM orders",
        "SELECT 1 id FROM orders",
    ] {
        assert_eq!(single_table_source(sql), None, "{sql}");
    }
    for sql in [
        "SELECT o.id, o.\"Total\", \"o\".\"x\" FROM orders o",
        "SELECT id, payload::text, a + b, cast(c AS text) FROM orders",
        "SELECT *, count(*) FROM orders",
    ] {
        assert_eq!(single_table_source(sql).as_deref(), Some("orders"), "{sql}");
    }
}
