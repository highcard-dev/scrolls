use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "Project Zomboid",
        Game {
            name: "Project Zomboid",
            folder: "zomboid",
            query_port: "MAIN",
            protocol: Protocol::Source,
            app_id: Some(108600),
            version: "1.0.0",
            version_prefix: &[],
        },
    )
}
