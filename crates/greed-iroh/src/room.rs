//! Who has a place. Anyone who knows the machine's key can connect, so
//! those who haven't signed in have few places, and a new one takes that of
//! who waited longest. They never take one from a device that signed in.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use tokio::task::AbortHandle;

/// The most devices signed in at once. With [`WAITING_LIMIT`] it's half of
/// what the page's server takes, so there's room for browsers on this
/// machine whatever comes from outside.
const SIGNED_IN_LIMIT: usize = 24;

/// The most connections that haven't signed in yet.
const WAITING_LIMIT: usize = 8;

/// The places there are, shared by all who hand them out.
#[derive(Clone, Default)]
pub struct Room(Arc<Mutex<Places>>);

#[derive(Default)]
struct Places {
    next: u64,
    /// The tasks of those not signed in, who came first first.
    waiting: VecDeque<(u64, AbortHandle)>,
    signed_in: usize,
}

impl Room {
    fn places(&self) -> MutexGuard<'_, Places> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Runs `serve` for a new connection, with its place. It's stopped if it
    /// waits longest when others come.
    pub fn spawn<F>(&self, serve: impl FnOnce(Place) -> F)
    where
        F: Future<Output = ()> + Send + 'static,
    {
        let mut places = self.places();
        let id = places.next;
        places.next += 1;
        let serving = serve(Place {
            room: self.clone(),
            id,
            signed_in: false,
        });
        // It can't end before it's counted: that takes the lock held here.
        let task = tokio::spawn(serving).abort_handle();
        places.waiting.push_back((id, task));
        let longest = if places.waiting.len() > WAITING_LIMIT {
            places.waiting.pop_front()
        } else {
            None
        };
        drop(places);
        if let Some((_, task)) = longest {
            task.abort();
        }
    }
}

/// A connection's place, until it's dropped.
pub struct Place {
    room: Room,
    id: u64,
    signed_in: bool,
}

impl Place {
    /// Whether it hasn't signed in yet.
    pub fn waits(&self) -> bool {
        !self.signed_in
    }

    /// Counts it as signed in; false if there are too many already.
    pub fn take(&mut self) -> bool {
        let mut places = self.room.places();
        if places.signed_in >= SIGNED_IN_LIMIT {
            return false;
        }
        places.waiting.retain(|(id, _)| *id != self.id);
        places.signed_in += 1;
        self.signed_in = true;
        true
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        let mut places = self.room.places();
        if self.signed_in {
            places.signed_in -= 1;
        } else {
            places.waiting.retain(|(id, _)| *id != self.id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::mpsc;

    #[tokio::test]
    async fn who_waited_longest_makes_room_and_who_signed_in_stays() {
        let room = Room::default();
        let (ended, mut endings) = mpsc::unbounded_channel();
        let enter = |name: usize, signs_in: bool| {
            let ended = ended.clone();
            room.spawn(async move |mut place| {
                struct Ends(mpsc::UnboundedSender<usize>, usize);
                impl Drop for Ends {
                    fn drop(&mut self) {
                        let _ = self.0.send(self.1);
                    }
                }
                let _ends = Ends(ended, name);
                if signs_in && !place.take() {
                    return;
                }
                std::future::pending::<()>().await;
            });
        };
        for name in 0..SIGNED_IN_LIMIT {
            enter(name, true);
            tokio::task::yield_now().await;
        }
        for name in 100..=100 + WAITING_LIMIT {
            enter(name, false);
            tokio::task::yield_now().await;
        }
        assert_eq!(endings.recv().await, Some(100), "the first that waited");
        assert!(endings.try_recv().is_err(), "and no other");
        enter(200, true);
        let mut ends = [endings.recv().await, endings.recv().await];
        ends.sort_unstable();
        // It made room for 200, which was one too many signed in.
        assert_eq!(ends, [Some(101), Some(200)]);
        assert_eq!(room.places().signed_in, SIGNED_IN_LIMIT);
        assert_eq!(room.places().waiting.len(), WAITING_LIMIT - 1);
    }
}
