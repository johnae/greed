//! greed-matrix against a real homeserver: Tuwunel, started for each test in
//! a folder of its own. Skipped, saying so, when there's no `tuwunel` (devenv
//! has it; `GREED_MATRIX_TUWUNEL` names another).

use std::net::TcpStream;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::rc::Rc;
use std::time::{Duration, Instant};

use greed_chat::rpc::{self, Service};
use greed_chat::testing::{browse, find, free_port, heard, item_with, oauth_provider};
use greed_matrix::Matrix;
use matrix_sdk::Client;
use matrix_sdk::ruma::api::client::account::register;
use matrix_sdk::ruma::api::client::uiaa::{AuthData, RegistrationToken};
use serde_json::{Value, json};

/// A Tuwunel running for one test, stopped when dropped.
struct Tuwunel {
    child: Child,
    port: u16,
    dir: PathBuf,
}

impl Tuwunel {
    /// Starts one, signing in through `provider` too when given, or None
    /// when there's no Tuwunel to start.
    fn start(name: &str, provider: Option<&str>) -> Option<Tuwunel> {
        let program = std::env::var_os("GREED_MATRIX_TUWUNEL")
            .map(PathBuf::from)
            .or_else(|| find("tuwunel"));
        let Some(program) = program else {
            eprintln!("skipped: no tuwunel on PATH (devenv has it)");
            return None;
        };
        let dir = std::env::temp_dir().join(format!("gx-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let port = free_port();
        let provider = provider.map_or_else(String::new, |at| {
            format!(
                r#"
[[global.identity_provider]]
brand = "custom"
name = "Bea's provider"
client_id = "greed"
client_secret = "secret"
issuer_url = "{at}"
callback_url = "http://127.0.0.1:{port}/_matrix/client/unstable/login/sso/callback/greed"

[global.well_known]
client = "http://127.0.0.1:{port}"
"#
            )
        });
        let config = format!(
            r#"[global]
server_name = "localhost"
database_path = "{db}"
address = ["127.0.0.1"]
port = {port}
allow_registration = true
registration_token = "greed"
allow_federation = false
allow_check_for_updates = false
startup_netburst = false
log = "warn"
# Link previews, of pages tests serve here.
url_preview_domain_contains_allowlist = ["*"]
ip_range_denylist = []
{provider}"#,
            db = dir.join("db").display()
        );
        std::fs::write(dir.join("tuwunel.toml"), config).unwrap();
        let log = std::fs::File::create(dir.join("log")).unwrap();
        let child = Command::new(program)
            .arg("-c")
            .arg(dir.join("tuwunel.toml"))
            .stdout(Stdio::null())
            .stderr(log)
            .spawn()
            .unwrap();
        let tuwunel = Tuwunel { child, port, dir };
        let started = Instant::now();
        while TcpStream::connect(("127.0.0.1", port)).is_err() {
            assert!(
                started.elapsed() < Duration::from_secs(20),
                "tuwunel didn't start: {}",
                std::fs::read_to_string(tuwunel.dir.join("log")).unwrap_or_default()
            );
            std::thread::sleep(Duration::from_millis(50));
        }
        Some(tuwunel)
    }

    fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    /// Makes an account `user` with `password`, through the registration
    /// token every test server has.
    async fn register(&self, user: &str, password: &str) {
        let client = Client::builder()
            .homeserver_url(self.url())
            .build()
            .await
            .unwrap();
        let mut request = register::v3::Request::new();
        request.username = Some(user.into());
        request.password = Some(password.into());
        request.inhibit_login = true;
        // The server can be up before it takes registrations; it's asked
        // again for a while.
        let mut session = None;
        let mut said = String::new();
        for _ in 0..50 {
            match client.matrix_auth().register(request.clone()).await {
                Ok(_) => return,
                Err(e) => match e.as_uiaa_response().and_then(|info| info.session.clone()) {
                    Some(asked) => {
                        session = Some(asked);
                        break;
                    }
                    None => said = e.to_string(),
                },
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let session = session.unwrap_or_else(|| panic!("can't register {user}: {said}"));
        let mut token = RegistrationToken::new("greed".into());
        token.session = Some(session);
        request.auth = Some(AuthData::RegistrationToken(token));
        client.matrix_auth().register(request).await.unwrap();
    }
}

impl Drop for Tuwunel {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

/// Runs `test` on a runtime with a `LocalSet`, as `greed-matrix serve` does.
fn run(test: impl Future<Output = ()>) {
    greed_chat::program::run(test).unwrap();
}

/// Whether `item` has a reaction `key`, and one of yours if `mine`.
fn reacted(item: &Value, key: &str, mine: bool) -> bool {
    item["reactions"].as_array().is_some_and(|all| {
        all.iter()
            .any(|r| r["key"] == key && (!mine || r["mine"] == true))
    })
}

async fn call(matrix: &Matrix, method: &str, params: Value) -> Value {
    match matrix.call(method, params).await {
        Ok(result) => result,
        Err(e) => panic!("{method}: {}", e.message),
    }
}

#[test]
fn signs_in_with_a_password_restores_and_signs_out() {
    let Some(server) = Tuwunel::start("password", None) else {
        return;
    };
    let data = server.dir.join("data");
    run(async {
        server.register("anna", "secret").await;
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(data.clone(), notifier);

        let methods = call(&matrix, "login.methods", json!({ "server": server.url() })).await;
        assert!(
            methods
                .as_array()
                .unwrap()
                .contains(&json!({ "kind": "password" })),
            "{methods}"
        );

        let started = call(
            &matrix,
            "login.start",
            json!({ "server": server.url(), "method": { "kind": "password" } }),
        )
        .await;
        let login = started["login"].clone();
        assert_eq!(started["step"]["step"], "ask", "{started}");

        let wrong = call(
            &matrix,
            "login.answer",
            json!({ "login": login, "values": { "user": "anna", "password": "nope" } }),
        )
        .await;
        assert_eq!(wrong["step"], "ask", "asked again: {wrong}");
        assert!(wrong["why"].is_string(), "saying why: {wrong}");

        let done = call(
            &matrix,
            "login.answer",
            json!({ "login": login, "values": { "user": "anna", "password": "secret" } }),
        )
        .await;
        assert_eq!(done["step"], "done", "{done}");
        assert_eq!(done["account"]["id"], "@anna:localhost");
        let secret = done["secret"].as_str().unwrap().to_string();
        assert!(!secret.contains("secret\""), "the password isn't kept");
        let accounts = call(&matrix, "accounts", Value::Null).await;
        assert_eq!(accounts[0]["id"], "@anna:localhost", "{accounts}");
        drop(matrix);

        // As after a restart: a new service, the same data folder.
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(data.clone(), notifier);
        assert_eq!(call(&matrix, "accounts", Value::Null).await, json!([]));
        let restored = call(&matrix, "restore", json!({ "secret": secret })).await;
        assert_eq!(restored["id"], "@anna:localhost", "{restored}");
        assert_eq!(
            restored["state"]["state"], "syncing",
            "until its sync is running"
        );

        call(&matrix, "logout", json!({ "account": "@anna:localhost" })).await;
        assert_eq!(call(&matrix, "accounts", Value::Null).await, json!([]));
        let stores = std::fs::read_dir(&data).unwrap().count();
        assert_eq!(stores, 0, "the store is gone with the account");
    });
}

#[test]
fn a_cancelled_sign_in_leaves_no_store() {
    let Some(server) = Tuwunel::start("cancel", None) else {
        return;
    };
    let data = server.dir.join("data");
    run(async {
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(data.clone(), notifier);
        let started = call(
            &matrix,
            "login.start",
            json!({ "server": server.url(), "method": { "kind": "password" } }),
        )
        .await;
        call(
            &matrix,
            "login.cancel",
            json!({ "login": started["login"] }),
        )
        .await;
        let left = std::fs::read_dir(&data).map_or(0, Iterator::count);
        assert_eq!(left, 0);
        let over = matrix
            .call(
                "login.answer",
                json!({ "login": started["login"], "values": {} }),
            )
            .await;
        assert!(over.is_err());
    });
}

/// Starts single sign-on with Tuwunel's provider, giving the sign-in's id
/// and the address to open.
async fn start_sso(matrix: &Matrix, server: &Tuwunel) -> (Value, String) {
    let methods = call(matrix, "login.methods", json!({ "server": server.url() })).await;
    let sso = methods
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["id"].as_str().is_some_and(|id| id.starts_with("sso")))
        .unwrap_or_else(|| panic!("no single sign-on in {methods}"))
        .clone();
    assert_eq!(sso["name"], "Bea's provider", "{sso}");
    let started = call(
        matrix,
        "login.start",
        json!({ "server": server.url(), "method": sso }),
    )
    .await;
    assert_eq!(started["step"]["step"], "open", "{started}");
    let url = started["step"]["url"].as_str().unwrap().to_string();
    (started["login"].clone(), url)
}

#[test]
fn signs_in_through_the_browser_coming_back_by_itself() {
    let provider = oauth_provider();
    let Some(server) = Tuwunel::start("sso", Some(&provider)) else {
        return;
    };
    let jar = server.dir.join("cookies");
    run(async {
        let (notifier, mut notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        let (login, url) = start_sso(&matrix, &server).await;
        // The browser goes on its own; curl would hold up the listener.
        let browser = tokio::task::spawn_blocking(move || browse(&url, &jar, None));
        let notice = tokio::time::timeout(std::time::Duration::from_secs(30), notices.recv())
            .await
            .expect("the sign-in finishes")
            .unwrap();
        let notice: Value = serde_json::from_str(&notice).unwrap();
        assert_eq!(notice["method"], "login.step", "{notice}");
        assert_eq!(notice["params"]["login"], login);
        let step = &notice["params"]["step"];
        assert_eq!(step["step"], "done", "{step}");
        assert_eq!(step["account"]["id"], "@bea:localhost");
        browser.await.unwrap();
    });
}

#[test]
fn signs_in_through_the_browser_with_the_link_pasted() {
    let provider = oauth_provider();
    let Some(server) = Tuwunel::start("paste", Some(&provider)) else {
        return;
    };
    let jar = server.dir.join("cookies");
    run(async {
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        let (login, url) = start_sso(&matrix, &server).await;
        // As from another machine: the redirect to Greed goes nowhere.
        let loopback = greed_chat::loopback::query(&url)["redirectUrl"].clone();
        let link = tokio::task::spawn_blocking(move || browse(&url, &jar, Some(&loopback)))
            .await
            .unwrap();
        assert!(
            link.contains("loginToken="),
            "{link}: {}",
            std::fs::read_to_string(server.dir.join("log")).unwrap_or_default()
        );
        let done = call(
            &matrix,
            "login.answer",
            json!({ "login": login, "values": { "link": link } }),
        )
        .await;
        assert_eq!(done["step"], "done", "{done}");
        assert_eq!(done["account"]["id"], "@bea:localhost");
    });
}

/// A plain client signed in as `user`, for the other side of a test.
async fn other(server: &Tuwunel, user: &str, password: &str) -> Client {
    let client = Client::builder()
        .homeserver_url(server.url())
        .build()
        .await
        .unwrap();
    client
        .matrix_auth()
        .login_username(user, password)
        .send()
        .await
        .unwrap();
    client
}

/// Signs `user` in through the service with a password.
async fn sign_in(matrix: &Matrix, server: &Tuwunel, user: &str, password: &str) {
    let started = call(
        matrix,
        "login.start",
        json!({ "server": server.url(), "method": { "kind": "password" } }),
    )
    .await;
    let done = call(
        matrix,
        "login.answer",
        json!({ "login": started["login"], "values": { "user": user, "password": password } }),
    )
    .await;
    assert_eq!(done["step"], "done", "{done}");
}

/// Asks `method` again until its answer satisfies `wanted`, giving it.
async fn until(
    matrix: &Matrix,
    method: &str,
    params: &Value,
    wanted: impl Fn(&Value) -> bool,
) -> Value {
    for _ in 0..100 {
        if let Ok(answer) = matrix.call(method, params.clone()).await
            && wanted(&answer)
        {
            return answer;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("{method} {params} never came to what was wanted");
}

#[test]
fn lists_rooms_and_keeps_a_timeline() {
    use matrix_sdk::ruma::api::client::room::create_room;
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("rooms", None) else {
        return;
    };
    run(async {
        server.register("anna", "secret").await;
        server.register("bea", "secret").await;
        let bea = other(&server, "bea", "secret").await;
        let mut request = create_room::v3::Request::new();
        request.name = Some("Plans".into());
        request.invite = vec!["@anna:localhost".try_into().unwrap()];
        let room = bea.create_room(request).await.unwrap();
        let room_id = room.room_id().to_string();

        let (notifier, mut notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let anna = "@anna:localhost";

        // The invite shows once the sync brings it, and its name with it.
        let account = json!({ "account": anna });
        let rooms = until(&matrix, "rooms", &account, |rooms| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["id"] == room_id.as_str() && r["name"] == "Plans")
        })
        .await;
        let invite = rooms
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == room_id.as_str())
            .unwrap();
        assert_eq!(invite["kind"], "invite", "{invite}");
        assert_eq!(invite["name"], "Plans");

        // Joined (from another client for now), it has a timeline.
        other(&server, "anna", "secret")
            .await
            .join_room_by_id(room.room_id())
            .await
            .unwrap();
        let params = json!({ "account": anna, "room": room_id });
        let opened = until(&matrix, "timeline", &params, |_| true).await;
        assert!(opened["items"].is_array(), "{opened}");

        bea.get_room(room.room_id())
            .unwrap()
            .send(RoomMessageEventContent::text_plain("lunch at noon?"))
            .await
            .unwrap();
        let changed = heard(&mut notices, |n| {
            n["method"] == "timeline.changed"
                && item_with(&n["params"]["changes"], "lunch at noon?").is_some()
        })
        .await;
        assert_eq!(changed["room"], room_id.as_str());
        let lunch = item_with(&changed["changes"], "lunch at noon?").unwrap();
        assert_eq!(lunch["sender"]["id"], "@bea:localhost");
        assert_eq!(lunch["mine"], false);
        let event = lunch["event"].as_str().unwrap().to_string();

        let reply =
            json!({ "account": anna, "room": room_id, "text": "**yes**", "reply_to": event });
        call(&matrix, "send", reply).await;
        let sent = heard(&mut notices, |n| {
            n["method"] == "timeline.changed"
                && item_with(&n["params"]["changes"], "**yes**")
                    .is_some_and(|yes| yes["sending"].is_null() && yes["event"].is_string())
        })
        .await;
        let yes = item_with(&sent["changes"], "**yes**").unwrap();
        assert_eq!(yes["mine"], true);
        assert_eq!(yes["reply_to"], event.as_str());
        // What it answers comes with it, to quote.
        let quoted = heard(&mut notices, |n| {
            n["method"] == "timeline.changed"
                && item_with(&n["params"]["changes"], "**yes**")
                    .is_some_and(|yes| yes["replied"]["text"] == "lunch at noon?")
        })
        .await;
        let yes = item_with(&quoted["changes"], "**yes**").unwrap();
        assert_eq!(yes["replied"]["sender"]["id"], "@bea:localhost");

        call(&matrix, "timeline.close", params).await;
    });
}

#[test]
fn who_wrote_what_goes_by_their_name() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("names", None) else {
        return;
    };
    run(async {
        use matrix_sdk::ruma::api::client::room::create_room;

        for user in ["anna", "bea", "carl"] {
            server.register(user, "secret").await;
        }
        let bea = other(&server, "bea", "secret").await;
        bea.account()
            .set_display_name(Some("Bea Lind"))
            .await
            .unwrap();
        let mut request = create_room::v3::Request::new();
        request.name = Some("Plans".into());
        let room = bea.create_room(request).await.unwrap();
        for user in ["anna", "carl"] {
            room.invite_user_by_id(format!("@{user}:localhost").as_str().try_into().unwrap())
                .await
                .unwrap();
        }
        other(&server, "anna", "secret")
            .await
            .join_room_by_id(room.room_id())
            .await
            .unwrap();
        let carl = other(&server, "carl", "secret").await;
        carl.join_room_by_id(room.room_id()).await.unwrap();
        room.send(RoomMessageEventContent::text_plain("lunch at noon?"))
            .await
            .unwrap();
        carl.get_room(room.room_id())
            .unwrap()
            .send(RoomMessageEventContent::text_plain("sounds good"))
            .await
            .unwrap();
        // Anna signs in here once it's all written: the sync brings the
        // room with its latest message, Carl's, and only his name.
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let room_id = room.room_id().to_string();
        let params = json!({ "account": "@anna:localhost", "room": room_id });
        until(&matrix, "timeline", &params, |opened| {
            opened["items"].as_array().is_some_and(|items| {
                items
                    .iter()
                    .any(|i| i["text"] == "lunch at noon?" && i["sender"]["name"] == "Bea Lind")
            })
        })
        .await;
        call(&matrix, "timeline.close", params).await;
    });
}

/// Anna signed in through the service, and Bea (a plain client) in room
/// "Plans" with her: the service, its notifications, Bea, the room's id.
async fn plans(
    server: &Tuwunel,
) -> (
    Rc<Matrix>,
    tokio::sync::mpsc::UnboundedReceiver<String>,
    Client,
    String,
) {
    use matrix_sdk::ruma::api::client::room::create_room;

    server.register("anna", "secret").await;
    server.register("bea", "secret").await;
    let bea = other(server, "bea", "secret").await;
    let mut request = create_room::v3::Request::new();
    request.name = Some("Plans".into());
    request.invite = vec!["@anna:localhost".try_into().unwrap()];
    let room = bea.create_room(request).await.unwrap();
    other(server, "anna", "secret")
        .await
        .join_room_by_id(room.room_id())
        .await
        .unwrap();
    let (notifier, notices) = rpc::notifier();
    let matrix = Matrix::new(server.dir.join("data"), notifier);
    sign_in(&matrix, server, "anna", "secret").await;
    (matrix, notices, bea, room.room_id().to_string())
}

#[test]
fn reactions_edits_deleting_threads_typing_and_reading() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("step4", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let params = json!({ "account": anna, "room": room_id });
        until(&matrix, "timeline", &params, |_| true).await;
        let bea_room = bea
            .get_room(&matrix_sdk::ruma::RoomId::parse(&room_id).unwrap())
            .unwrap();
        bea_room
            .send(RoomMessageEventContent::text_plain("lunch?"))
            .await
            .unwrap();
        let lunch = heard(&mut notices, |n| {
            n["method"] == "timeline.changed"
                && item_with(&n["params"]["changes"], "lunch?").is_some()
        })
        .await;
        let lunch = item_with(&lunch["changes"], "lunch?").unwrap();
        let lunch_event = lunch["event"].as_str().unwrap().to_string();
        assert!(
            lunch["link"]
                .as_str()
                .is_some_and(|link| link.starts_with("https://matrix.to/#/!")),
            "{lunch}"
        );
        let message = |event: &str| json!({ "account": anna, "room": room_id, "event": event });

        // A reaction, mine.
        let mut react = message(&lunch_event);
        react["key"] = json!("👍");
        call(&matrix, "react", react).await;
        heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "lunch?").is_some_and(|it| {
                it["reactions"][0]["key"] == "👍" && it["reactions"][0]["mine"] == true
            })
        })
        .await;
        // Adding only (as agents do) leaves it there: it's still there
        // when the next one comes.
        let mut add = message(&lunch_event);
        add["key"] = json!("👍");
        add["add"] = json!(true);
        call(&matrix, "react", add).await;
        let mut next = message(&lunch_event);
        next["key"] = json!("🎉");
        call(&matrix, "react", next).await;
        let changed = heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "lunch?").is_some_and(|it| reacted(&it, "🎉", false))
        })
        .await;
        let lunch = item_with(&changed["changes"], "lunch?").unwrap();
        assert!(reacted(&lunch, "👍", true), "{lunch}");

        // Sent, changed, then deleted.
        let send = json!({ "account": anna, "room": room_id, "text": "noon" });
        call(&matrix, "send", send).await;
        let noon = heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "noon").is_some_and(|it| it["event"].is_string())
        })
        .await;
        let noon_event = item_with(&noon["changes"], "noon").unwrap()["event"]
            .as_str()
            .unwrap()
            .to_string();
        let mut edit = message(&noon_event);
        edit["text"] = json!("one");
        call(&matrix, "edit", edit).await;
        heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "one").is_some_and(|it| it["edited"] == true)
        })
        .await;
        call(&matrix, "redact", message(&noon_event)).await;
        heard(&mut notices, |n| {
            n["params"]["changes"].as_array().is_some_and(|changes| {
                changes.iter().any(|c| {
                    c["item"]["event"] == noon_event.as_str() && c["item"]["kind"] == "deleted"
                })
            })
        })
        .await;

        // A reply in lunch's thread: the thread has it, the room counts it.
        let in_thread =
            json!({ "account": anna, "room": room_id, "text": "at one", "thread": lunch_event });
        call(&matrix, "send", in_thread).await;
        heard(&mut notices, |n| {
            n["params"]["thread"].is_null()
                && item_with(&n["params"]["changes"], "lunch?").is_some_and(|it| it["replies"] == 1)
        })
        .await;
        let thread = json!({ "account": anna, "room": room_id, "thread": lunch_event });
        let opened = until(&matrix, "timeline", &thread, |t| {
            t["items"]
                .as_array()
                .unwrap()
                .iter()
                .any(|it| it["text"] == "at one")
        })
        .await;
        assert!(opened["items"].is_array());

        writing_and_reading(&matrix, &mut notices, &bea_room, &room_id).await;
        call(&matrix, "read", params).await;
    });
}

