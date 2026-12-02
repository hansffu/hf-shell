//@ pragma ShellId hf-shell
// The pragma pins Quickshell's state/cache directories to "hf-shell"
// instead of a hash of the (Nix store) config path.

import QtQuick
import Quickshell
import qs.bar
import qs.notifications
import qs.services

ShellRoot {
    // One bar per screen. Quickshell adds and removes delegates as outputs
    // come and go.
    Variants {
        model: Quickshell.screens

        Bar {}
    }

    // Notification popups on the primary output, only while shown (the OSD
    // is the notch in the primary bar's frame).
    LazyLoader {
        active: Notifications.popups.length > 0

        Popups {}
    }

    // Instantiate the backend connection eagerly, even if nothing binds to it yet.
    Component.onCompleted: Backend.connected
}
