pragma Singleton

import QtQuick
import Quickshell

// The tray item whose menu the "tray" panel shows (set before opening it).
Singleton {
    property var item: null

    // The item went away (its app quit): so does its menu.
    onItemChanged: {
        if (!item)
            PanelState.close("tray");
    }
}
