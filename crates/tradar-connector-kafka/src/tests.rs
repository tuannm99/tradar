use super::*;

#[test]
fn ephemeral_group_ids_never_repeat() {
    let a = ephemeral_group_id("tradar-tail");
    let b = ephemeral_group_id("tradar-tail");

    assert_ne!(a, b);
    assert!(a.starts_with("tradar-tail-"));
}