/// Bea writing in the room shows; then Anna's message shows Bea read it.
async fn writing_and_reading(
    matrix: &Matrix,
    notices: &mut tokio::sync::mpsc::UnboundedReceiver<String>,
    bea_room: &matrix_sdk::Room,
    room_id: &str,
) {
    use matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType;
    use matrix_sdk::ruma::events::receipt::ReceiptThread;

    bea_room.typing_notice(true).await.unwrap();
    let typing = heard(notices, |n| n["method"] == "typing.changed").await;
    let who = typing["who"].as_array().unwrap();
    assert!(
        who.len() == 1 && who[0].as_str().unwrap().starts_with("bea"),
        "{typing}"
    );
    let bye = json!({ "account": "@anna:localhost", "room": room_id, "text": "see you" });
    call(matrix, "send", bye).await;
    let said = heard(notices, |n| {
        item_with(&n["params"]["changes"], "see you").is_some_and(|it| it["event"].is_string())
    })
    .await;
    let latest: matrix_sdk::ruma::OwnedEventId =
        item_with(&said["changes"], "see you").unwrap()["event"]
            .as_str()
            .unwrap()
            .try_into()
            .unwrap();
    bea_room
        .send_single_receipt(ReceiptType::Read, ReceiptThread::Unthreaded, latest)
        .await
        .unwrap();
    heard(notices, |n| {
        n["params"]["changes"].as_array().is_some_and(|changes| {
            changes.iter().any(|c| {
                c["item"]["read_by"]
                    .as_array()
                    .is_some_and(|by| by.iter().any(|p| p["id"] == "@bea:localhost"))
            })
        })
    })
    .await;
}

