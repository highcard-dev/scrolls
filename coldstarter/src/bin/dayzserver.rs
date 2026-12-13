use druid_game_coldstarters::{Reply, Result, start};

fn main() -> Result<()> {
    start("DayZ", &|_, _, _| Reply::wake())
}
