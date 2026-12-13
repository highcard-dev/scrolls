use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "Unturned",
        Game {
            name: "Unturned Server",
            folder: "Unturned",
            query_port: "MAIN",
            protocol: Protocol::Source,
            app_id: Some(304930),
            version: "1.0.0",
            version_prefix: &[],
        },
    )
}
