use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "Counter-Strike: Global Offensive",
        Game {
            name: "Counter-Strike: Global Offensive",
            folder: "csgo",
            query_port: "MAIN",
            protocol: Protocol::Source,
            app_id: Some(730),
            version: "1.0.0",
            version_prefix: &[],
        },
    )
}
