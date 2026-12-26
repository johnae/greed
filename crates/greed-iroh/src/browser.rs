//! The browser's half. A browser can't send UDP, so its connections always
//! pass a relay, over a `WebSocket`. They're encrypted between the browser
//! and the machine all the same: the relay sees who talks to whom, and how
//! much.

use std::rc::Rc;

use flate2::{Decompress, FlushDecompress, Status};
use iroh::endpoint::{Connection, RecvStream, RelayMode, SendStream, presets};
use iroh::{EndpointAddr, EndpointId, RelayUrl};
use tokio::sync::Mutex;
use wasm_bindgen::prelude::*;

use crate::PROTOCOL;

type Result<T> = std::result::Result<T, JsError>;

fn failed(err: impl std::fmt::Display) -> JsError {
    JsError::new(&err.to_string())
}

/// This browser on iroh, at one relay. Its key is new each time: a device
/// is known by the token it signs in with.
#[wasm_bindgen]
pub struct Browser {
    endpoint: iroh::Endpoint,
    relay: RelayUrl,
}

#[wasm_bindgen]
impl Browser {
    pub async fn start(relay: String) -> Result<Browser> {
        console_error_panic_hook::set_once();
        let relay: RelayUrl = relay.parse().map_err(failed)?;
        let endpoint = iroh::Endpoint::builder(presets::Minimal)
            .relay_mode(RelayMode::custom([relay.clone()]))
            .bind()
            .await
            .map_err(failed)?;
        Ok(Browser { endpoint, relay })
    }

    /// Connects to `machine`, named by its public key, and sends `first`.
    pub async fn connect(&self, machine: String, first: String) -> Result<Line> {
        let machine: EndpointId = machine.parse().map_err(failed)?;
        let to = EndpointAddr::new(machine).with_relay_url(self.relay.clone());
        let connection = self.endpoint.connect(to, PROTOCOL).await.map_err(failed)?;
        let (mut out, from) = connection.open_bi().await.map_err(failed)?;
        out.write_all(format!("{first}\n").as_bytes())
            .await
            .map_err(failed)?;
        Ok(Line {
            connection,
            out: Rc::new(Mutex::new(out)),
            read: Mutex::new(Reading {
                from,
                unpack: Decompress::new(false),
                rest: Vec::new(),
                looked: 0,
            }),
        })
    }
}

/// A connection to a machine.
#[wasm_bindgen]
pub struct Line {
    connection: Connection,
    out: Rc<Mutex<SendStream>>,
    read: Mutex<Reading>,
}

struct Reading {
    from: RecvStream,
    unpack: Decompress,
    /// What came after the last whole line.
    rest: Vec<u8>,
    /// How far `rest` was looked through for a line's end.
    looked: usize,
}

#[wasm_bindgen]
impl Line {
    /// Sends `message`. Messages go in the order they're given.
    pub fn send(&self, mut message: String) {
        message.push('\n');
        let out = self.out.clone();
        wasm_bindgen_futures::spawn_local(async move {
            // The reading side hears it when the connection is gone.
            let _ = out.lock().await.write_all(message.as_bytes()).await;
        });
    }

    /// The next message, once it comes; none once the machine closed.
    pub async fn next(&self) -> Result<Option<String>> {
        let mut read = self.read.lock().await;
        loop {
            let from = read.looked;
            if let Some(end) = read.rest[from..].iter().position(|b| *b == b'\n') {
                let after = read.rest.split_off(from + end + 1);
                let mut line = std::mem::replace(&mut read.rest, after);
                read.looked = 0;
                line.pop();
                return String::from_utf8(line).map(Some).map_err(failed);
            }
            read.looked = read.rest.len();
            let Some(chunk) = read.from.read_chunk(1 << 16).await.map_err(failed)? else {
                return Ok(None);
            };
            read.add(&chunk)?;
        }
    }

    /// Ends the connection, at once.
    pub fn close(&self) {
        self.connection.close(0u8.into(), b"");
    }
}

impl Reading {
    /// Adds what came, `bytes`, to the rest.
    fn add(&mut self, mut bytes: &[u8]) -> Result<()> {
        loop {
            self.rest.reserve((bytes.len() * 8).max(4096));
            let before = self.unpack.total_in();
            let status = self
                .unpack
                .decompress_vec(bytes, &mut self.rest, FlushDecompress::Sync)
                .map_err(failed)?;
            // The machine never ends it, and past its end nothing is taken.
            if matches!(status, Status::StreamEnd) {
                return Err(JsError::new("the machine sent something else"));
            }
            let taken = usize::try_from(self.unpack.total_in() - before).unwrap_or(bytes.len());
            bytes = &bytes[taken..];
            // Room left over means everything came out.
            if bytes.is_empty() && self.rest.len() < self.rest.capacity() {
                return Ok(());
            }
        }
    }
}
