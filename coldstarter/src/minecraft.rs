use crate::{Reply, Session};
use std::time::Instant;

#[path = "minecraft-legacy.rs"]
mod legacy;

#[derive(Default)]
pub enum Phase {
    #[default]
    Initial,
    Status,
}

fn varint(bytes: &[u8]) -> Result<Option<(usize, usize)>, ()> {
    let mut value = 0;
    for (index, &byte) in bytes.iter().take(5).enumerate() {
        if index == 4 && byte > 15 {
            return Err(());
        }
        value |= usize::from(byte & 0x7f) << (7 * index);
        if byte & 0x80 == 0 {
            return Ok(Some((value, index + 1)));
        }
    }
    Ok(None)
}

fn encode_varint(output: &mut Vec<u8>, mut value: usize) {
    loop {
        if value < 128 {
            output.push(value as u8);
            break;
        }
        output.push((value as u8 & 0x7f) | 0x80);
        value >>= 7;
    }
}

fn frame(output: &mut Vec<u8>, body: &[u8]) {
    encode_varint(output, body.len());
    output.extend_from_slice(body);
}

fn json_frame(output: &mut Vec<u8>, json: &str) {
    let mut body = vec![0];
    encode_varint(&mut body, json.len());
    body.extend_from_slice(json.as_bytes());
    frame(output, &body);
}

fn handshake(body: &[u8]) -> Option<u8> {
    let (_, version_len) = varint(body).ok()??;
    let (host_len, prefix_len) = varint(body.get(version_len..)?).ok()??;
    let trailing = body.get(version_len + prefix_len..)?.get(host_len..)?;
    match trailing {
        [_, _, state @ (1 | 2)] => Some(*state),
        _ => None,
    }
}

pub fn receive(port: &str, session: &mut Session, waking: Option<Instant>) -> Reply {
    if port != "MAIN" {
        return Reply::wake();
    }
    if matches!(session.phase, Phase::Initial) && session.input.first() == Some(&0xfe) {
        return match session.input.as_slice() {
            [0xfe] => Reply::default(),
            [0xfe, 1, ..] => Reply {
                data: legacy::PING.to_vec(),
                close: true,
                wake: false,
            },
            _ => Reply::close(),
        };
    }

    let mut reply = Reply::default();
    let mut consumed = 0;
    while consumed < session.input.len() {
        let input = &session.input[consumed..];
        let (size, prefix) = match varint(input) {
            Ok(Some((size, prefix))) if (1..=8192).contains(&size) => (size, prefix),
            Ok(None) => break,
            _ => return Reply::close(),
        };
        let Some(body) = input.get(prefix..prefix + size) else {
            break;
        };
        consumed += prefix + size;

        match (&session.phase, body) {
            // The legacy implementation also accepted a bare status request.
            (_, [0]) => {
                session.phase = Phase::Status;
                if waking.is_some() {
                    json_frame(
                        &mut reply.data,
                        r#"{"version":{"name":"§2▶ Starting...","protocol":-1},"description":"Starting 1s","players":{"max":0,"online":1}}"#,
                    );
                } else {
                    json_frame(
                        &mut reply.data,
                        include_str!("minecraft-status.json").trim_end(),
                    );
                }
            }
            (Phase::Status, [1, timestamp @ ..]) if timestamp.len() == 8 => {
                frame(&mut reply.data, body);
                reply.close = true;
                break;
            }
            (Phase::Initial, [0, handshake_body @ ..]) => match handshake(handshake_body) {
                Some(1) => session.phase = Phase::Status,
                Some(2) => {
                    json_frame(
                        &mut reply.data,
                        r#""Our super cool system will start now... please wait""#,
                    );
                    reply.wake = true;
                    reply.close = true;
                    break;
                }
                _ => return Reply::close(),
            },
            _ => return Reply::close(),
        }
    }
    session.input.drain(..consumed);
    reply
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn waits_for_fragmented_status_and_returns_ping() {
        let mut session = Session {
            input: vec![7, 0, 47, 1],
            ..Session::default()
        };
        assert!(receive("MAIN", &mut session, None).data.is_empty());
        session.input.extend_from_slice(&[b'x', 0, 1, 1, 1, 0]);
        let idle = receive("MAIN", &mut session, None);
        assert!(String::from_utf8_lossy(&idle.data).contains("This server is in standby."));
        assert!(!idle.wake);
        session
            .input
            .extend_from_slice(&[9, 1, 1, 2, 3, 4, 5, 6, 7, 8]);
        let pong = receive("MAIN", &mut session, None);
        assert_eq!(pong.data, [9, 1, 1, 2, 3, 4, 5, 6, 7, 8]);
        assert!(pong.close && !pong.wake);
    }

    #[test]
    fn only_a_valid_login_handshake_wakes_minecraft() {
        let mut session = Session {
            input: vec![2, 0, 2],
            ..Session::default()
        };
        assert!(!receive("MAIN", &mut session, None).wake);
        session.input = vec![7, 0, 47, 1, b'x', 0, 1, 2];
        let response = receive("MAIN", &mut session, None);
        assert!(response.wake && response.close);
        assert!(String::from_utf8_lossy(&response.data).contains("will start now"));
        assert!(receive("RCON", &mut session, None).wake);
    }
}
