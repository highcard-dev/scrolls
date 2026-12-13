use druid_game_coldstarters::Result;
use druid_game_coldstarters::steam::{Game, Protocol, serve};

fn main() -> Result<()> {
    serve(
        "ARK",
        Game {
            name: "ARK: Survival Evolved",
            folder: "ark_survival_evolved",
            query_port: "QUERY",
            protocol: Protocol::Ark,
            app_id: Some(346110),
            version: "1.0.0.0",
            version_prefix: &[],
        },
    )
}
