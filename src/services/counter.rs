//! Demo service: a counter owned by the backend. The UI only sends
//! `counter.increment` and renders `state.counter`; it keeps no copy of its
//! own. Scaffolding for the service pattern, to be removed once a real
//! service (Niri workspaces) uses the same shape.

use tokio::sync::watch;

#[derive(Clone)]
pub struct Counter {
    value: watch::Sender<u64>,
}

impl Default for Counter {
    fn default() -> Self {
        Self {
            value: watch::Sender::new(0),
        }
    }
}

impl Counter {
    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.value.subscribe()
    }

    pub fn get(&self) -> u64 {
        *self.value.borrow()
    }

    pub fn increment(&self) -> u64 {
        self.value.send_modify(|v| *v = v.saturating_add(1));
        self.get()
    }

    pub fn reset(&self) -> u64 {
        self.value
            .send_if_modified(|v| std::mem::replace(v, 0) != 0);
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn increments_and_notifies() {
        let counter = Counter::default();
        let mut rx = counter.subscribe();
        assert_eq!(counter.increment(), 1);
        assert!(rx.has_changed().unwrap());
        rx.mark_unchanged();
        assert_eq!(counter.reset(), 0);
        assert!(rx.has_changed().unwrap());
        rx.mark_unchanged();
        counter.reset();
        assert!(!rx.has_changed().unwrap(), "resetting zero is not a change");
    }
}
