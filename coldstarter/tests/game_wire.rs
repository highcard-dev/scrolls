use std::io::{BufRead, BufReader};
use std::net::{TcpListener, UdpSocket};
use std::process::{Child, ChildStderr, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

struct Guest(Child, BufReader<ChildStderr>);

impl Drop for Guest {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn launch(path: &str, ports: &[(&str, u16, &str)]) -> Guest {
    let mut command = Command::new(path);
    let list = ports.iter().map(|(name, _, _)| *name).collect::<Vec<_>>();
    command
        .stderr(Stdio::piped())
        .env("DRUID_COLDSTARTER_PORTS", list.join(","))
        .env("DRUID_COLDSTARTER_VAR_SERVER_LIST_NAME", "test standby");
    for (name, port, protocol) in ports {
        command
            .env(format!("DRUID_PORT_{name}"), port.to_string())
            .env(format!("DRUID_PORT_{name}_PROTOCOL"), protocol);
    }
    let mut process = command.spawn().expect("game coldstarter starts");
    let stderr = BufReader::new(process.stderr.take().unwrap());
    let mut guest = Guest(process, stderr);
    let mut ready = String::new();
    guest.1.read_line(&mut ready).unwrap();
    assert!(ready.contains("waiting for wake traffic"), "{ready}");
    guest
}

fn assert_wake(guest: &mut Guest) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline {
        if let Some(status) = guest.0.try_wait().unwrap() {
            assert!(status.success(), "guest failed: {status}");
            return;
        }
        thread::sleep(Duration::from_millis(20));
    }
    panic!("game guest did not exit after wake");
}

fn udp_port() -> u16 {
    UdpSocket::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port()
}

#[test]
fn steam_game_images_discover_and_wake_on_their_own_ports() {
    let games = [
        (
            env!("CARGO_BIN_EXE_arkserver"),
            "QUERY",
            "ARK: Survival Evolved",
        ),
        (env!("CARGO_BIN_EXE_cs2server"), "MAIN", "CS2: Druid Server"),
        (
            env!("CARGO_BIN_EXE_csgoserver"),
            "MAIN",
            "Counter-Strike: Global Offensive",
        ),
        (
            env!("CARGO_BIN_EXE_gmodserver"),
            "MAIN",
            "Idle Druid Server",
        ),
        (env!("CARGO_BIN_EXE_pzserver"), "MAIN", "Project Zomboid"),
        (env!("CARGO_BIN_EXE_rust"), "QUERY", "Rust"),
        (env!("CARGO_BIN_EXE_sdtdserver"), "MAIN", "7 Days To Die"),
        (env!("CARGO_BIN_EXE_untserver"), "MAIN", "Unturned Server"),
    ];
    let mut guests = Vec::new();
    for (path, query_name, expected) in games {
        let main = udp_port();
        let query = if query_name == "MAIN" {
            main
        } else {
            udp_port()
        };
        let wake = udp_port();
        let mut ports = vec![("MAIN", main, "udp"), ("RCON", wake, "udp")];
        if query_name != "MAIN" {
            ports.push(("QUERY", query, "udp"));
        }
        let mut guest = launch(path, &ports);
        let client = UdpSocket::bind("127.0.0.1:0").unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(2)))
            .unwrap();
        let mut response = [0; 1024];
        client
            .send_to(
                b"\xff\xff\xff\xffTSource Engine Query\0",
                ("127.0.0.1", query),
            )
            .unwrap();
        let count = client.recv(&mut response).unwrap();
        assert!(response[..count].starts_with(b"\xff\xff\xff\xffI\x11test standby\0"));
        assert!(
            String::from_utf8_lossy(&response[..count]).contains(expected),
            "{expected}"
        );
        assert!(guest.0.try_wait().unwrap().is_none());
        client.send_to(b"join", ("127.0.0.1", wake)).unwrap();
        guests.push(guest);
    }
    for guest in &mut guests {
        assert_wake(guest);
    }
}

#[test]
fn generic_games_wake_on_traffic() {
    let mut guests = Vec::new();
    for path in [
        env!("CARGO_BIN_EXE_dayzserver"),
        env!("CARGO_BIN_EXE_pwserver"),
    ] {
        let port = udp_port();
        let guest = launch(path, &[("MAIN", port, "udp")]);
        let client = UdpSocket::bind("127.0.0.1:0").unwrap();
        client.send_to(b"join", ("127.0.0.1", port)).unwrap();
        guests.push(guest);
    }
    for guest in &mut guests {
        assert_wake(guest);
    }
}

#[test]
fn minecraft_stays_idle_for_status_and_exits_for_login() {
    use std::io::{Read, Write};
    use std::net::TcpStream;

    let port = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let mut guest = launch(env!("CARGO_BIN_EXE_minecraft"), &[("MAIN", port, "tcp")]);
    let mut status = TcpStream::connect(("127.0.0.1", port)).unwrap();
    status
        .set_read_timeout(Some(Duration::from_secs(2)))
        .unwrap();
    status
        .write_all(b"\x07\0\x2f\x01x\0\x01\x01\x01\0")
        .unwrap();
    let mut response = [0; 8192];
    let count = status.read(&mut response).unwrap();
    assert!(String::from_utf8_lossy(&response[..count]).contains("This server is in standby."));
    assert!(guest.0.try_wait().unwrap().is_none());

    let mut login = TcpStream::connect(("127.0.0.1", port)).unwrap();
    login.write_all(b"\x07\0\x2f\x01x\0\x01\x02").unwrap();
    assert_wake(&mut guest);
}
