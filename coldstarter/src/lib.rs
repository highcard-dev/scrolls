use std::collections::BTreeSet;
use std::env;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream, UdpSocket};
use std::time::{Duration, Instant};

pub mod minecraft;
pub mod steam;

const WAKE_DELAY: Duration = Duration::from_secs(1);
const CONNECTION_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_PACKET: usize = 65535;

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Default)]
pub struct Reply {
    pub data: Vec<u8>,
    pub close: bool,
    pub wake: bool,
}

impl Reply {
    pub fn send(data: Vec<u8>) -> Self {
        Self {
            data,
            ..Self::default()
        }
    }

    pub fn wake() -> Self {
        Self {
            wake: true,
            close: true,
            ..Self::default()
        }
    }

    pub fn close() -> Self {
        Self {
            close: true,
            ..Self::default()
        }
    }
}

#[derive(Default)]
pub struct Session {
    pub input: Vec<u8>,
    pub phase: minecraft::Phase,
}

pub type Handler = dyn Fn(&str, &mut Session, Option<Instant>) -> Reply;

struct Connection {
    stream: TcpStream,
    last_activity: Instant,
    session: Session,
    pending: Vec<u8>,
    sent: usize,
    close: bool,
}

impl Connection {
    fn new(stream: TcpStream) -> io::Result<Self> {
        stream.set_nonblocking(true)?;
        Ok(Self {
            stream,
            last_activity: Instant::now(),
            session: Session::default(),
            pending: Vec::new(),
            sent: 0,
            close: false,
        })
    }

    fn poll(
        &mut self,
        port: &str,
        handler: &Handler,
        buffer: &mut [u8],
        waking: Option<Instant>,
    ) -> io::Result<(bool, bool)> {
        if self.last_activity.elapsed() >= CONNECTION_TIMEOUT {
            return Ok((false, false));
        }
        let mut wake = false;
        if self.pending.is_empty() && !self.close {
            match self.stream.read(buffer) {
                Ok(0) => return Ok((false, false)),
                Ok(size) => {
                    self.last_activity = Instant::now();
                    if self.session.input.len() + size > MAX_PACKET {
                        return Ok((false, false));
                    }
                    self.session.input.extend_from_slice(&buffer[..size]);
                    let reply = handler(port, &mut self.session, waking);
                    wake = reply.wake;
                    self.close = reply.close;
                    self.pending = reply.data;
                }
                Err(err) if err.kind() == io::ErrorKind::WouldBlock => return Ok((true, false)),
                Err(err) => return Err(err),
            }
        }
        if self.sent < self.pending.len() {
            match self.stream.write(&self.pending[self.sent..]) {
                Ok(0) => return Ok((false, wake)),
                Ok(size) => self.sent += size,
                Err(err) if err.kind() == io::ErrorKind::WouldBlock => {}
                Err(_) => return Ok((false, wake)),
            }
        }
        if self.sent == self.pending.len() {
            self.pending.clear();
            self.sent = 0;
            return Ok((!self.close, wake));
        }
        Ok((true, wake))
    }
}

enum Socket {
    Tcp(TcpListener, Vec<Connection>),
    Udp(UdpSocket),
}

struct Listener {
    name: String,
    socket: Socket,
}

impl Listener {
    fn poll(
        &mut self,
        handler: &Handler,
        buffer: &mut [u8],
        waking: Option<Instant>,
    ) -> io::Result<(bool, bool)> {
        let mut wake = false;
        let mut active = false;
        match &mut self.socket {
            Socket::Tcp(listener, clients) => {
                match listener.accept() {
                    Ok((stream, _)) if clients.len() < 128 => {
                        clients.push(Connection::new(stream)?)
                    }
                    Ok(_) => {}
                    Err(err) if err.kind() == io::ErrorKind::WouldBlock => {}
                    Err(err) => return Err(err),
                }
                active = !clients.is_empty();
                clients.retain_mut(|client| {
                    match client.poll(&self.name, handler, buffer, waking) {
                        Ok((keep, requested)) => {
                            wake |= requested;
                            keep
                        }
                        Err(_) => false,
                    }
                });
            }
            Socket::Udp(socket) => {
                for _ in 0..16 {
                    match socket.recv_from(buffer) {
                        Ok((0, _)) => continue,
                        Ok((size, peer)) => {
                            active = true;
                            let mut session = Session {
                                input: buffer[..size].to_vec(),
                                ..Session::default()
                            };
                            let reply = handler(&self.name, &mut session, waking);
                            wake |= reply.wake;
                            if !reply.data.is_empty() {
                                let _ = socket.send_to(&reply.data, peer);
                            }
                        }
                        Err(err) if err.kind() == io::ErrorKind::WouldBlock => break,
                        Err(err) => return Err(err),
                    }
                }
            }
        }
        Ok((wake, active))
    }
}

pub fn port(name: &str) -> Result<u16> {
    let key = format!("DRUID_PORT_{name}");
    let port = env::var(&key)
        .map_err(|_| format!("{key} is required"))?
        .parse::<u16>()?;
    if port == 0 {
        return Err(format!("{key} must specify a listening port").into());
    }
    Ok(port)
}

fn listeners() -> Result<Vec<Listener>> {
    let names = env::var("DRUID_COLDSTARTER_PORTS")?;
    let mut listeners = Vec::new();
    let mut bound = BTreeSet::new();
    for name in names.split(',') {
        if name.is_empty()
            || !name
                .bytes()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == b'_')
        {
            return Err(format!("invalid coldstarter port name {name:?}").into());
        }
        let address = SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, port(name)?);
        let protocol = env::var(format!("DRUID_PORT_{name}_PROTOCOL")).unwrap_or_default();
        let udp = match protocol.as_str() {
            "udp" => true,
            "tcp" | "http" | "https" | "" => false,
            other => return Err(format!("unsupported coldstarter protocol: {other}").into()),
        };
        if !bound.insert((address, udp)) {
            return Err(format!("duplicate coldstarter socket {address} ({protocol})").into());
        }
        let socket = if udp {
            let socket = UdpSocket::bind(address)?;
            socket.set_nonblocking(true)?;
            Socket::Udp(socket)
        } else {
            let listener = TcpListener::bind(address)?;
            listener.set_nonblocking(true)?;
            Socket::Tcp(listener, Vec::new())
        };
        listeners.push(Listener {
            name: name.into(),
            socket,
        });
    }
    Ok(listeners)
}

pub fn start(game: &str, handler: &Handler) -> Result<()> {
    let mut listeners = listeners()?;
    let mut buffer = vec![0; MAX_PACKET];
    let mut waking = None;
    eprintln!("{game} coldstarter ready; waiting for wake traffic");
    loop {
        let mut active = false;
        for listener in &mut listeners {
            let (wake, busy) = listener.poll(handler, &mut buffer, waking)?;
            active |= busy;
            if wake && waking.is_none() {
                waking = Some(Instant::now());
                eprintln!("{game} coldstarter wake requested");
            }
        }
        if waking.is_some_and(|started| started.elapsed() >= WAKE_DELAY) {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(if active { 10 } else { 50 }));
    }
}