/// A 1×1 PNG, red.
const PNG: &[u8] = &[
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    0xde, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41, 0x54, 0x08, 0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
    0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d, 0xb0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e,
    0x44, 0xae, 0x42, 0x60, 0x82,
];

#[test]
fn sends_a_picture_and_fetches_it_back() {
    let Some(server) = Tuwunel::start("media", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, _bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let params = json!({ "account": anna, "room": room_id });
        until(&matrix, "timeline", &params, |_| true).await;
        let file = server.dir.join("beds.png");
        std::fs::write(&file, PNG).unwrap();
        let upload = json!({ "account": anna, "room": room_id, "path": file });
        call(&matrix, "upload", upload).await;
        let sent = heard(&mut notices, |n| {
            n["params"]["changes"].as_array().is_some_and(|changes| {
                changes.iter().any(|c| {
                    c["item"]["kind"] == "image"
                        && c["item"]["event"].is_string()
                        && c["item"]["sending"].is_null()
                })
            })
        })
        .await;
        let picture = sent["changes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|c| c["item"]["kind"] == "image")
            .unwrap()["item"]
            .clone();
        assert_eq!(picture["media"]["name"], "beds.png", "{picture}");
        assert_eq!(picture["media"]["mime"], "image/png");
        let event = picture["event"].clone();
        let got = call(
            &matrix,
            "media.get",
            json!({ "account": anna, "room": room_id, "event": event }),
        )
        .await;
        let path = got["path"].as_str().unwrap();
        assert_eq!(std::fs::read(path).unwrap(), PNG, "the same picture");
        let small = json!({ "account": anna, "room": room_id, "event": event, "thumbnail": true });
        let got = call(&matrix, "media.get", small).await;
        assert!(
            std::path::Path::new(got["path"].as_str().unwrap()).is_file(),
            "{got}"
        );
    });
}

