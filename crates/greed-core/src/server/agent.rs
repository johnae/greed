//! Programs' ssh agent requests on their way to the clients that relay
//! your agent, each on its own machine (see [`crate::ssh_agent`]). Their
//! keys show as one list, and a request to sign goes to the one that has
//! the key.

use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};
use std::time::Instant;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use greed_text::ClientId;

use super::{Output, Server};
use crate::ssh_agent::{Key, PATIENCE, Request, WAIT, key_list, keys_in};

/// How many requests may be on their way. Sessions whose clients run in
/// each other's terminals would otherwise ask in a circle for ever.
const MOST: usize = 32;

/// Requests on their way, by id, and the last id.
#[derive(Default)]
pub(super) struct Agents {
    asks: HashMap<u64, Ask>,
    lists: HashMap<u64, Listing>,
    asked: u64,
    /// The keys each client's agent last said it has.
    keys: HashMap<ClientId, Vec<Key>>,
}

/// A request on its way to one agent: the client relaying it, whether it
/// waits for plugins to allow it first, and since when it waits.
struct Ask {
    request: Request,
    client: ClientId,
    allowing: bool,
    since: Instant,
}

/// Every client's agent being asked for its keys, for `request`: to list
/// them, or to sign with one nobody is known to have.
struct Listing {
    request: Request,
    /// Those that haven't answered.
    waiting: HashSet<ClientId>,
    /// Those that did, with a list of keys.
    answered: HashSet<ClientId>,
    since: Instant,
}

impl Agents {
    fn next_id(&mut self) -> u64 {
        self.asked += 1;
        self.asked
    }

    /// When `listing` is over, as far as is known: once all answered or, to
    /// sign, one that has the key did; to list, once one that has keys did
    /// and the others had their time.
    fn done_at(&self, listing: &Listing) -> Option<Instant> {
        if listing.waiting.is_empty() {
            return Some(listing.since);
        }
        let mut keys = (listing.answered.iter())
            .filter_map(|client| self.keys.get(client))
            .flatten();
        match listing.request.signs_with() {
            Some(blob) => keys.any(|key| key.blob == blob).then_some(listing.since),
            None => keys.next().map(|_| listing.since + PATIENCE),
        }
    }

    /// When the next listing is over.
    pub(super) fn deadline(&self) -> Option<Instant> {
        self.lists
            .values()
            .filter_map(|list| self.done_at(list))
            .min()
    }
}

