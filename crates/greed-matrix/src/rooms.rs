//! Keeping an account synced, and its rooms as the client lists them.

use futures_util::StreamExt;
use std::sync::Arc;
use std::time::Duration;

use greed_chat::protocol::{
    AccountState, Contact, DirectParams, DirectoryParams, JoinParams, Listed, MEMBERS_SHOWN,
    Members, PeopleParams, Person, PinnedMessage, Room, RoomKind, RoomMember, RoomParams,
};
use greed_chat::rpc::Failure;
use greed_chat::why;
use matrix_sdk::config::RequestConfig;
use matrix_sdk::ruma::UserId;
use matrix_sdk::ruma::api::client::directory::get_public_rooms_filtered;
use matrix_sdk::ruma::api::client::membership::join_room_by_id_or_alias;
use matrix_sdk::ruma::api::client::state::get_state_event_for_key;
use matrix_sdk::ruma::directory::Filter;
use matrix_sdk::ruma::events::StateEventType;
use matrix_sdk::ruma::events::room::pinned_events::RoomPinnedEventsEventContent;
use matrix_sdk::ruma::events::room::power_levels::UserPowerLevel;
use matrix_sdk::ruma::room::RoomType;
use matrix_sdk::ruma::{OwnedEventId, OwnedServerName, RoomId, RoomOrAliasId, UInt};
use matrix_sdk::{Client, RoomMemberships, RoomState};
use matrix_sdk_ui::sync_service::{State, SyncService};
use serde_json::{Value, json};
use tokio::sync::broadcast::error::RecvError;

use crate::Matrix;

/// How long changes to rooms gather before the client hears of them: a
/// sync brings many at once.
const GATHER: Duration = Duration::from_millis(100);

/// The most rooms `directory` lists.
const LISTED: u32 = 50;

/// How many pinned messages the Members panel asks for at once.
const PINS_AT_ONCE: usize = 4;

/// How long joining a room may take the server.
const JOINING: Duration = Duration::from_secs(300);

/// How long a sync that stopped on an error waits to start again, the first
/// time; twice as long each time after, up to `RESTART_MOST`.
const RESTART: Duration = Duration::from_secs(2);
const RESTART_MOST: Duration = Duration::from_secs(120);

impl Matrix {
    /// Who's in room `params.room`, those who run it marked, and its pinned
    /// messages. Presence isn't in what the sync brings, so none is given.
    pub(crate) async fn members(&self, params: &RoomParams) -> Result<Members, Failure> {
        let room = self.room(params)?;
        let me = room.own_user_id().to_owned();
        let mut joined = room
            .members(RoomMemberships::JOIN)
            .await
            .map_err(|e| Failure::new(format!("can't list who's in it: {e}")))?;
        // You first, then those who run it, then by name, so which of a big
        // room's members are given stays the same.
        joined.sort_by_cached_key(|m| {
            (
                m.user_id() != me,
                std::cmp::Reverse(m.power_level()),
                m.name().to_lowercase(),
            )
        });
        let members = joined
            .iter()
            .take(MEMBERS_SHOWN)
            .map(|member| RoomMember {
                id: member.user_id().to_string(),
                name: member.name().to_string(),
                presence: None,
                role: match member.power_level() {
                    UserPowerLevel::Infinite => Some("admin".to_string()),
                    UserPowerLevel::Int(n) if i64::from(n) >= 100 => Some("admin".to_string()),
                    UserPowerLevel::Int(n) if i64::from(n) >= 50 => Some("mod".to_string()),
                    _ => None,
                },
                me: member.user_id() == me,
            })
            .collect();
        // Each pin is a round trip unless it's stored, so they're asked
        // together, a few at a time, in the order they were pinned.
        let pinned = futures_util::stream::iter(pinned_ids(&room).await)
            .map(|id| {
                let (room, me) = (&room, &me);
                async move {
                    let event = room.load_or_fetch_event(&id, None).await.ok()?;
                    let item = crate::search::message(room, event.raw(), me).await?;
                    Some(PinnedMessage {
                        event: id.to_string(),
                        text: item.text,
                    })
                }
            })
            .buffered(PINS_AT_ONCE)
            .filter_map(std::future::ready)
            .collect::<Vec<_>>()
            .await;
        Ok(Members {
            members,
            total: room.joined_members_count(),
            pinned,
        })
    }

