use druid_game_coldstarters::{Result, minecraft, start};

fn main() -> Result<()> {
    start("Minecraft", &minecraft::receive)
}
