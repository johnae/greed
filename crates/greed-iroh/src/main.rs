//! `greed-iroh serve ADDRESS RELAY...`: lets paired phones and browsers reach
//! the page Greed serves at `ADDRESS` from anywhere, over iroh. The web
//! plugin runs it.
//!
//! It passes each connection on to the page's own `WebSocket` and decides
//! nothing: who may sign in is the plugin's to say, as for any connection.
//! The machine is found by its public key and a relay it's at, both of which
//! devices keep; neither is published anywhere. It's at every relay given, all
//! the time, so a device that can't reach one finds it at the next.
//!
//! The machine's secret key comes as the first line of its input, and it
//! runs until its input ends. It prints `{"machine":KEY}` first, then
//! `{"relay":RELAY,"online":BOOL}` as it reaches or loses each relay.

mod pack;
mod room;

use std::time::Duration;

use futures_util::future::join_all;
use futures_util::{SinkExt, StreamExt};
use greed_iroh::PROTOCOL;
use iroh::endpoint::{
    Builder, Connection, QuicTransportConfig, RelayMode, RelayStatus, SendStream, presets,
};
use iroh::{Endpoint, RelayUrl, SecretKey, Watcher};
use pack::Packer;
use room::{Place, Room};
use serde_json::json;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader, Lines, Stdin};
use tokio_tungstenite::tungstenite::Message;

type Error = Box<dyn std::error::Error + Send + Sync>;

const USAGE: &str = "usage: greed-iroh serve ADDRESS RELAY...\n\
Greed runs this itself; the machine's key is the first line of its input.";

/// The longest message taken from a device, as the page's server has it.
const MESSAGE_LIMIT: u64 = 1 << 20;

/// How much of what a device sends may wait to be read.
const RECEIVE_WINDOW: u32 = 2 << 20;

/// How long a device may take to say its first message, to take a piece of
/// what it's sent, and to take the last.
const PATIENCE: Duration = Duration::from_secs(if cfg!(test) { 2 } else { 10 });

/// What a device has to take within [`PATIENCE`], in bytes: little, so a
/// slow phone has time for a long message.
const PIECE: usize = 16 << 10;

#[tokio::main(flavor = "current_thread")]
async fn main() {
    if let Err(err) = run().await {
        eprintln!("greed-iroh: {err}");
        std::process::exit(1);
    }
}

async fn run() -> Result<(), Error> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [command, address, relays @ ..] = args.as_slice() else {
        return Err(USAGE.into());
    };
    if command != "serve" || relays.is_empty() {
        return Err(USAGE.into());
    }
    let urls = relays
        .iter()
        .map(|relay| {
            relay
                .parse()
                .map_err(|err| format!("{relay} isn't a relay's address: {err}"))
        })
        .collect::<Result<Vec<RelayUrl>, _>>()?;
    let mut input = BufReader::new(tokio::io::stdin()).lines();
    let key = input.next_line().await?.unwrap_or_default();
    let key = secret_key(&key).ok_or("the first line of input isn't a key")?;

    println!("{}", json!({ "machine": key.public().to_string() }));
    // iroh stays at the fastest relay it knows and leaves the others, so
    // there's an endpoint for each.
    let room = Room::default();
    let mut endpoints = Vec::new();
    for (relay, url) in relays.iter().zip(urls) {
        let endpoint = builder(key.clone(), url).bind().await?;
        tokio::spawn(say_online(endpoint.clone(), relay.clone()));
        tokio::spawn(accept(endpoint.clone(), address.clone(), room.clone()));
        endpoints.push(endpoint);
    }
    ended(input).await;
    // Tells the devices, so they look for the machine again at once.
    join_all(endpoints.iter().map(Endpoint::close)).await;
    Ok(())
}

/// Says when `endpoint` reaches its `relay`, and when it loses it.
async fn say_online(endpoint: Endpoint, relay: String) {
    let mut statuses = endpoint.home_relay_status().stream();
    let mut online = false;
    while let Some(status) = statuses.next().await {
        let now = status.iter().any(RelayStatus::is_connected);
        if now != online {
            online = now;
            println!("{}", json!({ "relay": relay, "online": online }));
        }
    }
}

