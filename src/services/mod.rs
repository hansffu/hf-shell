//! Backend services. Each service owns one piece of durable state, exposes
//! commands as plain methods, and publishes its state through a
//! `tokio::sync::watch` channel so the server can push it to the UI only when
//! it changes.

pub mod audio_devices;
pub mod backlight;
pub mod niri;
pub mod niri_ipc;
pub mod outputs;