#[test]
fn signs_in_with_oauth_and_restores_that_session() {
    let provider = oauth_provider();
    let Some(server) = Tuwunel::start("oauth", Some(&provider)) else {
        return;
    };
    let jar = server.dir.join("cookies");
    let data = server.dir.join("data");
    run(async {
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(data.clone(), notifier);
        let methods = call(&matrix, "login.methods", json!({ "server": server.url() })).await;
        let oauth = methods
            .as_array()
            .unwrap()
            .iter()
            .find(|m| m["id"] == "oauth")
            .unwrap_or_else(|| panic!("no OAuth in {methods}"))
            .clone();
        let started = call(
            &matrix,
            "login.start",
            json!({ "server": server.url(), "method": oauth }),
        )
        .await;
        assert_eq!(started["step"]["step"], "open", "{started}");
        let url = started["step"]["url"].as_str().unwrap().to_string();
        let back = greed_chat::loopback::query(&url)["redirect_uri"].clone();
        let to = back.clone();
        let link = tokio::task::spawn_blocking(move || browse(&url, &jar, Some(&to)))
            .await
            .unwrap();
        // Tuwunel 1.9.1 and later ask you to approve Greed first, and the
        // answer sends the browser on to Greed with the code; 1.9.0 sends
        // it straight back.
        let link = if link.starts_with(&back) {
            link
        } else {
            approve(&link, &server.dir.join("cookies"))
        };
        assert!(link.contains("code="), "{link}");
        let done = call(
            &matrix,
            "login.answer",
            json!({ "login": started["login"], "values": { "link": link } }),
        )
        .await;
        assert_eq!(done["step"], "done", "{done}");
        let id = done["account"]["id"].clone();
        let secret = done["secret"].as_str().unwrap().to_string();
        assert!(secret.contains("\"oauth\""), "an OAuth session: {secret}");
        drop(matrix);

        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(data, notifier);
        let restored = call(&matrix, "restore", json!({ "secret": secret })).await;
        assert_eq!(restored["id"], id, "{restored}");
    });
}

/// Presses Approve on Tuwunel's page asking whether to let Greed sign in,
/// at `page`, and gives the link its next page continues to: back to
/// Greed, by Greed's own scheme.
fn approve(page: &str, jar: &std::path::Path) -> String {
    let query = greed_chat::loopback::query(page);
    let action = page.split_once('?').map_or(page, |(path, _)| path);
    let out = Command::new("curl")
        .args(["-s", "-b"])
        .arg(jar)
        .args(["-XPOST", action])
        .args([
            "--data-urlencode",
            &format!("oidc_req_id={}", query["oidc_req_id"]),
        ])
        .args([
            "--data-urlencode",
            &format!("loginToken={}", query["loginToken"]),
        ])
        .args(["--data-urlencode", "action=approve"])
        .output()
        .unwrap();
    let html = String::from_utf8(out.stdout).unwrap();
    let start = html
        .find("href=\"io.github.johnae:")
        .expect("a link back to Greed")
        + 6;
    let end = start + html[start..].find('"').unwrap();
    html[start..end].replace("&amp;", "&")
}

/// Anna's phone: a plain client signed in as her, setting up cross-signing
/// and a key backup as Element does, accepting what asks to verify against
/// it, and syncing in the background.
async fn phone(server: &Tuwunel) -> Client {
    use matrix_sdk::config::SyncSettings;
    use matrix_sdk::encryption::{BackupDownloadStrategy, EncryptionSettings};

    let client = Client::builder()
        .homeserver_url(server.url())
        .with_encryption_settings(EncryptionSettings {
            auto_enable_cross_signing: true,
            auto_enable_backups: true,
            backup_download_strategy: BackupDownloadStrategy::AfterDecryptionFailure,
        })
        .build()
        .await
        .unwrap();
    client
        .matrix_auth()
        .login_username("anna", "secret")
        .initial_device_display_name("Anna's phone")
        .send()
        .await
        .unwrap();
    client
        .encryption()
        .wait_for_e2ee_initialization_tasks()
        .await;
    // Before the sync starts, or it isn't heard.
    phone_accepts(&client);
    let syncing = client.clone();
    tokio::task::spawn_local(async move {
        let _ = syncing.sync(SyncSettings::default()).await;
    });
    client
}

/// The phone accepts whatever asks to verify against it, and confirms the
/// emoji: as you would, having checked them.
fn phone_accepts(client: &Client) {
    use futures_util::StreamExt;
    use matrix_sdk::encryption::verification::{SasState, Verification, VerificationRequestState};
    use matrix_sdk::ruma::events::AnyToDeviceEvent;
    use matrix_sdk::ruma::serde::Raw;

    let handle = client.clone();
    client.add_event_handler(move |event: Raw<AnyToDeviceEvent>| {
        let client = handle.clone();
        async move {
            let Ok(AnyToDeviceEvent::KeyVerificationRequest(event)) = event.deserialize() else {
                return;
            };
            let Some(request) = client
                .encryption()
                .get_verification_request(&event.sender, &event.content.transaction_id)
                .await
            else {
                return;
            };
            // Followed apart from the handler: the sync waits for handlers,
            // and what comes next comes with the sync.
            tokio::spawn(async move {
                request.accept().await.unwrap();
                let mut changes = request.changes();
                while let Some(state) = changes.next().await {
                    if let VerificationRequestState::Transitioned {
                        verification: Verification::SasV1(sas),
                    } = state
                    {
                        sas.accept().await.unwrap();
                        let mut sas_changes = sas.changes();
                        while let Some(sas_state) = sas_changes.next().await {
                            match sas_state {
                                SasState::KeysExchanged { .. } => sas.confirm().await.unwrap(),
                                SasState::Done { .. } | SasState::Cancelled(_) => return,
                                _ => {}
                            }
                        }
                    }
                }
            });
        }
    });
}

