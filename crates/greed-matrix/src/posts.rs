//! Writing as a program does: messages sent straight to the room, each
//! answered with its event id so it can be changed as it grows or replied
//! to in a thread, and rooms made for a purpose with someone asked in,
//! named, and with a name of yours in each.

use greed_chat::protocol::{CreateParams, NameParams, PostParams, RoomParams};
use greed_chat::rpc::Failure;
use greed_chat::why;
use matrix_sdk::ruma::api::client::room::create_room;
use matrix_sdk::ruma::events::InitialStateEvent;
use matrix_sdk::ruma::events::relation::Thread;
use matrix_sdk::ruma::events::room::encryption::RoomEncryptionEventContent;
use matrix_sdk::ruma::events::room::member::{MembershipState, RoomMemberEventContent};
use matrix_sdk::ruma::events::room::message::{
    Relation, ReplacementMetadata, RoomMessageEventContent, RoomMessageEventContentWithoutRelation,
};
use matrix_sdk::ruma::events::space::child::SpaceChildEventContent;
use matrix_sdk::ruma::events::space::parent::SpaceParentEventContent;
use matrix_sdk::ruma::room::RoomType;
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{EventId, RoomId, UserId};
use serde_json::{Value, json};

use crate::Matrix;

impl Matrix {
    /// Sends `params.text` (Markdown) now and answers `{event}`: in a
    /// thread, or as a new version of a message with `replace`.
    pub(crate) async fn post(&self, params: &PostParams) -> Result<Value, Failure> {
        let room = self.room(&RoomParams {
            account: params.account.clone(),
            room: params.room.clone(),
            thread: None,
            on: false,
        })?;
        let content = if params.notice {
            RoomMessageEventContentWithoutRelation::notice_markdown(&params.text)
        } else {
            RoomMessageEventContentWithoutRelation::text_markdown(&params.text)
        };
        let content: RoomMessageEventContent = if let Some(replace) = &params.replace {
            let event = EventId::parse(replace).map_err(Failure::params)?;
            content.make_replacement(ReplacementMetadata::new(event, None))
        } else if let Some(thread) = &params.thread {
            let first = EventId::parse(thread).map_err(Failure::params)?;
            let mut content: RoomMessageEventContent = content.into();
            content.relates_to = Some(Relation::Thread(Thread::plain(first.clone(), first)));
            content
        } else {
            content.into()
        };
        let sent = room
            .send(content)
            .await
            .map_err(|e| Failure::new(format!("can't send: {}", why(&e))))?;
        Ok(json!({ "event": sent.response.event_id }))
    }

    /// Makes a private room and asks `params.invite` to it: `{room}`. A
    /// room for messages is encrypted; a space (`params.space`) holds rooms.
    /// With `params.parent`, the room is one of that space's.
    pub(crate) async fn create(&self, params: &CreateParams) -> Result<Value, Failure> {
        let client = self.client_of(&params.account)?;
        let invite = params
            .invite
            .iter()
            .map(|user| {
                UserId::parse(user.trim())
                    .map_err(|_| Failure::new(format!("{user} isn't someone's id")))
            })
            .collect::<Result<Vec<_>, _>>()?;
        let parent = params
            .parent
            .as_deref()
            .map(|id| {
                let id = RoomId::parse(id).map_err(Failure::params)?;
                client
                    .get_room(&id)
                    .ok_or_else(|| Failure::new(format!("not in the space {id}")))
            })
            .transpose()?;
        let mut request = create_room::v3::Request::new();
        request.name = Some(params.name.clone());
        request.topic.clone_from(&params.topic);
        request.invite = invite;
        request.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        if params.space {
            let mut content = create_room::v3::CreationContent::new();
            content.room_type = Some(RoomType::Space);
            request.creation_content = Some(Raw::new(&content).map_err(Failure::params)?);
        } else {
            request.initial_state = vec![
                InitialStateEvent::with_empty_state_key(
                    RoomEncryptionEventContent::with_recommended_defaults(),
                )
                .to_raw_any(),
            ];
        }
        let room = client
            .create_room(request)
            .await
            .map_err(|e| Failure::new(format!("can't make the room: {}", why(&e))))?;
        if let Some(parent) = parent {
            // Room ids needn't name a server; the account's does.
            let via = client
                .user_id()
                .map(|me| vec![me.server_name().to_owned()])
                .unwrap_or_default();
            let unadded = |e: matrix_sdk::Error| {
                Failure::new(format!("can't add it to the space: {}", why(&e)))
            };
            parent
                .send_state_event_for_key(room.room_id(), SpaceChildEventContent::new(via.clone()))
                .await
                .map_err(unadded)?;
            room.send_state_event_for_key(parent.room_id(), SpaceParentEventContent::new(via))
                .await
                .map_err(unadded)?;
        }
        Ok(json!({ "room": room.room_id() }))
    }
}

impl Matrix {
    /// Names a room `params.name`.
    pub(crate) async fn rename(&self, params: &NameParams) -> Result<(), Failure> {
        self.joined(params)?
            .set_name(params.name.clone())
            .await
            .map(drop)
            .map_err(|e| Failure::new(format!("can't name the room: {}", why(&e))))
    }

    /// Calls you `params.name` in one room only, as a program following
    /// several things does in the room of each.
    pub(crate) async fn nick(&self, params: &NameParams) -> Result<(), Failure> {
        let room = self.joined(params)?;
        let me = room.own_user_id();
        let mut content = RoomMemberEventContent::new(MembershipState::Join);
        content.displayname = Some(params.name.clone());
        // What else you show there, your picture, stays.
        if let Ok(Some(member)) = room.get_member_no_sync(me).await {
            content.avatar_url = member.avatar_url().map(ToOwned::to_owned);
        }
        room.send_state_event_for_key(me, content)
            .await
            .map(drop)
            .map_err(|e| Failure::new(format!("can't change your name there: {}", why(&e))))
    }

    fn joined(&self, params: &NameParams) -> Result<matrix_sdk::Room, Failure> {
        self.room(&RoomParams {
            account: params.account.clone(),
            room: params.room.clone(),
            thread: None,
            on: false,
        })
    }
}
