use crate::{Reply, Result, port, start};
use std::env;
use std::time::Instant;

mod rules;

const HEADER: &[u8] = &[0xff; 4];
const CHALLENGE: &[u8] = &[0x4b, 0xa1, 0xd5, 0x22];

#[derive(Clone, Copy)]
pub enum Protocol {
    Ark,
    Source,
    GarrysMod,
    Rust,
}

impl Protocol {
    fn rules(self) -> &'static [u8] {
        match self {
            Self::Ark => rules::ARK,
            Self::Source => rules::SOURCE,
            Self::GarrysMod => rules::GMOD,
            Self::Rust => rules::RUST,
        }
    }

    fn wakes_on_other_queries(self) -> bool {
        !matches!(self, Self::Ark)
    }

    fn wakes_on_game_traffic(self) -> bool {
        matches!(self, Self::Source)
    }

    fn steam_id(self) -> [u8; 8] {
        match self {
            Self::Ark | Self::Rust => [0x01, 0xd0, 0x75, 0xc4, 0x4c, 0x76, 0x40, 0x01],
            Self::Source | Self::GarrysMod => [0x40, 0x25, 0xba, 0, 0, 0, 0x30, 0x02],
        }
    }
}

pub struct Game {
    pub name: &'static str,
    pub folder: &'static str,
    pub query_port: &'static str,
    pub protocol: Protocol,
    pub app_id: Option<u64>,
    pub version: &'static str,
    pub version_prefix: &'static [u8],
}

struct Discovery {
    game: Game,
    name: String,
    starting_name: String,
    map: String,
    keywords: String,
    app_short_id: u16,
    game_port: u16,
}

fn setting(name: &str, fallback: &str) -> String {
    env::var(format!("DRUID_COLDSTARTER_VAR_{name}")).unwrap_or_else(|_| fallback.into())
}

fn append_string(response: &mut Vec<u8>, value: &str) {
    response.extend(value.bytes().filter(|b| *b != 0));
    response.push(0);
}

impl Discovery {
    fn info(&self, waking: Option<Instant>) -> Vec<u8> {
        let mut response = Vec::new();
        response.extend_from_slice(HEADER);
        response.extend_from_slice(&[0x49, 0x11]);
        let name = if waking.is_some() {
            self.starting_name.replace("%d", "1")
        } else {
            self.name.clone()
        };
        for field in [&name, &self.map, self.game.folder, self.game.name] {
            append_string(&mut response, field);
        }
        response.extend(self.app_short_id.to_le_bytes());
        response.extend_from_slice(&[0, 0, 0, b'd', b'l', 0]);
        response.extend_from_slice(self.game.version_prefix);
        append_string(&mut response, self.game.version);
        response.push(if self.game.app_id.is_some() {
            0xb1
        } else {
            0xb0
        });
        response.extend(self.game_port.to_le_bytes());
        response.extend(self.game.protocol.steam_id());
        append_string(&mut response, &self.keywords);
        if let Some(id) = self.game.app_id {
            response.extend(id.to_le_bytes());
        }
        response
    }

    fn receive(&self, port: &str, packet: &[u8], waking: Option<Instant>) -> Reply {
        if packet.is_empty() {
            return Reply::default();
        }
        if port != self.game.query_port {
            return Reply::wake();
        }
        let Some(query) = packet.strip_prefix(HEADER) else {
            // Certain games use the query port for their native join packets too.
            return if self.game.protocol.wakes_on_game_traffic() {
                Reply::wake()
            } else {
                Reply::default()
            };
        };
        match query {
            [0x54, body @ ..] if body == b"Source Engine Query\0" || body.is_empty() => {
                Reply::send(self.info(waking))
            }
            [0x54, body @ ..]
                if body.starts_with(b"Source Engine Query\0")
                    && body.len() == b"Source Engine Query\0".len() + 4 =>
            {
                Reply::send(self.info(waking))
            }
            [kind @ (0x55 | 0x56), token @ ..] => match token {
                [0xff, 0xff, 0xff, 0xff] | [0, 0, 0, 0] => {
                    let mut response = HEADER.to_vec();
                    response.push(0x41);
                    response.extend_from_slice(CHALLENGE);
                    Reply::send(response)
                }
                token if token == CHALLENGE && *kind == 0x55 => {
                    Reply::send([0xff, 0xff, 0xff, 0xff, 0x44, 0].to_vec())
                }
                token if token == CHALLENGE => Reply::send(self.game.protocol.rules().to_vec()),
                _ => Reply::default(),
            },
            [] | [0x54, ..] => Reply::default(),
            _ if self.game.protocol.wakes_on_other_queries() => Reply::wake(),
            _ => Reply::default(),
        }
    }
}

pub fn serve(label: &str, game: Game) -> Result<()> {
    let game_port = port("MAIN")?;
    let tags = format!(
        ",OWNINGID:90202064633057281,OWNINGNAME:90202064633057281,NUMOPENPUBCONN:50,P2PADDR:90202064633057281,P2PPORT:{game_port},LEGACY_i:0"
    );
    let discovery = Discovery {
        name: setting(
            "SERVER_LIST_NAME",
            "Coldstarter is cool (server is idle, join to start)",
        ),
        starting_name: setting(
            "SERVER_LIST_NAME_STARTING",
            "Druid Gameserver (starting) - %ds",
        ),
        map: setting("MAP_NAME", "server idle"),
        keywords: setting("GAME_KEYWORDS", &tags),
        app_short_id: setting("GAME_STEAM_ID", "0").parse()?,
        game_port,
        game,
    };
    start(label, &move |name, session, waking| {
        let reply = discovery.receive(name, &session.input, waking);
        session.input.clear();
        reply
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replays_steam_discovery_on_every_protocol() {
        for protocol in [
            Protocol::Ark,
            Protocol::Source,
            Protocol::GarrysMod,
            Protocol::Rust,
        ] {
            let discovery = Discovery {
                game: Game {
                    name: "Game",
                    folder: "folder",
                    query_port: "QUERY",
                    protocol,
                    app_id: Some(730),
                    version: "1.0",
                    version_prefix: &[],
                },
                name: "idle".into(),
                starting_name: "starting".into(),
                map: "map".into(),
                keywords: "tags".into(),
                app_short_id: 0,
                game_port: 27015,
            };
            let receive = |packet: &[u8]| discovery.receive("QUERY", packet, None);
            let status = receive(b"\xff\xff\xff\xffTSource Engine Query\0");
            assert!(
                status
                    .data
                    .starts_with(b"\xff\xff\xff\xffI\x11idle\0map\0folder\0Game\0")
            );
            assert!(!status.wake);
            let malformed = receive(b"\xff\xff\xff\xffTinvalid");
            assert!(malformed.data.is_empty() && !malformed.wake);
            let challenge = receive(b"\xff\xff\xff\xffU\xff\xff\xff\xff");
            assert_eq!(challenge.data, b"\xff\xff\xff\xffAK\xa1\xd5\x22");
            let players = receive(b"\xff\xff\xff\xffUK\xa1\xd5\x22");
            assert_eq!(players.data, b"\xff\xff\xff\xffD\0");
            let rules = receive(b"\xff\xff\xff\xffVK\xa1\xd5\x22");
            assert!(rules.data.starts_with(b"\xff\xff\xff\xffE"));
            assert!(!rules.wake);
            assert!(discovery.receive("RCON", b"join", None).wake);
        }
    }
}
