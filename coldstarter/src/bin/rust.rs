use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "Rust",
        Game {
            name: "Rust",
            folder: "rust",
            query_port: "QUERY",
            protocol: Protocol::Rust,
            app_id: Some(252490),
            version: "1337",
            version_prefix: &[],
        },
    )
}