    /// Starts syncing `client` (account `id`), saying how that goes as
    /// `account.changed` and when its rooms change as `rooms.changed`.
    pub(crate) async fn sync(&self, id: &str, client: &Client) -> Option<Arc<SyncService>> {
        let sync = match SyncService::builder(client.clone()).build().await {
            Ok(sync) => Arc::new(sync),
            Err(e) => {
                self.changed(
                    id,
                    AccountState::Trouble(format!("can't sync: {}", why(&e))),
                );
                return None;
            }
        };
        let mut states = sync.state();
        let me = self.me.clone();
        let account = id.to_string();
        let restart = Arc::downgrade(&sync);
        tokio::task::spawn_local(async move {
            let mut wait = RESTART;
            while let Some(state) = states.next().await {
                let Some(me) = me.upgrade() else { break };
                let failed = matches!(state, State::Error(_));
                let said = match state {
                    State::Running => {
                        wait = RESTART;
                        AccountState::Ready
                    }
                    State::Idle | State::Terminated => AccountState::Syncing,
                    // The server forgot where the sync was, as it does after
                    // a pause: starting again is all it asks.
                    State::Error(e) if why(&e).contains("M_UNKNOWN_POS") => AccountState::Syncing,
                    State::Error(e) => AccountState::Trouble(why(&e)),
                    State::Offline => AccountState::Trouble("can't reach the server".into()),
                };
                me.changed(&account, said);
                drop(me);
                // A sync that stopped on an error stays stopped until it's
                // started again: a little later each time it fails again.
                if failed {
                    tokio::time::sleep(wait).await;
                    wait = (wait * 2).min(RESTART_MOST);
                    let Some(sync) = restart.upgrade() else { break };
                    sync.start().await;
                }
            }
        });
        self.watch_rooms(id, client);
        sync.start().await;
        Some(sync)
    }

    /// Says `rooms.changed` for account `id` when any of its rooms change,
    /// once a burst of changes is over.
    fn watch_rooms(&self, id: &str, client: &Client) {
        let mut notable = client.room_info_notable_update_receiver();
        let mut updates = client.subscribe_to_all_room_updates();
        let me = self.me.clone();
        let account = id.to_string();
        tokio::task::spawn_local(async move {
            loop {
                let closed = tokio::select! {
                    got = notable.recv() => matches!(got, Err(RecvError::Closed)),
                    got = updates.recv() => matches!(got, Err(RecvError::Closed)),
                };
                if closed {
                    break;
                }
                tokio::time::sleep(GATHER).await;
                notable = notable.resubscribe();
                updates = updates.resubscribe();
                let Some(me) = me.upgrade() else { break };
                me.notifier
                    .notify("rooms.changed", &json!({ "account": account }));
            }
        });
    }

    /// The rooms of account `id`, invites included.
    pub(crate) async fn rooms(&self, id: &str) -> Option<Vec<Room>> {
        let (client, spaces) = {
            let accounts = self.accounts.borrow();
            let signed = accounts.get(id)?;
            (signed.client.clone(), signed.spaces.clone())
        };
        let mut rooms = Vec::new();
        for room in client.rooms() {
            let kind = match room.state() {
                RoomState::Joined => joined_kind(&room).await,
                RoomState::Invited => RoomKind::Invite,
                _ => continue,
            };
            let mut shown = room_of(id, &room, kind).await;
            if let Some(spaces) = &spaces {
                // Listed under the first space of yours it's in.
                shown.parent = spaces
                    .joined_parent_ids_of_child(room.room_id())
                    .await
                    .first()
                    .map(ToString::to_string);
            }
            rooms.push(shown);
        }
        Some(rooms)
    }