#[test]
fn recovery_key_unlocks_old_messages_and_a_device_verifies() {
    use matrix_sdk::ruma::api::client::room::create_room;
    use matrix_sdk::ruma::events::InitialStateEvent;
    use matrix_sdk::ruma::events::room::encryption::RoomEncryptionEventContent;
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("encryption", None) else {
        return;
    };
    run(async {
        server.register("anna", "secret").await;
        let phone = phone(&server).await;
        let key = phone.encryption().recovery().enable().await.unwrap();
        let mut request = create_room::v3::Request::new();
        request.name = Some("Secrets".into());
        request.initial_state = vec![
            InitialStateEvent::with_empty_state_key(
                RoomEncryptionEventContent::with_recommended_defaults(),
            )
            .to_raw_any(),
        ];
        let room = phone.create_room(request).await.unwrap();
        room.send(RoomMessageEventContent::text_plain(
            "the plans are in the shed",
        ))
        .await
        .unwrap();
        let room_id = room.room_id().to_string();
        // The room's key reaches the backup before Greed asks for it.
        phone
            .encryption()
            .backups()
            .wait_for_steady_state()
            .await
            .unwrap();

        // Greed, a new device: unverified until the recovery key.
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let anna = json!({ "account": "@anna:localhost" });
        let state = call(&matrix, "encryption.state", anna.clone()).await;
        assert_eq!(state["verified"], false, "{state}");
        let mut recover = anna.clone();
        recover["key"] = json!(key);
        call(&matrix, "encryption.recover", recover).await;
        // The key verifies this device, once its signature is up.
        until(&matrix, "encryption.state", &anna, |state| {
            state["verified"] == true
        })
        .await;
        let params = json!({ "account": "@anna:localhost", "room": room_id });
        until(&matrix, "timeline", &params, |t| {
            t["items"]
                .as_array()
                .unwrap()
                .iter()
                .any(|it| it["text"] == "the plans are in the shed")
        })
        .await;

        // Another new device, verified against the phone by emoji.
        let (notifier, mut notices) = rpc::notifier();
        let laptop = Matrix::new(server.dir.join("laptop"), notifier);
        sign_in(&laptop, &server, "anna", "secret").await;
        // The phone takes a request only from a device it has heard of.
        let me = matrix_sdk::ruma::user_id!("@anna:localhost");
        for _ in 0..100 {
            let devices = phone.encryption().get_user_devices(me).await.unwrap();
            if devices.devices().count() >= 3 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let started = call(&laptop, "verify.start", anna.clone()).await;
        let id = started["id"].clone();
        let compare = heard(&mut notices, |n| {
            n["method"] == "verify.changed" && n["params"]["state"] == "compare"
        })
        .await;
        assert_eq!(compare["emoji"].as_array().unwrap().len(), 7, "{compare}");
        // The phone says they match first; that isn't another comparison.
        tokio::time::sleep(Duration::from_secs(2)).await;
        while let Ok(line) = notices.try_recv() {
            assert!(
                !line.contains("\"compare\""),
                "asked to compare again: {line}"
            );
        }
        let confirm = json!({ "account": "@anna:localhost", "id": id, "same": true });
        call(&laptop, "verify.confirm", confirm).await;
        heard(&mut notices, |n| {
            n["method"] == "verify.changed" && n["params"]["state"] == "done"
        })
        .await;
        // The phone signs this device's keys once the emoji match.
        until(&laptop, "encryption.state", &anna, |state| {
            state["verified"] == true
        })
        .await;
    });
}

#[test]
fn new_messages_for_you_are_alerts() {
    use matrix_sdk::ruma::events::Mentions;
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("alerts", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let params = json!({ "account": anna, "room": room_id });
        until(&matrix, "timeline", &params, |_| true).await;
        // Anna's own message isn't one.
        call(
            &matrix,
            "send",
            json!({ "account": anna, "room": room_id, "text": "hi" }),
        )
        .await;
        let bea_room = bea
            .get_room(&matrix_sdk::ruma::RoomId::parse(&room_id).unwrap())
            .unwrap();
        bea_room
            .send(RoomMessageEventContent::text_plain("lunch?"))
            .await
            .unwrap();
        let lunch = heard(&mut notices, |n| n["method"] == "alert").await;
        assert_eq!(lunch["body"], "lunch?", "{lunch}");
        assert_eq!(lunch["room"], room_id.as_str());
        assert_eq!(lunch["room_name"], "Plans");
        assert_eq!(lunch["sender"]["id"], "@bea:localhost");
        assert_eq!(lunch["mention"], false);
        assert_eq!(lunch["direct"], false);
        assert!(lunch["event"].as_str().unwrap().starts_with('$'), "{lunch}");

        let named = RoomMessageEventContent::text_plain("anna, are you in?").add_mentions(
            Mentions::with_user_ids([matrix_sdk::ruma::OwnedUserId::try_from(anna).unwrap()]),
        );
        bea_room.send(named).await.unwrap();
        let named = heard(&mut notices, |n| n["method"] == "alert").await;
        assert_eq!(named["body"], "anna, are you in?", "{named}");
        assert_eq!(named["mention"], true);
    });
}

#[test]
fn every_message_is_told_kept_up_to_date_and_older_ones_come_a_page_at_a_time() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("messages", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let bea_room = bea
            .get_room(&matrix_sdk::ruma::RoomId::parse(&room_id).unwrap())
            .unwrap();
        for n in 1..=3 {
            bea_room
                .send(RoomMessageEventContent::text_plain(format!("old {n}")))
                .await
                .unwrap();
        }
        let said = |text: &'static str| {
            move |n: &Value| n["method"] == "messages" && n["params"]["messages"][0]["text"] == text
        };
        let lunch = bea_room
            .send(RoomMessageEventContent::text_plain("lunch?"))
            .await
            .unwrap();
        let told = heard(&mut notices, said("lunch?")).await;
        assert_eq!(told["account"], anna);
        let message = &told["messages"][0];
        assert_eq!(
            message["event"],
            lunch.response.event_id.as_str(),
            "{message}"
        );
        assert_eq!(message["room"], room_id.as_str());
        assert_eq!(message["room_name"], "Plans");
        assert_eq!(message["sender"]["id"], "@bea:localhost");
        assert_eq!(message["mine"], false);
        assert_eq!(message["direct"], false);
        assert!(message["at"].as_i64().unwrap() > 0);

        // Anna's own, changed: it comes again under its own event.
        let params = json!({ "account": anna, "room": room_id });
        until(&matrix, "timeline", &params, |_| true).await;
        call(
            &matrix,
            "send",
            json!({ "account": anna, "room": room_id, "text": "noon" }),
        )
        .await;
        let noon = heard(&mut notices, said("noon")).await;
        let noon_event = noon["messages"][0]["event"].as_str().unwrap().to_string();
        assert_eq!(noon["messages"][0]["mine"], true);
        let changed =
            json!({ "account": anna, "room": room_id, "event": noon_event, "text": "one" });
        call(&matrix, "edit", changed).await;
        let one = heard(&mut notices, said("one")).await;
        assert_eq!(one["messages"][0]["event"], noon_event.as_str(), "{one}");
        let gone = json!({ "account": anna, "room": room_id, "event": noon_event });
        call(&matrix, "redact", gone).await;
        let unsaid = heard(&mut notices, |n| n["method"] == "unsaid").await;
        assert_eq!(unsaid["event"], noon_event.as_str(), "{unsaid}");
        assert_eq!(unsaid["room"], room_id.as_str());

        // The older ones, newest first, two at a time.
        let page = |before: Option<&str>| json!({ "account": anna, "room": room_id, "before": before, "limit": 2 });
        let mut texts: Vec<String> = Vec::new();
        let mut before: Option<String> = None;
        for _ in 0..20 {
            let got = call(&matrix, "history", page(before.as_deref())).await;
            for message in got["messages"].as_array().unwrap() {
                texts.push(message["text"].as_str().unwrap().to_string());
            }
            match got["before"].as_str() {
                Some(next) => before = Some(next.to_string()),
                None => break,
            }
        }
        let at = |text: &str| texts.iter().position(|t| t == text);
        assert!(
            at("old 3") < at("old 2") && at("old 2") < at("old 1"),
            "{texts:?}"
        );
        assert!(
            at("lunch?").is_some() && at("lunch?") < at("old 3"),
            "{texts:?}"
        );
    });
}

