import QtQuick 2.15

// =============================================================================
// InkCanvas.qml — Low-Latency E-Ink Vector Pen Canvas (800x1000 viewBox)
//
// E-Ink Latency Optimizations for reMarkable Paper Pro (Gallery 3):
//   1. Pure #FFFFFF background + antialiasing: false -> keeps black ink in
//      fast monochrome DU waveform instead of slow full-color Gallery 3 flash.
//   2. markDirty(Qt.rect(...)) invalidates ONLY the small bounding box of the
//      newly drawn segment instead of repainting the entire 1000x1800 canvas.
//   3. Zero full-canvas repaint on pen lift for pen strokes.
// =============================================================================
Item {
    id: inkRoot

    readonly property real logicalWidth: 800
    readonly property real logicalHeight: 1000

    property string activeTool: "pen"       // "pen" | "highlighter" | "eraser"
    property string activeColor: "#000000"
    property real penWidth: 3.4
    property real highlighterWidth: 22.0
    property bool showDotGrid: true

    // Vector strokes: [{ tool, color, width, opacity, points: [{x, y}] }]
    property var strokes: []
    property var activeStroke: null
    property int lastPaintedIndex: 0
    property bool needsFullRepaint: true

    signal inkUpdated(var updatedStrokes)

    function loadStrokes(newStrokes) {
        activeStroke = null;
        lastPaintedIndex = 0;
        strokes = (newStrokes && newStrokes.length) ? newStrokes.slice() : [];
        requestFullRepaint();
    }

    function undo() {
        if (!strokes || strokes.length === 0) return false;
        strokes = strokes.slice(0, strokes.length - 1);
        requestFullRepaint();
        inkRoot.inkUpdated(strokes);
        return true;
    }

    function clearAll() {
        if (!strokes || strokes.length === 0) return;
        strokes = [];
        activeStroke = null;
        lastPaintedIndex = 0;
        requestFullRepaint();
        inkRoot.inkUpdated(strokes);
    }

    function requestFullRepaint() {
        needsFullRepaint = true;
        drawCanvas.requestPaint();
    }

    function toLogicalX(px) {
        return width > 0 ? (px / width) * logicalWidth : 0;
    }
    function toLogicalY(py) {
        return height > 0 ? (py / height) * logicalHeight : 0;
    }

    // Invalidate ONLY the tiny bounding rect covering activeStroke[from..to]
    function markSegmentDirty(s, fromIdx, toIdx) {
        if (!s || !s.points || s.points.length === 0 || width <= 0 || height <= 0) return;
        var from = Math.max(0, fromIdx);
        var to = Math.min(s.points.length - 1, toIdx);
        var scaleX = width / logicalWidth;
        var scaleY = height / logicalHeight;
        var pad = Math.max(12, ((s.width || 3.4) * (scaleX + scaleY) * 0.5) + 8);

        var minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
        for (var i = from; i <= to; i++) {
            var px = s.points[i].x * scaleX;
            var py = s.points[i].y * scaleY;
            if (px < minX) minX = px;
            if (py < minY) minY = py;
            if (px > maxX) maxX = px;
            if (py > maxY) maxY = py;
        }
        var rx = Math.max(0, Math.floor(minX - pad));
        var ry = Math.max(0, Math.floor(minY - pad));
        var rw = Math.min(width - rx, Math.ceil((maxX - minX) + pad * 2));
        var rh = Math.min(height - ry, Math.ceil((maxY - minY) + pad * 2));
        if (rw > 0 && rh > 0) {
            drawCanvas.markDirty(Qt.rect(rx, ry, rw, rh));
        }
    }

    function eraseNear(lx, ly) {
        if (!strokes || strokes.length === 0) return false;
        var thresholdSq = 26 * 26;
        var kept = [];
        var removed = false;

        for (var i = 0; i < strokes.length; i++) {
            var s = strokes[i];
            var hit = false;
            if (s && s.points) {
                for (var j = 0; j < s.points.length; j++) {
                    var dx = s.points[j].x - lx;
                    var dy = s.points[j].y - ly;
                    if ((dx * dx + dy * dy) <= thresholdSq) {
                        hit = true;
                        break;
                    }
                }
            }
            if (hit) {
                removed = true;
            } else {
                kept.push(s);
            }
        }

        if (removed) {
            strokes = kept;
            requestFullRepaint();
            inkRoot.inkUpdated(strokes);
        }
        return removed;
    }

    onWidthChanged: requestFullRepaint()
    onHeightChanged: requestFullRepaint()

    // Pure #FFFFFF background so Gallery 3 EPD stays in fast monochrome DU waveform!
    Rectangle {
        anchors.fill: parent
        color: "#FFFFFF"
    }

    // Crisp monochrome dot grid (pure #000000 1.5px dots -> zero color dithering)
    Canvas {
        id: gridCanvas
        anchors.fill: parent
        visible: inkRoot.showDotGrid
        antialiasing: false
        renderTarget: Canvas.Image
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            ctx.fillStyle = "#B0B0B0";
            var step = 36;
            for (var y = step; y < height - 10; y += step) {
                for (var x = step; x < width - 10; x += step) {
                    ctx.fillRect(x, y, 2, 2);
                }
            }
        }
    }

    // Main vector stroke surface
    // antialiasing: false keeps black strokes crisp 1-bit for fast E-Ink refresh!
    Canvas {
        id: drawCanvas
        anchors.fill: parent
        antialiasing: false
        renderTarget: Canvas.Image
        renderStrategy: Canvas.Immediate

        function paintStrokeSlice(ctx, s, startIdx, endIdx) {
            if (!s || !s.points || s.points.length === 0) return;
            var from = Math.max(0, startIdx);
            var to = Math.min(s.points.length - 1, endIdx);
            if (to < from) return;

            var scaleX = width / inkRoot.logicalWidth;
            var scaleY = height / inkRoot.logicalHeight;
            var scaleAvg = (scaleX + scaleY) * 0.5;

            ctx.save();
            ctx.strokeStyle = s.color || "#000000";
            ctx.lineWidth = Math.max(2.0, (s.width || 3.4) * scaleAvg);
            ctx.globalAlpha = (typeof s.opacity === "number") ? s.opacity : 1.0;
            ctx.lineCap = "round";
            ctx.lineJoin = "round";

            ctx.beginPath();
            var p0 = s.points[from];
            ctx.moveTo(p0.x * scaleX, p0.y * scaleY);
            if (to === from) {
                ctx.lineTo(p0.x * scaleX + 0.8, p0.y * scaleY + 0.8);
            } else {
                for (var i = from + 1; i <= to; i++) {
                    var p = s.points[i];
                    ctx.lineTo(p.x * scaleX, p.y * scaleY);
                }
            }
            ctx.stroke();
            ctx.restore();
        }

        onPaint: function(region) {
            var ctx = getContext("2d");
            if (inkRoot.needsFullRepaint) {
                ctx.clearRect(0, 0, width, height);
                var list = inkRoot.strokes || [];
                for (var i = 0; i < list.length; i++) {
                    paintStrokeSlice(ctx, list[i], 0, list[i].points.length - 1);
                }
                if (inkRoot.activeStroke && inkRoot.activeStroke.points.length > 0) {
                    var lastIdx = inkRoot.activeStroke.points.length - 1;
                    paintStrokeSlice(ctx, inkRoot.activeStroke, 0, lastIdx);
                    inkRoot.lastPaintedIndex = lastIdx;
                }
                inkRoot.needsFullRepaint = false;
            } else if (inkRoot.activeStroke && inkRoot.activeStroke.points.length > 0) {
                var endIdx = inkRoot.activeStroke.points.length - 1;
                if (endIdx >= inkRoot.lastPaintedIndex) {
                    paintStrokeSlice(ctx, inkRoot.activeStroke, inkRoot.lastPaintedIndex, endIdx);
                    inkRoot.lastPaintedIndex = endIdx;
                }
            }
        }
    }

    // Empty-canvas hint
    Text {
        anchors.centerIn: parent
        visible: (!inkRoot.strokes || inkRoot.strokes.length === 0) && !inkRoot.activeStroke
        text: "Write with your Marker or finger..."
        color: "#808080"
        font.pixelSize: 22
        horizontalAlignment: Text.AlignHCenter
        width: parent.width - 80
        wrapMode: Text.Wrap
    }

    // Stylus / touch input capture
    MouseArea {
        anchors.fill: parent
        preventStealing: true
        acceptedButtons: Qt.LeftButton

        onPressed: function(mouse) {
            var lx = inkRoot.toLogicalX(mouse.x);
            var ly = inkRoot.toLogicalY(mouse.y);

            if (inkRoot.activeTool === "eraser") {
                inkRoot.eraseNear(lx, ly);
                return;
            }

            var isHi = (inkRoot.activeTool === "highlighter");
            inkRoot.activeStroke = {
                tool: isHi ? "highlighter" : "pen",
                color: isHi ? "#FFEE44" : inkRoot.activeColor,
                width: isHi ? inkRoot.highlighterWidth : inkRoot.penWidth,
                opacity: isHi ? 0.48 : 1.0,
                points: [{ x: lx, y: ly }]
            };
            inkRoot.lastPaintedIndex = 0;
            inkRoot.markSegmentDirty(inkRoot.activeStroke, 0, 0);
        }

        onPositionChanged: function(mouse) {
            if (!pressed) return;
            var lx = inkRoot.toLogicalX(mouse.x);
            var ly = inkRoot.toLogicalY(mouse.y);

            if (inkRoot.activeTool === "eraser") {
                inkRoot.eraseNear(lx, ly);
                return;
            }

            if (!inkRoot.activeStroke) return;
            var pts = inkRoot.activeStroke.points;
            var prev = pts[pts.length - 1];
            var dx = lx - prev.x;
            var dy = ly - prev.y;
            if ((dx * dx + dy * dy) < 2.0) return;

            pts.push({ x: lx, y: ly });
            inkRoot.markSegmentDirty(inkRoot.activeStroke, inkRoot.lastPaintedIndex, pts.length - 1);
        }

        onReleased: {
            if (inkRoot.activeTool === "eraser") return;
            if (!inkRoot.activeStroke) return;
            var finished = inkRoot.activeStroke;
            var fromIdx = inkRoot.lastPaintedIndex;
            var endIdx = finished.points.length - 1;
            if (endIdx > fromIdx) {
                inkRoot.markSegmentDirty(finished, fromIdx, endIdx);
            }
            inkRoot.activeStroke = null;
            var next = (inkRoot.strokes || []).slice();
            next.push(finished);
            inkRoot.strokes = next;

            // Only full-repaint for highlighter alpha cleanup; pen strokes stay instant!
            if (finished.tool === "highlighter") {
                inkRoot.requestFullRepaint();
            }
            inkRoot.inkUpdated(inkRoot.strokes);
        }

        onCanceled: {
            inkRoot.activeStroke = null;
            inkRoot.requestFullRepaint();
        }
    }
}
