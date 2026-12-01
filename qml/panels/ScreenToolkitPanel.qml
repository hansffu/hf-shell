import QtQuick
import QtQuick.Layouts
import qs.services
import qs.theme
import qs.widgets

// Screen toolkit panel (ScreenToolkit): screenshot, pin and analysis tools,
// and a screen capture section (format, area, duration, Start). The capture
// choices are per opening (the panel is created per opening).
Panel {
    id: root

    // Set by PanelHost (screen coordinates of the content's origin).
    property point origin
    // The output this panel was opened on: actions start from it.
    readonly property string output: PanelState.current?.output ?? ""

    property string format: "mp4"
    property string scope: "region"
    property int duration: 0
    property string hint

    title: "Screen Toolkit"

    // For `hf-shell ui inspect` (e2e tests).
    function inspect(): var {
        const center = item => {
            const p = item.mapToItem(null, item.width / 2, item.height / 2);
            return { x: Math.round(root.origin.x + p.x), y: Math.round(root.origin.y + p.y) };
        };
        const targets = {};
        for (const tool of tools)
            targets[tool.key] = center(tool);
        targets.scope = {};
        for (const option of scopeChoices.model)
            targets.scope[option.key] = center(scopeChoices.itemFor(option.key));
        targets.start = center(startButton);
        return { capture: { format: format, scope: scope, duration: duration }, targets: targets };
    }

    readonly property var tools: [annotateTool, fullscreenTool, windowTool, measureTool, pinRegionTool, pinImageTool, colorTool, paletteTool, ocrTool, qrTool, lensTool]

    component Tool: Rectangle {
        id: tool

        required property string key
        required property string label
        required property string icon
        property string iconFallback: label.slice(0, 3).toUpperCase()
        required property string description

        signal activated

        implicitWidth: 64
        implicitHeight: 60
        radius: 6
        color: mouse.containsMouse ? Theme.surfaceHover : "transparent"
        border.width: mouse.containsMouse ? 1 : 0
        border.color: Theme.border

        Column {
            anchors.centerIn: parent
            spacing: 4

            SymbolicIcon {
                anchors.horizontalCenter: parent.horizontalCenter
                name: tool.icon
                fallback: tool.iconFallback
                size: 22
                color: Theme.fg
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: tool.label
                color: Theme.fg
                font.pixelSize: Theme.fontSize - 1
            }
        }

        MouseArea {
            id: mouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: tool.activated()
            onContainsMouseChanged: root.hint = containsMouse ? tool.description : ""
        }
    }

    PanelSection {
        title: "Screenshot"

        RowLayout {
            spacing: 4

            Tool {
                id: annotateTool

                key: "annotate"
                label: "Annotate"
                icon: "document-edit-symbolic"
                description: "Select a region and annotate it"
                onActivated: ScreenToolkit.run("annotate", root.output)
            }
            Tool {
                id: fullscreenTool

                key: "fullscreen"
                label: "Full Screen"
                icon: "view-fullscreen-symbolic"
                description: "Annotate the full screen"
                onActivated: ScreenToolkit.run("annotateFullscreen", root.output)
            }
            Tool {
                id: windowTool

                key: "window"
                label: "Window"
                icon: "window-symbolic"
                description: "Annotate the focused window (niri takes the screenshot)"
                onActivated: ScreenToolkit.run("annotateWindow", root.output)
            }
            Tool {
                id: measureTool

                key: "measure"
                label: "Measure"
                icon: "tool-measure"
                description: "Select a region and copy its pixel size"
                onActivated: ScreenToolkit.run("measure", root.output)
            }
        }
    }

    PanelSection {
        title: "Pin"

        RowLayout {
            spacing: 4

            Tool {
                id: pinRegionTool

                key: "pinRegion"
                label: "Region"
                icon: "insert-image-symbolic"
                description: "Capture a region and pin it as a window"
                onActivated: ScreenToolkit.pin("pin-region", root.output)
            }
            Tool {
                id: pinImageTool

                key: "pinImage"
                label: "Image"
                icon: "folder-pictures-symbolic"
                description: "Choose an image and pin it as a window"
                onActivated: ScreenToolkit.pin("pick-file", root.output)
            }
        }
    }

    PanelSection {
        title: "Analyze"

        RowLayout {
            spacing: 4

            Tool {
                id: colorTool

                key: "color"
                label: "Color"
                icon: "color-select-symbolic"
                description: "Pick a pixel colour; copies HEX, RGB, HSL and HSV"
                onActivated: ScreenToolkit.run("colorPicker", root.output)
            }
            Tool {
                id: paletteTool

                key: "palette"
                label: "Palette"
                icon: "applications-graphics-symbolic"
                description: "Copy the dominant colours of a region"
                onActivated: ScreenToolkit.run("palette", root.output)
            }
            Tool {
                id: ocrTool

                key: "ocr"
                label: "OCR"
                icon: "insert-text-symbolic"
                description: "Copy the text in a region"
                onActivated: ScreenToolkit.run("ocr", root.output)
            }
            Tool {
                id: qrTool

                key: "qr"
                label: "QR"
                icon: "view-grid-symbolic"
                description: "Copy QR and barcodes in a region"
                onActivated: ScreenToolkit.run("qr", root.output)
            }
            Tool {
                id: lensTool

                key: "lens"
                label: "Lens"
                icon: "edit-find-symbolic"
                description: "Uploads the region to uguu.se, opens Google Lens"
                onActivated: ScreenToolkit.run("lens", root.output)
            }
        }
    }

    PanelSection {
        title: "Screen Capture"

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 12
            rowSpacing: 6

            Text {
                text: "Format"
                color: Theme.muted
                font.pixelSize: Theme.fontSize
            }
            Choices {
                Layout.fillWidth: true
                model: [{ key: "mp4", label: "MP4" }, { key: "gif", label: "GIF" }]
                current: root.format
                onActivated: key => root.format = key
            }

            Text {
                text: "Area"
                color: Theme.muted
                font.pixelSize: Theme.fontSize
            }
            Choices {
                id: scopeChoices

                Layout.fillWidth: true
                model: [{ key: "region", label: "Region" }, { key: "fullscreen", label: "Full" }]
                current: root.scope
                onActivated: key => root.scope = key
            }

            Text {
                text: "Duration"
                color: Theme.muted
                font.pixelSize: Theme.fontSize
            }
            Choices {
                Layout.fillWidth: true
                model: [{ key: 0, label: "Manual" }, { key: 10, label: "10s" }, { key: 30, label: "30s" }, { key: 60, label: "60s" }]
                current: root.duration
                onActivated: key => root.duration = key
            }
        }

        Button {
            id: startButton

            Layout.alignment: Qt.AlignRight
            accent: true
            enabled: ScreenToolkit.recordState === "idle"
            text: ScreenToolkit.recordState === "idle" ? "Start" : "Recording…"
            icon: "media-record-symbolic"
            iconFallback: "●"
            onClicked: ScreenToolkit.startRecording(root.format, root.scope, root.duration, root.output)
        }
    }

    // The hovered tool's description (tooltips are for bar items).
    Text {
        Layout.fillWidth: true
        text: root.hint || "Hover a tool for what it does"
        color: Theme.muted
        font.pixelSize: Theme.fontSize - 1
        elide: Text.ElideRight
    }
}
