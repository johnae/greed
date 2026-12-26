//! What a browser and the machine it's paired with say to each other over
//! iroh. The browser's half is here, built as wasm for the page; the
//! machine's is the program, `main.rs`.
//!
//! A connection is one stream, opened by the browser, of the messages the
//! page's `WebSocket` would carry, one a line. What the machine sends is one
//! deflate stream, flushed after each line.

#[cfg(target_arch = "wasm32")]
mod browser;

/// The protocol's name, which both sides give as they connect.
pub const PROTOCOL: &[u8] = b"greed/page/1";
