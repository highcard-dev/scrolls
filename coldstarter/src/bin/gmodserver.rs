use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "Garry's Mod",
        Game {
            name: "Idle Druid Server",
            folder: "garrysmod",
            query_port: "MAIN",
            protocol: Protocol::GarrysMod,
            app_id: Some(4000),
            version: "2025.03.26",
            version_prefix: &[1],
        },
    )
}
