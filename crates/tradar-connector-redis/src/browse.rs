use crate::command::*;

/// The five Redis types `crud_snippet` knows commands for. `parse` returns
/// `None` for the others (streams, ...), which then get no snippet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum BrowseKind {
    String,
    Hash,
    List,
    Set,
    Zset,
}

impl BrowseKind {
    pub(crate) fn parse(kind: &str) -> Option<Self> {
        Some(match kind {
            "string" => Self::String,
            "hash" => Self::Hash,
            "list" => Self::List,
            "set" => Self::Set,
            "zset" => Self::Zset,
            _ => return None,
        })
    }

    /// The command that fetches `key`'s full value for this type.
    pub(crate) fn command(self, key: &str) -> String {
        match self {
            Self::String => format!("GET {}", quote_arg(key)),
            Self::Hash => format!("HGETALL {}", quote_arg(key)),
            Self::List => format!("LRANGE {} 0 -1", quote_arg(key)),
            Self::Set => format!("SMEMBERS {}", quote_arg(key)),
            Self::Zset => format!("ZRANGE {} 0 -1 WITHSCORES", quote_arg(key)),
        }
    }
}