    /// Joins a room by its id or address (`#garden:example.org`), through
    /// the servers in `via` where it's on another, or the
    /// one you're asked to: `{room}`, its id.
    pub(crate) async fn join(&self, params: &JoinParams) -> Result<Value, Failure> {
        let client = self.client_of(&params.account)?;
        let target = RoomOrAliasId::parse(on_own_server(&client, params.room.trim()))
            .map_err(|_| Failure::new(format!("{} isn't a room's id or address", params.room)))?;
        let failed = |e: &dyn std::error::Error| Failure::new(format!("can't join it: {}", why(e)));
        let mut request = join_room_by_id_or_alias::v3::Request::new(target);
        request.via = params
            .via
            .iter()
            .filter_map(|server| OwnedServerName::try_from(server.as_str()).ok())
            .collect();
        // Sent ourselves to give it longer than the usual request timeout:
        // joining a room on another server can take minutes.
        let joined = client
            .send(request)
            .with_request_config(RequestConfig::new().timeout(JOINING))
            .await
            .map_err(|e| failed(&e))?;
        // Already joined, so this returns at once; it lets the client know
        // the room now rather than at the next sync.
        let room = client
            .join_room_by_id(&joined.room_id)
            .await
            .map_err(|e| failed(&e))?;
        Ok(json!({ "room": room.room_id() }))
    }

    /// The people in the server's user directory whose names or ids have
    /// `params.query`, you left out.
    pub(crate) async fn find_people(&self, params: &PeopleParams) -> Result<Vec<Contact>, Failure> {
        let client = self.client_of(&params.account)?;
        let query = params.query.trim();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let found = client
            .search_users(query, 25)
            .await
            .map_err(|e| Failure::new(format!("can't search for people: {}", why(&e))))?;
        let me = client.user_id();
        Ok(found
            .results
            .into_iter()
            .filter(|user| Some(user.user_id.as_ref()) != me)
            .map(|user| Contact {
                id: user.user_id.to_string(),
                name: user
                    .display_name
                    .unwrap_or_else(|| user.user_id.localpart().to_string()),
                handle: Some(user.user_id.to_string()),
            })
            .collect())
    }

    /// The direct message room with `params.user`, made if there's none
    /// yet: `{room, name}`.
    pub(crate) async fn direct(&self, params: &DirectParams) -> Result<Value, Failure> {
        let client = self.client_of(&params.account)?;
        let user = UserId::parse(params.user.trim())
            .map_err(|_| Failure::new(format!("{} isn't someone's id", params.user)))?;
        let room = match client.get_dm_room(&user) {
            Some(room) => room,
            None => client
                .create_dm(&user)
                .await
                .map_err(|e| Failure::new(format!("can't start a direct message: {}", why(&e))))?,
        };
        Ok(json!({ "room": room.room_id(), "name": name_of(&room).await }))
    }

    /// Leaves a room, or says no to being asked to one.
    pub(crate) async fn leave(&self, params: &RoomParams) -> Result<(), Failure> {
        let client = self.client_of(&params.account)?;
        let room = RoomId::parse(&params.room)
            .ok()
            .and_then(|id| client.get_room(&id))
            .ok_or_else(|| Failure::new(format!("not in {}", params.room)))?;
        room.leave()
            .await
            .map_err(|e| Failure::new(format!("can't leave it: {}", why(&e))))
    }