#[test]
fn searches_messages() {
    use matrix_sdk::ruma::api::client::room::create_room;
    use matrix_sdk::ruma::events::InitialStateEvent;
    use matrix_sdk::ruma::events::room::encryption::RoomEncryptionEventContent;
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;

    let Some(server) = Tuwunel::start("search", None) else {
        return;
    };
    run(async {
        let (matrix, _notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let bea_room = bea
            .get_room(&matrix_sdk::ruma::RoomId::parse(&room_id).unwrap())
            .unwrap();
        for message in [
            "the tomatoes are ripe",
            "nothing to see",
            "more tomatoes soon",
        ] {
            bea_room
                .send(RoomMessageEventContent::text_plain(message))
                .await
                .unwrap();
        }
        let query = json!({ "account": anna, "query": "tomatoes" });
        let found = until(&matrix, "search", &query, |found| {
            found.as_array().is_some_and(|hits| hits.len() == 2) && found[0]["room_name"] == "Plans"
        })
        .await;
        assert_eq!(found[0]["item"]["text"], "more tomatoes soon", "{found}");
        assert_eq!(found[1]["item"]["text"], "the tomatoes are ripe");
        assert_eq!(found[0]["room"], room_id.as_str());
        assert_eq!(found[0]["item"]["sender"]["id"], "@bea:localhost");

        let elsewhere =
            json!({ "account": anna, "query": "tomatoes", "room": "!nowhere:localhost" });
        assert!(matrix.call("search", elsewhere).await.is_err());

        // An encrypted room the server can't search: this device's index can.
        let mut request = create_room::v3::Request::new();
        request.name = Some("Secrets".into());
        request.invite = vec![anna.try_into().unwrap()];
        request.initial_state = vec![
            InitialStateEvent::with_empty_state_key(
                RoomEncryptionEventContent::with_recommended_defaults(),
            )
            .to_raw_any(),
        ];
        let secrets = bea.create_room(request).await.unwrap();
        other(&server, "anna", "secret")
            .await
            .join_room_by_id(secrets.room_id())
            .await
            .unwrap();
        bea.sync_once(matrix_sdk::config::SyncSettings::default())
            .await
            .unwrap();
        secrets
            .send(RoomMessageEventContent::text_plain(
                "tomatoes under the floor",
            ))
            .await
            .unwrap();
        let hidden = json!({ "account": anna, "query": "floor" });
        // Once the room's name has come too.
        until(&matrix, "search", &hidden, |found| {
            found.as_array().is_some_and(|hits| hits.len() == 1)
                && found[0]["room_name"] == "Secrets"
        })
        .await;
    });
}

#[test]
fn previews_links_but_not_in_encrypted_rooms() {
    use matrix_sdk::ruma::api::client::room::create_room;
    use matrix_sdk::ruma::events::InitialStateEvent;
    use matrix_sdk::ruma::events::room::encryption::RoomEncryptionEventContent;

    let Some(server) = Tuwunel::start("preview", None) else {
        return;
    };
    run(async {
        let (matrix, _notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let page = greed_chat::testing::web_page(
            r#"<html><head><title>x</title>
<meta property="og:title" content="Garden plans">
<meta property="og:description" content="Beds, tomatoes and compost">
<meta property="og:site_name" content="Plots">
</head><body>beds</body></html>"#,
        );
        let url = format!("{page}/beds");
        let asked = json!({ "account": anna, "room": room_id, "url": url });
        let preview = until(&matrix, "preview", &asked, |p| p["title"].is_string()).await;
        assert_eq!(preview["title"], "Garden plans", "{preview}");
        assert_eq!(preview["description"], "Beds, tomatoes and compost");
        assert_eq!(preview["url"], url.as_str());

        let mut request = create_room::v3::Request::new();
        request.invite = vec![anna.try_into().unwrap()];
        request.initial_state = vec![
            InitialStateEvent::with_empty_state_key(
                RoomEncryptionEventContent::with_recommended_defaults(),
            )
            .to_raw_any(),
        ];
        let secrets = bea.create_room(request).await.unwrap();
        other(&server, "anna", "secret")
            .await
            .join_room_by_id(secrets.room_id())
            .await
            .unwrap();
        let secrets = secrets.room_id().to_string();
        until(&matrix, "rooms", &json!({ "account": anna }), |rooms| {
            rooms.as_array().is_some_and(|rooms| {
                rooms
                    .iter()
                    .any(|r| r["id"] == secrets.as_str() && r["encrypted"] == true)
            })
        })
        .await;
        let hidden = json!({ "account": anna, "room": secrets, "url": url });
        assert_eq!(call(&matrix, "preview", hidden).await, Value::Null);
    });
}

#[test]
fn joins_by_address_and_from_the_directory_leaves_and_answers_invites() {
    use matrix_sdk::ruma::api::client::room::{Visibility, create_room};

    let Some(server) = Tuwunel::start("join", None) else {
        return;
    };
    run(async {
        server.register("anna", "secret").await;
        server.register("bea", "secret").await;
        let bea = other(&server, "bea", "secret").await;
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let anna = "@anna:localhost";
        let account = json!({ "account": anna });
        // The kind room `id` has in Anna's list, or null when it isn't there.
        let kind_of = |rooms: &Value, id: &str| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .find(|r| r["id"] == id)
                .map_or(Value::Null, |r| r["kind"].clone())
        };

        let mut request = create_room::v3::Request::new();
        request.name = Some("Garden".into());
        request.topic = Some("Beds and tomatoes".into());
        request.room_alias_name = Some("garden".into());
        request.visibility = Visibility::Public;
        let garden = bea.create_room(request).await.unwrap();
        let garden = garden.room_id().to_string();

        let listed = call(
            &matrix,
            "directory",
            json!({ "account": anna, "query": "garden" }),
        )
        .await;
        let found = listed
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == garden.as_str())
            .unwrap_or_else(|| panic!("no Garden in {listed}"));
        assert_eq!(found["name"], "Garden");
        assert_eq!(found["topic"], "Beds and tomatoes");
        assert_eq!(found["address"], "#garden:localhost");
        assert_eq!(found["members"], 1);

        // An address without a server is on Anna's own.
        for address in ["#garden:localhost", "#garden"] {
            let joined = call(&matrix, "join", json!({ "account": anna, "room": address })).await;
            assert_eq!(joined["room"], garden.as_str(), "{address}");
            until(&matrix, "rooms", &account, |rooms| {
                kind_of(rooms, &garden) == "room"
            })
            .await;
            let listed = call(
                &matrix,
                "directory",
                json!({ "account": anna, "query": "" }),
            )
            .await;
            assert!(
                listed
                    .as_array()
                    .unwrap()
                    .iter()
                    .all(|r| r["id"] != garden.as_str()),
                "rooms you're in aren't listed: {listed}"
            );
            call(&matrix, "leave", json!({ "account": anna, "room": garden })).await;
            until(&matrix, "rooms", &account, |rooms| {
                kind_of(rooms, &garden).is_null()
            })
            .await;
        }

        // Asked to a room: no, then yes.
        for answer in ["leave", "join"] {
            let mut request = create_room::v3::Request::new();
            request.name = Some("Plans".into());
            request.invite = vec![anna.try_into().unwrap()];
            let plans = bea
                .create_room(request)
                .await
                .unwrap()
                .room_id()
                .to_string();
            until(&matrix, "rooms", &account, |rooms| {
                kind_of(rooms, &plans) == "invite"
            })
            .await;
            call(&matrix, answer, json!({ "account": anna, "room": plans })).await;
            let wanted = if answer == "join" {
                json!("room")
            } else {
                Value::Null
            };
            until(&matrix, "rooms", &account, |rooms| {
                kind_of(rooms, &plans) == wanted
            })
            .await;
        }
    });
}

