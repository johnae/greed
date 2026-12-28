//! The program against a relay and a page's server of its own, with a
//! device that says what a browser would.

use flate2::{Decompress, FlushDecompress};
use iroh::EndpointAddr;
use iroh::endpoint::RecvStream;
use iroh::tls::CaTlsConfig;
use tokio::net::TcpListener;

use super::*;

/// A page's server that echoes, and closes when told "bye".
async fn page() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap().to_string();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(async move {
                let mut socket = tokio_tungstenite::accept_async(stream).await.unwrap();
                while let Some(Ok(message)) = socket.next().await {
                    let Message::Text(text) = message else {
                        continue;
                    };
                    let answer = Message::text(format!("echo {text}"));
                    socket.send(answer).await.unwrap();
                    if text == "bye" {
                        let _ = socket.close(None).await;
                    }
                }
            });
        }
    });
    address
}

/// Everything the machine sent until it ended, opened up.
async fn all(from: &mut RecvStream) -> String {
    let packed = from.read_to_end(1 << 20).await.unwrap();
    let mut read = Vec::with_capacity(1 << 20);
    Decompress::new(false)
        .decompress_vec(&packed, &mut read, FlushDecompress::Sync)
        .unwrap();
    String::from_utf8(read).unwrap()
}

/// An endpoint at `relay`, one of the tests' own.
async fn at(key: SecretKey, relay: &RelayUrl) -> Endpoint {
    builder(key, relay.clone())
        .ca_tls_config(CaTlsConfig::insecure_skip_verify())
        .bind()
        .await
        .unwrap()
}

#[tokio::test]
async fn a_device_talks_to_the_page_through_any_of_the_relays() {
    let (_, first, _first) = iroh::test_utils::run_relay_server().await.unwrap();
    let (_, second, _second) = iroh::test_utils::run_relay_server().await.unwrap();
    let key = SecretKey::generate();
    let address = page().await;
    let room = Room::default();
    let mut machine = Vec::new();
    for relay in [&first, &second] {
        let endpoint = at(key.clone(), relay).await;
        endpoint.online().await;
        tokio::spawn(accept(endpoint.clone(), address.clone(), room.clone()));
        machine.push(endpoint);
    }

    for relay in [&first, &second] {
        let device = at(SecretKey::generate(), relay).await;
        let to = EndpointAddr::new(key.public()).with_relay_url(relay.clone());
        let connection = device.connect(to, PROTOCOL).await.unwrap();
        let (mut out, mut from) = connection.open_bi().await.unwrap();
        out.write_all("hej\nåäö\nbye\n".as_bytes()).await.unwrap();
        // The page closes after "bye", and its last answer still arrives.
        assert_eq!(all(&mut from).await, "echo hej\necho åäö\necho bye\n");
    }
}

#[tokio::test]
async fn a_device_that_takes_nothing_is_let_go() {
    let (_, relay, _relay) = iroh::test_utils::run_relay_server().await.unwrap();
    let key = SecretKey::generate();
    let machine = at(key.clone(), &relay).await;
    machine.online().await;
    tokio::spawn(accept(machine.clone(), page().await, Room::default()));

    let taking_nothing = QuicTransportConfig::builder().receive_window(0u8.into());
    let device = builder(SecretKey::generate(), relay.clone())
        .transport_config(taking_nothing.build())
        .ca_tls_config(CaTlsConfig::insecure_skip_verify())
        .bind()
        .await
        .unwrap();
    let to = EndpointAddr::new(key.public()).with_relay_url(relay.clone());
    let connection = device.connect(to, PROTOCOL).await.unwrap();
    let (mut out, _from) = connection.open_bi().await.unwrap();
    out.write_all(b"hej\n").await.unwrap();
    tokio::time::timeout(PATIENCE * 5, connection.closed())
        .await
        .expect("closed");
}

#[test]
fn only_the_page_says_who_signed_in() {
    for said in [r#"{"device":{},"type":"welcome"}"#, r#"{"type":"paired"}"#] {
        assert!(lets_in(said), "{said}");
    }
    for said in [r#"{"type":"error","message":"welcome"}"#, "welcome", "[]"] {
        assert!(!lets_in(said), "{said}");
    }
}

#[tokio::test]
async fn a_message_too_long_is_not_taken() {
    let long = "x".repeat(usize::try_from(MESSAGE_LIMIT).unwrap() + 1) + "\n";
    let mut input = BufReader::new(long.as_bytes());
    assert!(next_line(&mut input).await.is_err());
    let mut input = BufReader::new("short\ncut".as_bytes());
    assert_eq!(next_line(&mut input).await.unwrap().unwrap(), "short");
    assert!(next_line(&mut input).await.is_err());
}

#[test]
fn a_key_is_64_hex_digits() {
    let hex = "0f".repeat(32);
    assert_eq!(secret_key(&hex).unwrap().to_bytes(), [0x0f; 32]);
    for wrong in ["", "0f", &"zz".repeat(32), &"é".repeat(32)] {
        assert!(secret_key(wrong).is_none(), "{wrong}");
    }
}
