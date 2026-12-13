use druid_game_coldstarters::{Reply, Result, start};

fn main() -> Result<()> {
    start("Palworld", &|_, _, _| Reply::wake())
}