#[test]
fn shows_polls_and_votes_and_locations() {
    use matrix_sdk::ruma::events::poll::unstable_start::{
        NewUnstablePollStartEventContent, UnstablePollAnswer, UnstablePollAnswers,
        UnstablePollStartContentBlock, UnstablePollStartEventContent,
    };
    use matrix_sdk::ruma::events::room::message::{
        LocationMessageEventContent, MessageType, RoomMessageEventContent,
    };

    let Some(server) = Tuwunel::start("polls", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, room_id) = plans(&server).await;
        let anna = "@anna:localhost";
        let params = json!({ "account": anna, "room": room_id });
        until(&matrix, "timeline", &params, |_| true).await;
        let bea_room = bea
            .get_room(&matrix_sdk::ruma::RoomId::parse(&room_id).unwrap())
            .unwrap();
        let answers = UnstablePollAnswers::try_from(vec![
            UnstablePollAnswer::new("t", "Tomatoes"),
            UnstablePollAnswer::new("b", "Beans"),
        ])
        .unwrap();
        let start =
            UnstablePollStartEventContent::from(NewUnstablePollStartEventContent::plain_text(
                "What to plant?",
                UnstablePollStartContentBlock::new("What to plant?", answers),
            ));
        bea_room.send(start).await.unwrap();
        let shown = heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "What to plant?").is_some()
        })
        .await;
        let poll = item_with(&shown["changes"], "What to plant?").unwrap();
        assert_eq!(poll["kind"], "poll", "{poll}");
        assert_eq!(poll["poll"]["answers"][0]["text"], "Tomatoes");
        assert_eq!(poll["poll"]["answers"][1]["id"], "b");
        assert_eq!(poll["poll"]["picks"], 1);
        assert_eq!(poll["poll"]["ended"], false);

        let vote =
            json!({ "account": anna, "room": room_id, "event": poll["event"], "answers": ["t"] });
        call(&matrix, "vote", vote).await;
        heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "What to plant?").is_some_and(|it| {
                it["poll"]["answers"][0]["votes"] == 1 && it["poll"]["answers"][0]["mine"] == true
            })
        })
        .await;

        let place = LocationMessageEventContent::new(
            "The allotment".into(),
            "geo:59.3293,18.0686;u=10".into(),
        );
        bea_room
            .send(RoomMessageEventContent::new(MessageType::Location(place)))
            .await
            .unwrap();
        let shown = heard(&mut notices, |n| {
            item_with(&n["params"]["changes"], "The allotment").is_some()
        })
        .await;
        let place = item_with(&shown["changes"], "The allotment").unwrap();
        assert_eq!(place["kind"], "location", "{place}");
        assert_eq!(place["location"]["latitude"], 59.3293);
        assert_eq!(place["location"]["longitude"], 18.0686);
    });
}

#[test]
fn lists_a_spaces_rooms_joins_one_and_lists_it_under_the_space() {
    use matrix_sdk::ruma::api::client::room::create_room;
    use matrix_sdk::ruma::events::space::child::SpaceChildEventContent;
    use matrix_sdk::ruma::room::RoomType;
    use matrix_sdk::ruma::serde::Raw;

    let Some(server) = Tuwunel::start("spaces", None) else {
        return;
    };
    run(async {
        server.register("anna", "secret").await;
        server.register("bea", "secret").await;
        let bea = other(&server, "bea", "secret").await;
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let anna = "@anna:localhost";
        let account = json!({ "account": anna });

        // Bea's space Allotments, inviting Anna, holding the room Beds.
        let mut request = create_room::v3::Request::new();
        request.name = Some("Beds".into());
        let beds = bea.create_room(request).await.unwrap();
        let mut creation = create_room::v3::CreationContent::new();
        creation.room_type = Some(RoomType::Space);
        let mut request = create_room::v3::Request::new();
        request.name = Some("Allotments".into());
        request.creation_content = Some(Raw::new(&creation).unwrap());
        request.invite = vec![anna.try_into().unwrap()];
        request.preset = Some(create_room::v3::RoomPreset::PublicChat);
        let space = bea.create_room(request).await.unwrap();
        let child = SpaceChildEventContent::new(vec!["localhost".try_into().unwrap()]);
        space
            .send_state_event_for_key(beds.room_id(), child)
            .await
            .unwrap();
        let space_id = space.room_id().to_string();
        let beds_id = beds.room_id().to_string();
        // Beds is public, so anyone in the space may join it.
        beds.send_state_event(
            matrix_sdk::ruma::events::room::join_rules::RoomJoinRulesEventContent::new(
                matrix_sdk::ruma::events::room::join_rules::JoinRule::Public,
            ),
        )
        .await
        .unwrap();

        let join = |room: &str, via: Value| json!({ "account": anna, "room": room, "via": via });
        call(&matrix, "join", join(&space_id, json!([]))).await;
        let rooms = until(&matrix, "rooms", &account, |rooms| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["id"] == space_id.as_str() && r["kind"] == "space")
        })
        .await;
        assert!(
            rooms
                .as_array()
                .unwrap()
                .iter()
                .all(|r| r["id"] != beds_id.as_str())
        );

        let held = call(
            &matrix,
            "space",
            json!({ "account": anna, "room": space_id }),
        )
        .await;
        let listed = held
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == beds_id.as_str())
            .unwrap_or_else(|| panic!("no Beds in {held}"))
            .clone();
        assert_eq!(listed["name"], "Beds", "{listed}");
        assert_eq!(listed["joined"], false);
        assert_eq!(listed["space"], false);
        assert_eq!(listed["via"], json!(["localhost"]));

        call(&matrix, "join", join(&beds_id, listed["via"].clone())).await;
        until(&matrix, "rooms", &account, |rooms| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["id"] == beds_id.as_str() && r["parent"] == space_id.as_str())
        })
        .await;
        let held = call(
            &matrix,
            "space",
            json!({ "account": anna, "room": space_id }),
        )
        .await;
        let listed = held
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == beds_id.as_str())
            .unwrap()
            .clone();
        assert_eq!(listed["joined"], true, "{listed}");
    });
}

#[test]
fn finds_people_and_starts_a_direct_message() {
    let Some(server) = Tuwunel::start("people", None) else {
        return;
    };
    run(async {
        server.register("anna", "secret").await;
        server.register("bea", "secret").await;
        // Bea shares a room with Anna, so the user directory lists her.
        let bea = other(&server, "bea", "secret").await;
        let (notifier, _notices) = rpc::notifier();
        let matrix = Matrix::new(server.dir.join("data"), notifier);
        sign_in(&matrix, &server, "anna", "secret").await;
        let anna = "@anna:localhost";
        let account = json!({ "account": anna });
        let mut request = matrix_sdk::ruma::api::client::room::create_room::v3::Request::new();
        request.invite = vec![anna.try_into().unwrap()];
        let shared = bea.create_room(request).await.unwrap();
        let shared = shared.room_id().to_string();
        until(&matrix, "rooms", &account, |rooms| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["id"] == shared.as_str())
        })
        .await;
        call(&matrix, "join", json!({ "account": anna, "room": shared })).await;

        let found = until(
            &matrix,
            "people",
            &json!({ "account": anna, "query": "bea" }),
            |found| !found.as_array().unwrap().is_empty(),
        )
        .await;
        let people = found.as_array().unwrap();
        assert_eq!(people[0]["id"], "@bea:localhost", "{found}");
        assert_eq!(people[0]["handle"], "@bea:localhost");
        let me = call(
            &matrix,
            "people",
            json!({ "account": anna, "query": "anna" }),
        )
        .await;
        assert!(
            me.as_array().unwrap().iter().all(|p| p["id"] != anna),
            "you aren't among them: {me}"
        );

        let direct = call(
            &matrix,
            "direct",
            json!({ "account": anna, "user": "@bea:localhost" }),
        )
        .await;
        let room = direct["room"].as_str().unwrap().to_string();
        until(&matrix, "rooms", &account, |rooms| {
            rooms
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["id"] == room.as_str() && r["kind"] == "direct")
        })
        .await;
        let again = call(
            &matrix,
            "direct",
            json!({ "account": anna, "user": "@bea:localhost" }),
        )
        .await;
        assert_eq!(again["room"], room.as_str(), "the same one again");
    });
}

