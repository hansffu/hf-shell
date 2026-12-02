//@ pragma ShellId hf-shell
// The pragma pins Quickshell's state/cache directories to "hf-shell"
// instead of a hash of the (Nix store) config path.

import QtQuick
import Quickshell
import qs.bar
import qs.services

ShellRoot {
    // One bar per screen. Quickshell adds and removes delegates as outputs
    // come and go.
    Variants {
        model: Quickshell.screens

        Bar {}
    }

    // Instantiate the backend connection eagerly, even if nothing binds to it yet.
    Component.onCompleted: Backend.connected
}