impl Server<'_> {
    /// The clients that relay an ssh agent, the one used last first.
    fn agent_clients(&self) -> Vec<ClientId> {
        self.host.with_editor(|ed| {
            let mut clients: Vec<ClientId> = self
                .clients
                .iter()
                .filter(|(_, c)| c.answers.ssh_agent)
                .map(|(id, _)| *id)
                .collect();
            clients
                .sort_by_key(|id| Reverse(ed.client_state(*id).map(crate::ClientState::active_at)));
            clients
        })
    }

    /// The client whose agent has the key `blob`, the one used last if
    /// several do.
    fn client_with(&self, blob: &[u8]) -> Option<ClientId> {
        self.agent_clients().into_iter().find(|client| {
            let keys = self.agents.keys.get(client);
            keys.is_some_and(|keys| keys.iter().any(|key| key.blob == blob))
        })
    }

    /// Passes a program's `request` on: to list keys to every client that
    /// relays an agent, to sign to the one with the key, and anything else
    /// to the one used last. With no such client it fails at once.
    pub(super) fn agent_request(&mut self, request: Request) {
        let clients = self.agent_clients();
        let on_their_way = self.agents.asks.len() + self.agents.lists.len();
        let Some(last) = clients.first().filter(|_| on_their_way < MOST) else {
            crate::debug!(
                Client,
                "an ssh agent request, and no client relays an agent, or too many wait"
            );
            request.respond(None);
            return;
        };
        if let Some(key) = request.signs_with() {
            match self.client_with(key) {
                Some(client) => self.ask_to_sign(request, client),
                None => self.list_keys(request, clients),
            }
        } else if request.is_list() {
            self.list_keys(request, clients);
        } else if request.is_sign() {
            // One that doesn't say with which key.
            request.respond(None);
        } else {
            let id = self.agents.next_id();
            self.relay(id, *last, &request.body);
            self.wait_for_agent(id, request, *last, false);
        }
    }

    fn wait_for_agent(&mut self, id: u64, request: Request, client: ClientId, allowing: bool) {
        let ask = Ask {
            request,
            client,
            allowing,
            since: Instant::now(),
        };
        self.agents.asks.insert(id, ask);
    }

    fn relay(&self, id: u64, client: ClientId, body: &[u8]) {
        self.send_to(client, Output::SshAgentRequest(id, STANDARD.encode(body)));
    }

    fn list_keys(&mut self, request: Request, clients: Vec<ClientId>) {
        let id = self.agents.next_id();
        for client in &clients {
            self.relay(id, *client, &crate::ssh_agent::LIST);
        }
        let listing = Listing {
            request,
            waiting: clients.into_iter().collect(),
            answered: HashSet::new(),
            since: Instant::now(),
        };
        self.agents.lists.insert(id, listing);
    }

    /// Answers `listing`'s request with the keys that were found, or goes
    /// on to sign with the one it asks for.
    fn listed(&mut self, listing: Listing) {
        let request = listing.request;
        if let Some(key) = request.signs_with() {
            match self.client_with(key) {
                Some(client) => self.ask_to_sign(request, client),
                None => request.respond(None),
            }
            return;
        }
        let keys = self
            .agent_clients()
            .into_iter()
            .filter(|client| listing.answered.contains(client))
            .filter_map(|client| self.agents.keys.get(&client))
            .flatten();
        let answer = (!listing.answered.is_empty()).then(|| key_list(keys));
        request.respond(answer);
    }

    /// Asks plugins, with `ssh_agent.use`, whether `request` may sign with
    /// the key `client`'s agent has. With no plugin to ask, it may not.
    fn ask_to_sign(&mut self, request: Request, client: ClientId) {
        let id = self.agents.next_id();
        // The machine the client is on, from its name ("tui@laptop").
        let host = self.host.with_editor(|ed| {
            ed.client_state(client)
                .and_then(|c| c.name().split_once('@'))
                .map(|(_, host)| host.split('#').next().unwrap_or(host).to_owned())
        });
        let key = self.agents.keys.get(&client).and_then(|keys| {
            let signs_with = request.signs_with()?;
            keys.iter().find(|key| key.blob == signs_with)?.name()
        });
        match (self.host).ask_ssh_agent_use(id, client, host.as_deref(), key.as_deref()) {
            Ok(true) => self.wait_for_agent(id, request, client, true),
            Ok(false) => request.respond(None),
            Err(err) => {
                self.report(Err(err));
                request.respond(None);
            }
        }
    }

    /// Answers requests for keys once the agents did, sends on those
    /// plugins allowed, and fails those they refused and those that waited
    /// longer than a program waits.
    pub(super) fn follow_agent_answers(&mut self) {
        let over: Vec<u64> = (self.agents.lists.iter())
            .filter(|(_, list)| {
                let done = self.agents.done_at(list);
                done.is_some_and(|at| at <= Instant::now()) || list.since.elapsed() >= WAIT
            })
            .map(|(id, _)| *id)
            .collect();
        for id in over {
            if let Some(listing) = self.agents.lists.remove(&id) {
                self.listed(listing);
            }
        }
        // After those, as a plugin may allow one to sign at once.
        for (id, allowed) in self.host.take_ssh_agent_answers() {
            let Some(ask) = self.agents.asks.get_mut(&id).filter(|ask| ask.allowing) else {
                continue;
            };
            if allowed && self.clients.contains_key(&ask.client) {
                ask.allowing = false;
                let ask = &self.agents.asks[&id];
                self.relay(id, ask.client, &ask.request.body);
            } else if let Some(ask) = self.agents.asks.remove(&id) {
                ask.request.respond(None);
            }
        }
        self.fail_agent_asks(|ask| ask.since.elapsed() >= WAIT);
    }

    /// Client `by`'s answer to request `id`, in base64, or none. Only a
    /// client that was asked answers.
    pub(super) fn agent_reply(&mut self, by: ClientId, id: u64, answer: Option<&str>) {
        let answer = answer.and_then(|a| STANDARD.decode(a).ok());
        if let Some(listing) = self.agents.lists.get_mut(&id) {
            if listing.waiting.remove(&by) {
                if let Some(keys) = answer.as_deref().and_then(keys_in) {
                    listing.answered.insert(by);
                    self.agents.keys.insert(by, keys);
                } else {
                    self.agents.keys.remove(&by);
                }
            }
            return;
        }
        let asked = self.agents.asks.get(&id);
        let is_unknown = asked.is_none();
        if asked.is_some_and(|ask| ask.client == by && !ask.allowing)
            && let Some(ask) = self.agents.asks.remove(&id)
        {
            ask.request.respond(answer);
        } else if is_unknown && let Some(keys) = answer.as_deref().and_then(keys_in) {
            // Too late for who asked, though not for the next to sign.
            self.agents.keys.insert(by, keys);
        }
    }

    /// Client `id` went, and the agent it relayed with it.
    pub(super) fn agent_gone(&mut self, id: ClientId) {
        self.agents.keys.remove(&id);
        for listing in self.agents.lists.values_mut() {
            listing.waiting.remove(&id);
        }
        self.fail_agent_asks(|ask| ask.client == id);
    }

    /// Fails the requests on their way that `which` picks, and tells
    /// plugins to stop asking about them.
    fn fail_agent_asks(&mut self, which: impl Fn(&Ask) -> bool) {
        let failed: Vec<u64> = (self.agents.asks.iter())
            .filter(|(_, ask)| which(ask))
            .map(|(id, _)| *id)
            .collect();
        for id in failed {
            if let Some(ask) = self.agents.asks.remove(&id) {
                ask.request.respond(None);
                if ask.allowing {
                    let told = self.host.forget_ssh_agent_ask(id);
                    self.report(told);
                }
            }
        }
    }
}
