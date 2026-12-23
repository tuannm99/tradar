use super::*;

#[test]
fn a_url_with_credentials_and_no_path_defaults_to_the_default_vhost() {
    let target = parse_target("http://user:password@localhost:15672").unwrap();

    assert_eq!(target.base_url, "http://localhost:15672");
    assert_eq!(
        target.auth,
        Some(("user".to_string(), "password".to_string()))
    );
    assert_eq!(target.vhost, "%2f");
}

#[test]
fn a_percent_encoded_user_and_password_are_decoded_for_basic_auth() {
    let target = parse_target("http://me%40corp:p%40ss%3Aw%2Frd@localhost:15672/%2f").unwrap();

    assert_eq!(
        target.auth,
        Some(("me@corp".to_string(), "p@ss:w/rd".to_string()))
    );
    // The vhost keeps its encoding: it is spliced into a URL path as is.
    assert_eq!(target.vhost, "%2f");
}

#[test]
fn a_url_with_an_explicit_encoded_default_vhost_is_passed_through() {
    let target = parse_target("http://user:password@localhost:15672/%2f").unwrap();

    assert_eq!(target.vhost, "%2f");
}

#[test]
fn a_url_with_a_custom_vhost_keeps_it() {
    let target = parse_target("http://user:password@localhost:15672/staging").unwrap();

    assert_eq!(target.vhost, "staging");
}

#[test]
fn a_url_without_credentials_has_no_auth() {
    let target = parse_target("http://localhost:15672").unwrap();

    assert_eq!(target.auth, None);
}

#[test]
fn an_unparseable_target_is_a_clear_error_not_a_panic() {
    let error = parse_target("not a url").unwrap_err();

    assert!(error.to_string().contains("not a url"), "{error}");
}

#[test]
fn queue_info_parses_the_fields_the_screen_actually_shows() {
    let json = r#"{"name": "orders", "messages_ready": 3, "messages_unacknowledged": 1, "consumers": 2, "extra_field_ignored": true}"#;

    let queue: QueueInfo = serde_json::from_str(json).unwrap();

    assert_eq!(queue.name, "orders");
    assert_eq!(queue.messages_ready, 3);
    assert_eq!(queue.messages_unacknowledged, 1);
    assert_eq!(queue.consumers, 2);
}

#[test]
fn exchange_info_maps_the_reserved_type_field_name() {
    let json = r#"{"name": "orders.topic", "type": "topic"}"#;

    let exchange: ExchangeInfo = serde_json::from_str(json).unwrap();

    assert_eq!(exchange.name, "orders.topic");
    assert_eq!(exchange.kind, "topic");
}