/// Until the program that started this one closes its input, or is gone.
async fn ended(mut input: Lines<BufReader<Stdin>>) {
    while let Ok(Some(_)) = input.next_line().await {}
}

/// The machine's endpoint at `relay`. It's reached through the relay only,
/// as browsers can't connect any other way, so it opens no port.
fn builder(key: SecretKey, relay: RelayUrl) -> Builder {
    // A device opens one stream, and that's all it may use.
    let transport = QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(1u8.into())
        .max_concurrent_uni_streams(0u8.into())
        .datagram_receive_buffer_size(None)
        .receive_window(RECEIVE_WINDOW.into())
        .build();
    Endpoint::builder(presets::Minimal)
        .transport_config(transport)
        .secret_key(key)
        .relay_mode(RelayMode::custom([relay]))
        .clear_ip_transports()
        .alpns(vec![PROTOCOL.to_vec()])
}

/// The key `hex` writes out, 64 digits.
fn secret_key(hex: &str) -> Option<SecretKey> {
    if hex.len() != 64 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut key = [0; 32];
    for (byte, at) in key.iter_mut().zip((0..64).step_by(2)) {
        *byte = u8::from_str_radix(&hex[at..at + 2], 16).ok()?;
    }
    Some(SecretKey::from_bytes(&key))
}

/// Takes connections for the page at `address` until the endpoint closes, as
/// many as there's `room` for.
async fn accept(endpoint: Endpoint, address: String, room: Room) {
    while let Some(incoming) = endpoint.accept().await {
        let address = address.clone();
        room.spawn(async move |mut place| {
            // One that fails ends for the device as any closed connection.
            if let Ok(Ok(connection)) = tokio::time::timeout(PATIENCE, incoming).await {
                let _ = pass(&connection, &address, &mut place).await;
            }
        });
    }
}

/// Passes messages between `connection` and the page's server at `address`
/// until either ends. The device takes its `place` once the page lets it in.
async fn pass(connection: &Connection, address: &str, place: &mut Place) -> Result<(), Error> {
    let (mut out, input) = tokio::time::timeout(PATIENCE, connection.accept_bi()).await??;
    let (socket, _) = tokio_tungstenite::connect_async(format!("ws://{address}/ws")).await?;
    let (mut to_page, mut from_page) = socket.split();
    let up = async {
        let mut input = BufReader::new(input);
        while let Some(line) = next_line(&mut input).await? {
            to_page.send(Message::text(line)).await?;
        }
        Ok::<_, Error>(())
    };
    let down = async {
        let mut packer = Packer::default();
        while let Some(message) = from_page.next().await {
            if let Message::Text(text) = message? {
                if place.waits() && lets_in(&text) && !place.take() {
                    return Err("too many devices are connected".into());
                }
                send(&mut out, &packer.pack(format!("{text}\n").as_bytes())?).await?;
            }
        }
        Ok::<_, Error>(())
    };
    let passed = tokio::select! {
        passed = up => passed,
        passed = down => passed,
    };
    // The last message may say why it ends, so it's let arrive.
    if out.finish().is_ok() {
        let _ = tokio::time::timeout(PATIENCE, out.stopped()).await;
    }
    let _ = to_page.close().await;
    passed
}

/// Whether the page's `message` says the device signed in.
fn lets_in(message: &str) -> bool {
    serde_json::from_str::<serde_json::Value>(message)
        .is_ok_and(|message| matches!(message["type"].as_str(), Some("welcome" | "paired")))
}

/// Sends `bytes`, for as long as the device keeps taking them.
async fn send(out: &mut SendStream, bytes: &[u8]) -> Result<(), Error> {
    for piece in bytes.chunks(PIECE) {
        tokio::time::timeout(PATIENCE, out.write_all(piece)).await??;
    }
    Ok(())
}

/// The next line, without its end; none at the end of `input`.
async fn next_line(input: &mut (impl AsyncBufReadExt + Unpin)) -> Result<Option<String>, Error> {
    let mut line = String::new();
    let read = input.take(MESSAGE_LIMIT).read_line(&mut line).await?;
    if read == 0 {
        return Ok(None);
    }
    if line.pop() != Some('\n') {
        return Err("a message too long, or cut off".into());
    }
    Ok(Some(line))
}

#[cfg(test)]
mod tests;
