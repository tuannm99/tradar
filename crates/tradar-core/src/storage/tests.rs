use super::*;

#[test]
fn loading_from_a_missing_file_returns_no_connections() {
    let dir = tempfile::tempdir().unwrap();
    let store = ConnectionStore::at(dir.path().join("connections.toml"));

    let connections = store.load().unwrap();

    assert!(connections.is_empty());
}

#[test]
fn default_connections_path_ends_with_connections_toml() {
    let path = default_connections_path().unwrap();

    assert_eq!(path.file_name().unwrap(), "connections.toml");
}

#[test]
fn saving_then_loading_round_trips_a_connection() {
    let dir = tempfile::tempdir().unwrap();
    let store = ConnectionStore::at(dir.path().join("connections.toml"));
    let connection = SavedConnection {
        name: "local".to_string(),
        driver: "sqlite".to_string(),
        target: "test.db".to_string(),
    };

    store.save(std::slice::from_ref(&connection)).unwrap();
    let loaded = store.load().unwrap();

    assert_eq!(loaded, vec![connection]);
}
