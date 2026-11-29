import Quickshell

// A Region from a plain { x, y, width, height } object (absent: empty).
Region {
    property var rect: null

    x: rect?.x ?? 0
    y: rect?.y ?? 0
    width: rect?.width ?? 0
    height: rect?.height ?? 0
}