    /// The rooms the server lists publicly whose names or topics have
    /// `params.query`, but those you're in.
    pub(crate) async fn directory(&self, params: &DirectoryParams) -> Result<Vec<Listed>, Failure> {
        let client = self.client_of(&params.account)?;
        let mut filter = Filter::new();
        filter.generic_search_term =
            Some(params.query.trim().to_string()).filter(|query| !query.is_empty());
        let mut request = get_public_rooms_filtered::v3::Request::new();
        request.filter = filter;
        request.limit = Some(UInt::from(LISTED));
        let listed = client
            .public_rooms_filtered(request)
            .await
            .map_err(|e| Failure::new(format!("can't list the server's rooms: {}", why(&e))))?;
        Ok(listed
            .chunk
            .into_iter()
            .filter(|room| {
                client
                    .get_room(&room.room_id)
                    .is_none_or(|known| known.state() != RoomState::Joined)
            })
            .map(|room| {
                let address = room.canonical_alias.map(|alias| alias.to_string());
                Listed {
                    id: room.room_id.to_string(),
                    name: room
                        .name
                        .or_else(|| address.clone())
                        .unwrap_or_else(|| room.room_id.to_string()),
                    topic: room.topic,
                    members: Some(u64::from(room.num_joined_members)),
                    address,
                    space: room.room_type == Some(RoomType::Space),
                    ..Listed::default()
                }
            })
            .collect())
    }
}

/// What a joined room is: a space, a direct message or a room.
async fn joined_kind(room: &matrix_sdk::Room) -> RoomKind {
    if room.is_space() {
        RoomKind::Space
    } else if room.is_direct().await.unwrap_or(false) {
        if room.direct_targets_length() > 1 {
            RoomKind::Group
        } else {
            RoomKind::Direct
        }
    } else {
        RoomKind::Room
    }
}

/// `room`'s name, as the list shows it.
pub(crate) async fn name_of(room: &matrix_sdk::Room) -> String {
    match room.display_name().await {
        Ok(name) => name.to_string(),
        Err(_) => room.room_id().to_string(),
    }
}

/// `user` as `room` knows them: their name there, or their id's local part.
pub(crate) async fn person(room: &matrix_sdk::Room, user: &UserId) -> Person {
    let name = match room.get_member_no_sync(user).await {
        Ok(Some(member)) => member.display_name().map(str::to_string),
        _ => None,
    };
    Person {
        id: user.to_string(),
        name: name.unwrap_or_else(|| user.localpart().to_string()),
        avatar: None,
    }
}

async fn room_of(account: &str, room: &matrix_sdk::Room, kind: RoomKind) -> Room {
    let name = name_of(room).await;
    Room {
        id: room.room_id().to_string(),
        account: account.to_string(),
        name,
        kind,
        topic: room.topic(),
        parent: None,
        unread: room.num_unread_messages(),
        mentions: room.num_unread_mentions(),
        favourite: room.is_favourite(),
        muted: matches!(
            room.cached_user_defined_notification_mode(),
            Some(matrix_sdk::notification_settings::RoomNotificationMode::Mute)
        ),
        encrypted: room.encryption_state().is_encrypted(),
        active: room.latest_event_timestamp().map(|at| i64::from(at.0)),
        // Presence isn't in what the sync brings.
        presence: None,
    }
}

/// `room` as an address on the account's own server when it names no
/// server: `garden` and `#garden` are `#garden:example.org` there.
fn on_own_server(client: &Client, room: &str) -> String {
    if room.contains(':') {
        return room.to_string();
    }
    let alias = room.trim_start_matches('#');
    match client.user_id() {
        Some(me) => format!("#{alias}:{}", me.server_name()),
        None => room.to_string(),
    }
}

/// The events pinned in `room`, asked of the server: the sync doesn't keep
/// that state.
async fn pinned_ids(room: &matrix_sdk::Room) -> Vec<OwnedEventId> {
    let request = get_state_event_for_key::v3::Request::new(
        room.room_id().to_owned(),
        StateEventType::RoomPinnedEvents,
        String::new(),
    );
    room.client()
        .send(request)
        .await
        .ok()
        .and_then(|got| {
            serde_json::from_str::<RoomPinnedEventsEventContent>(got.event_or_content.get()).ok()
        })
        .map(|content| content.pinned)
        .unwrap_or_default()
}