#[test]
fn a_program_makes_a_room_writes_changes_and_threads_by_event_and_hears_reactions() {
    use matrix_sdk::ruma::events::reaction::ReactionEventContent;
    use matrix_sdk::ruma::events::relation::Annotation;
    use matrix_sdk::ruma::events::room::message::{MessageType, Relation, RoomMessageEventContent};

    let Some(server) = Tuwunel::start("posts", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, _) = plans(&server).await;
        let anna = "@anna:localhost";
        let made = call(
            &matrix,
            "create",
            json!({ "account": anna, "name": "notes · Greed", "topic": "an agent", "invite": ["@bea:localhost"] }),
        )
        .await;
        let room_id = made["room"].as_str().unwrap().to_string();
        let id = matrix_sdk::ruma::RoomId::parse(&room_id).unwrap();
        // Bea is asked, joins, and finds it private and encrypted.
        let room = join_when_asked(&bea, &id).await;
        assert_eq!(room.name().as_deref(), Some("notes · Greed"));
        assert!(room.latest_encryption_state().await.unwrap().is_encrypted());

        let post = |text: &str, extra: Value| {
            let mut params = json!({ "account": anna, "room": room_id, "text": text });
            params
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            params
        };
        let first = call(
            &matrix,
            "post",
            post("⏳ working", json!({ "notice": true })),
        )
        .await;
        let first = first["event"].as_str().unwrap().to_string();
        assert!(first.starts_with('$'), "{first}");
        call(
            &matrix,
            "post",
            post("✓ done", json!({ "replace": first, "notice": true })),
        )
        .await;
        let reply = call(&matrix, "post", post("a step", json!({ "thread": first }))).await;
        let reply = reply["event"].as_str().unwrap().to_string();

        // Bea sees each as sent: the notice, its new version, the reply in
        // its thread.
        let event_of = |event: &str| {
            let room = room.clone();
            let bea = bea.clone();
            let event = matrix_sdk::ruma::EventId::parse(event).unwrap();
            async move {
                for _ in 0..100 {
                    // The room key comes to her device as she syncs.
                    let _ = bea
                        .sync_once(
                            matrix_sdk::config::SyncSettings::default()
                                .timeout(Duration::from_millis(200)),
                        )
                        .await;
                    if let Ok(found) = room.event(&event, None).await
                        && let Ok(Some(content)) =
                            found.raw().get_field::<RoomMessageEventContent>("content")
                    {
                        return content;
                    }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                panic!("{event} never came");
            }
        };
        let notice = event_of(&first).await;
        assert!(
            matches!(&notice.msgtype, MessageType::Notice(n) if n.body == "⏳ working"),
            "{notice:?}"
        );
        let threaded = event_of(&reply).await;
        assert!(
            matches!(&threaded.relates_to, Some(Relation::Thread(t)) if t.event_id == first),
            "{threaded:?}"
        );

        // Bea's reaction to it is told.
        room.send(ReactionEventContent::new(Annotation::new(
            matrix_sdk::ruma::EventId::parse(&first).unwrap(),
            "👍".into(),
        )))
        .await
        .unwrap();
        let told = heard(&mut notices, |n| n["method"] == "reacted").await;
        assert_eq!(told["account"], anna);
        assert_eq!(told["reacted"]["room"], room_id.as_str());
        assert_eq!(told["reacted"]["event"], first.as_str());
        assert_eq!(told["reacted"]["key"], "👍");
        assert_eq!(told["reacted"]["sender"], "@bea:localhost");
        assert_eq!(told["reacted"]["mine"], false);
    });
}

/// Waits until `client` is asked to room `id`, joins it, and gives it.
async fn join_when_asked(client: &Client, id: &matrix_sdk::ruma::RoomId) -> matrix_sdk::Room {
    for _ in 0..100 {
        client
            .sync_once(matrix_sdk::config::SyncSettings::default())
            .await
            .unwrap();
        if let Some(room) = client.get_room(id) {
            match room.state() {
                matrix_sdk::RoomState::Invited => room.join().await.unwrap(),
                matrix_sdk::RoomState::Joined => return room,
                _ => {}
            }
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("never asked to {id}");
}

#[test]
fn a_program_puts_the_rooms_it_makes_in_a_space_of_its_own() {
    let Some(server) = Tuwunel::start("spaces-made", None) else {
        return;
    };
    run(async {
        let (matrix, _, _, _) = plans(&server).await;
        let anna = "@anna:localhost";
        let space = call(
            &matrix,
            "create",
            json!({ "account": anna, "name": "Greed", "space": true, "invite": ["@bea:localhost"] }),
        )
        .await;
        let space_id = space["room"].as_str().unwrap().to_string();
        let made = call(
            &matrix,
            "create",
            json!({ "account": anna, "name": "notes · Greed", "parent": space_id }),
        )
        .await;
        let room_id = made["room"].as_str().unwrap().to_string();
        let held = until(
            &matrix,
            "space",
            &json!({ "account": anna, "room": space_id }),
            |held| {
                held.as_array()
                    .is_some_and(|all| all.iter().any(|r| r["id"] == room_id.as_str()))
            },
        )
        .await;
        assert!(
            held.as_array()
                .unwrap()
                .iter()
                .any(|r| r["name"] == "notes · Greed" && r["joined"] == true),
            "{held}"
        );
    });
}

#[test]
fn a_program_names_its_room_and_itself_there_and_hears_the_room_named() {
    let Some(server) = Tuwunel::start("program-names", None) else {
        return;
    };
    run(async {
        let (matrix, mut notices, bea, _) = plans(&server).await;
        let anna = "@anna:localhost";
        let made = call(
            &matrix,
            "create",
            json!({ "account": anna, "name": "first", "invite": ["@bea:localhost"] }),
        )
        .await;
        let room_id = made["room"].as_str().unwrap().to_string();
        let id = matrix_sdk::ruma::RoomId::parse(&room_id).unwrap();
        let room = join_when_asked(&bea, &id).await;
        let named = json!({ "account": anna, "room": room_id, "name": "notes · tidy up" });
        call(&matrix, "rename", named).await;
        let nick = json!({ "account": anna, "room": room_id, "name": "tidy up" });
        call(&matrix, "nick", nick).await;
        // Bea sees both.
        let anna_id = matrix_sdk::ruma::UserId::parse(anna).unwrap();
        let mut seen = (None, None);
        for _ in 0..100 {
            bea.sync_once(matrix_sdk::config::SyncSettings::default())
                .await
                .unwrap();
            let member = room.get_member_no_sync(&anna_id).await.unwrap();
            seen = (
                room.name(),
                member.and_then(|m| m.display_name().map(ToOwned::to_owned)),
            );
            if seen.0.as_deref() == Some("notes · tidy up") && seen.1.as_deref() == Some("tidy up")
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        assert_eq!(seen.0.as_deref(), Some("notes · tidy up"));
        assert_eq!(seen.1.as_deref(), Some("tidy up"), "Anna's name there only");

        // Bea names it, and that's told.
        room.set_name("release notes".into()).await.unwrap();
        let told = heard(&mut notices, |n| {
            n["method"] == "renamed" && n["params"]["renamed"]["name"] == "release notes"
        })
        .await;
        assert_eq!(told["account"], anna);
        assert_eq!(told["renamed"]["room"], room_id.as_str());
        assert_eq!(told["renamed"]["sender"], "@bea:localhost");
        assert_eq!(told["renamed"]["mine"], false);
    });
}

#[test]
fn members_say_who_runs_the_room_and_what_is_pinned() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    use matrix_sdk::ruma::events::room::pinned_events::RoomPinnedEventsEventContent;

    let Some(server) = Tuwunel::start("members", None) else {
        return;
    };
    run(async {
        let (matrix, _notices, bea, room_id) = plans(&server).await;
        let id = matrix_sdk::ruma::RoomId::parse(&room_id).unwrap();
        let room = bea.get_room(&id).unwrap();
        let sent = room
            .send(RoomMessageEventContent::text_plain("the plan"))
            .await
            .unwrap();
        room.send_state_event(RoomPinnedEventsEventContent::new(vec![
            sent.response.event_id.clone(),
        ]))
        .await
        .unwrap();
        let params = json!({ "account": "@anna:localhost", "room": room_id });
        let got = until(&matrix, "members", &params, |got| {
            got["total"] == 2 && got["pinned"].as_array().is_some_and(|p| !p.is_empty())
        })
        .await;
        let members = got["members"].as_array().unwrap();
        let bea = members
            .iter()
            .find(|m| m["id"] == "@bea:localhost")
            .unwrap();
        assert_eq!(bea["role"], "admin", "she made it: {got}");
        assert_eq!(bea["me"], false);
        let you = members
            .iter()
            .find(|m| m["id"] == "@anna:localhost")
            .unwrap();
        assert_eq!(you["me"], true);
        assert!(you["role"].is_null(), "{got}");
        assert_eq!(
            got["pinned"],
            json!([{ "event": sent.response.event_id.to_string(), "text": "the plan" }])
        );
    });
}
