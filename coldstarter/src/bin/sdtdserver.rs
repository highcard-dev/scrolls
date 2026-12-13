use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "7 Days to Die",
        Game {
            name: "7 Days To Die",
            folder: "7DTD",
            query_port: "MAIN",
            protocol: Protocol::Source,
            app_id: Some(251570),
            version: "1.0.0",
            version_prefix: &[],
        },
    )
}
