// =============================================================================
// CalendarStore.js — Zero-Dependency Markdown + Range + SVG Ink Store
// Target: reMarkable Paper Pro (Qt 6.10.3 QML, QML_XHR_ALLOW_FILE_READ/WRITE=1)
//
// File layout on device:
//   /home/root/calendar/<YYYY>.md           (Single source of truth per year)
//   /home/root/calendar/ink/<YYYY-MM-DD>.svg (Vector handwritten notes per date)
// =============================================================================

var BASE_DIR_URI = "file:///home/root/calendar";
var INK_DIR_URI = "file:///home/root/calendar/ink";
var INK_VIEWBOX_W = 800;
var INK_VIEWBOX_H = 1000;

var MONTH_NAMES = [
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December"
];

var MONTH_SHORT = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
];

var WEEKDAY_SHORT = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

// Pure reMarkable Paper Pro Gallery 3 primary color palette
// (6 distinct pigments: Blue, Red, Green, Cyan, Yellow, Magenta — tuned so #000 dates stay crisp)
var RANGE_COLORS = {
    blue:    { id: "blue",    name: "Blue",    fill: "#5CA4FF", ink: "#002B66", dot: "#0055DD" },
    red:     { id: "red",     name: "Red",     fill: "#FF6B6B", ink: "#660000", dot: "#D61F1F" },
    green:   { id: "green",   name: "Green",   fill: "#6EE35A", ink: "#0B4D00", dot: "#188A1E" },
    cyan:    { id: "cyan",    name: "Cyan",    fill: "#5CE6FF", ink: "#004659", dot: "#0099BB" },
    yellow:  { id: "yellow",  name: "Yellow",  fill: "#FFEB3B", ink: "#594800", dot: "#C7A600" },
    magenta: { id: "magenta", name: "Magenta", fill: "#FF6EC7", ink: "#660044", dot: "#CC1488" },
    // Backward-compatible aliases for earlier Markdown files
    amber:   { id: "red",     name: "Red",     fill: "#FF6B6B", ink: "#660000", dot: "#D61F1F" },
    sage:    { id: "green",   name: "Green",   fill: "#6EE35A", ink: "#0B4D00", dot: "#188A1E" },
    rose:    { id: "magenta", name: "Magenta", fill: "#FF6EC7", ink: "#660044", dot: "#CC1488" },
    sand:    { id: "yellow",  name: "Yellow",  fill: "#FFEB3B", ink: "#594800", dot: "#C7A600" }
};
var RANGE_COLOR_ORDER = ["blue", "red", "green", "cyan", "yellow", "magenta"];

// Vivid RMPP Gallery 3 pen ink palette for handwritten canvas
var PEN_COLORS = [
    { id: "black", name: "Black", hex: "#000000" },
    { id: "blue",  name: "Blue",  hex: "#0052CC" },
    { id: "red",   name: "Red",   hex: "#CC1A1A" },
    { id: "green", name: "Green", hex: "#187A2E" }
];

// -----------------------------------------------------------------------------
// Date & Calendar Helpers
// -----------------------------------------------------------------------------

function pad2(n) {
    return n < 10 ? ("0" + n) : String(n);
}

function formatIsoDate(year, month1, day) {
    return String(year) + "-" + pad2(month1) + "-" + pad2(day);
}

function todayIso() {
    var now = new Date();
    return formatIsoDate(now.getFullYear(), now.getMonth() + 1, now.getDate());
}

function parseIsoDate(dateStr) {
    var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(dateStr || "").trim());
    if (!m) return null;
    var y = parseInt(m[1], 10);
    var mo = parseInt(m[2], 10);
    var d = parseInt(m[3], 10);
    return { year: y, month: mo, day: d };
}

function addDays(dateStr, delta) {
    var p = parseIsoDate(dateStr);
    if (!p) return dateStr;
    var dt = new Date(p.year, p.month - 1, p.day + delta);
    return formatIsoDate(dt.getFullYear(), dt.getMonth() + 1, dt.getDate());
}

function formatHumanDate(dateStr) {
    var p = parseIsoDate(dateStr);
    if (!p) return dateStr || "";
    var dt = new Date(p.year, p.month - 1, p.day);
    return WEEKDAY_SHORT[dt.getDay()] + ", " + MONTH_SHORT[p.month - 1] + " " + p.day + ", " + p.year;
}

function formatShortRange(startStr, endStr) {
    var s = parseIsoDate(startStr);
    var e = parseIsoDate(endStr || startStr);
    if (!s) return "";
    if (!e || startStr === endStr) {
        return MONTH_SHORT[s.month - 1] + " " + s.day;
    }
    if (s.month === e.month && s.year === e.year) {
        return MONTH_SHORT[s.month - 1] + " " + s.day + "–" + e.day;
    }
    return MONTH_SHORT[s.month - 1] + " " + s.day + "–" + MONTH_SHORT[e.month - 1] + " " + e.day;
}

function daysInMonth(year, monthIndex0) {
    return new Date(year, monthIndex0 + 1, 0).getDate();
}

function weekdayHeaders(mondayStart) {
    return mondayStart
        ? ["M", "T", "W", "T", "F", "S", "S"]
        : ["S", "M", "T", "W", "T", "F", "S"];
}

function weekdayHeadersShort(mondayStart) {
    return mondayStart
        ? ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
}

/**
 * Builds a flat array of calendar cells (multiples of 7, always 35 or 42 cells)
 * for a given year & 0-indexed month.
 */
function buildMonthCells(year, monthIndex0, mondayStart, includeAdjacentDays) {
    var firstDate = new Date(year, monthIndex0, 1);
    var firstDow = firstDate.getDay(); // 0=Sun .. 6=Sat
    var offset = mondayStart ? ((firstDow + 6) % 7) : firstDow;
    var totalDays = daysInMonth(year, monthIndex0);
    var rowCount = Math.ceil((offset + totalDays) / 7);
    var totalCells = rowCount * 7;
    var today = todayIso();

    var prevMonthDays = daysInMonth(year, monthIndex0 - 1);
    var cells = [];

    for (var i = 0; i < totalCells; i++) {
        var col = i % 7;
        var row = Math.floor(i / 7);
        var dayNum = i - offset + 1;

        if (dayNum < 1) {
            if (includeAdjacentDays) {
                var prevDate = new Date(year, monthIndex0 - 1, prevMonthDays + dayNum);
                var prevStr = formatIsoDate(prevDate.getFullYear(), prevDate.getMonth() + 1, prevDate.getDate());
                cells.push({
                    day: prevDate.getDate(),
                    dateStr: prevStr,
                    inMonth: false,
                    isToday: prevStr === today,
                    col: col,
                    row: row
                });
            } else {
                cells.push({
                    day: 0,
                    dateStr: "",
                    inMonth: false,
                    isToday: false,
                    col: col,
                    row: row
                });
            }
        } else if (dayNum > totalDays) {
            if (includeAdjacentDays) {
                var nextDate = new Date(year, monthIndex0 + 1, dayNum - totalDays);
                var nextStr = formatIsoDate(nextDate.getFullYear(), nextDate.getMonth() + 1, nextDate.getDate());
                cells.push({
                    day: nextDate.getDate(),
                    dateStr: nextStr,
                    inMonth: false,
                    isToday: nextStr === today,
                    col: col,
                    row: row
                });
            } else {
                cells.push({
                    day: 0,
                    dateStr: "",
                    inMonth: false,
                    isToday: false,
                    col: col,
                    row: row
                });
            }
        } else {
            var iso = formatIsoDate(year, monthIndex0 + 1, dayNum);
            cells.push({
                day: dayNum,
                dateStr: iso,
                inMonth: true,
                isToday: iso === today,
                col: col,
                row: row
            });
        }
    }
    return {
        year: year,
        monthIndex: monthIndex0,
        monthName: MONTH_NAMES[monthIndex0],
        rowCount: rowCount,
        cells: cells
    };
}

// -----------------------------------------------------------------------------
// Year Markdown Model: Parse & Lossless Serialize
// -----------------------------------------------------------------------------

function createEmptyYearData(year) {
    return {
        year: year,
        folderId: "",     // Native reMarkable folder UUID for "Calendar Notes <YYYY>"
        ranges: [],       // [{ id, start, end, color, label }]
        notes: {},        // { "YYYY-MM-DD": { text, hasInk, notebookId } }
        extraSections: [] // [{ heading, body }] preserved verbatim
    };
}

function getRangeColorMeta(colorKey) {
    return RANGE_COLORS[colorKey] || RANGE_COLORS.blue;
}

function analyzeNote(noteObj) {
    if (!noteObj) {
        return {
            hasContent: false,
            hasText: false,
            hasInk: false,
            hasNotebook: false,
            openTasks: 0,
            doneTasks: 0,
            previewLines: []
        };
    }
    var text = (noteObj.text || "").trim();
    var lines = text.length > 0 ? text.split("\n") : [];
    var openTasks = 0;
    var doneTasks = 0;
    var previewLines = [];

    for (var i = 0; i < lines.length; i++) {
        var raw = lines[i].trim();
        if (!raw) continue;

        var taskMatch = /^[-*+]\s+\[([ xX])\]\s*(.*)$/.exec(raw);
        if (taskMatch) {
            var checked = taskMatch[1].toLowerCase() === "x";
            if (checked) doneTasks++;
            else openTasks++;

            if (previewLines.length < 2 && taskMatch[2].trim().length > 0) {
                previewLines.push({
                    kind: checked ? "done" : "todo",
                    text: stripInlineMarkdown(taskMatch[2].trim())
                });
            }
            continue;
        }

        // Skip bare headings if we can show content, or include concise text
        if (/^#{1,6}\s+/.test(raw)) {
            continue;
        }

        if (previewLines.length < 2) {
            var clean = stripInlineMarkdown(raw.replace(/^[-*+>]\s+/, ""));
            if (clean.length > 0) {
                previewLines.push({
                    kind: /^[-*+]\s+/.test(raw) ? "bullet" : "text",
                    text: clean
                });
            }
        }
    }

    var hasText = text.length > 0;
    var hasInk = !!noteObj.hasInk;
    var hasNotebook = !!(noteObj.notebookId && noteObj.notebookId.length > 0);
    return {
        hasContent: hasText || hasInk || hasNotebook,
        hasText: hasText,
        hasInk: hasInk,
        hasNotebook: hasNotebook,
        openTasks: openTasks,
        doneTasks: doneTasks,
        previewLines: previewLines
    };
}

function stripInlineMarkdown(s) {
    return String(s || "")
        .replace(/\*\*(.*?)\*\*/g, "$1")
        .replace(/__(.*?)__/g, "$1")
        .replace(/\*(.*?)\*/g, "$1")
        .replace(/_(.*?)_/g, "$1")
        .replace(/`(.*?)`/g, "$1")
        .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
        .trim();
}

function parseRangeLine(line, idx) {
    var m = /^[-*]\s+(\d{4}-\d{2}-\d{2})(?:\.\.(\d{4}-\d{2}-\d{2}))?(?:\s+\[([a-zA-Z0-9_-]+)\])?(?:\s+(.*))?$/.exec(line.trim());
    if (!m) return null;
    var start = m[1];
    var end = m[2] || m[1];
    if (end < start) {
        var tmp = start;
        start = end;
        end = tmp;
    }
    var color = (m[3] || "blue").toLowerCase();
    if (!RANGE_COLORS[color]) color = "blue";
    var label = (m[4] || "").trim();
    return {
        id: "r_" + idx + "_" + start + "_" + end,
        start: start,
        end: end,
        color: color,
        label: label
    };
}

/**
 * Parses a <YYYY>.md file into a structured yearData object.
 */
function parseYearMarkdown(year, rawText) {
    var data = createEmptyYearData(year);
    if (!rawText || typeof rawText !== "string") return data;

    var normalized = rawText.replace(/\r\n/g, "\n").replace(/\r/g, "\n");
    var lines = normalized.split("\n");

    var currentHeading = null;
    var currentLines = [];

    function flushSection() {
        if (currentHeading === null) return;
        var heading = currentHeading.trim();
        var body = currentLines.join("\n").replace(/^\n+/, "").replace(/\n+$/, "");

        if (heading.toLowerCase() === "ranges") {
            var rLines = body.split("\n");
            for (var r = 0; r < rLines.length; r++) {
                var parsed = parseRangeLine(rLines[r], data.ranges.length);
                if (parsed) data.ranges.push(parsed);
            }
        } else if (/^\d{4}-\d{2}-\d{2}$/.test(heading)) {
            var hasInk = false;
            var notebookId = "";
            var cleanBodyLines = [];
            var bLines = body.length > 0 ? body.split("\n") : [];
            var inkRegex = new RegExp("^!\\[[^\\]]*\\]\\(ink\\/" + heading + "\\.svg\\)$");

            for (var b = 0; b < bLines.length; b++) {
                var ln = bLines[b];
                var trimmed = ln.trim();
                if (inkRegex.test(trimmed)) {
                    hasInk = true;
                    continue;
                }
                var nbMatch = /^<!--\s*rm:notebook=([a-zA-Z0-9_-]+)\s*-->$/.exec(trimmed);
                if (nbMatch) {
                    notebookId = nbMatch[1];
                    continue;
                }
                cleanBodyLines.push(ln);
            }
            var cleanText = cleanBodyLines.join("\n").replace(/^\n+/, "").replace(/\n+$/, "");
            if (cleanText.length > 0 || hasInk || notebookId.length > 0) {
                data.notes[heading] = {
                    text: cleanText,
                    hasInk: hasInk,
                    notebookId: notebookId
                };
            }
        } else if (heading.length > 0) {
            data.extraSections.push({ heading: heading, body: body });
        }
    }

    for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        var h2 = /^##\s+(.*)$/.exec(line);
        if (h2) {
            flushSection();
            currentHeading = h2[1];
            currentLines = [];
        } else if (currentHeading !== null) {
            currentLines.push(line);
        } else {
            var folderMatch = /^<!--\s*rm:folder=([a-zA-Z0-9_-]+)\s*-->$/.exec(line.trim());
            if (folderMatch) {
                data.folderId = folderMatch[1];
            }
        }
    }
    flushSection();

    // Sort ranges chronologically by start, then end
    data.ranges.sort(function(a, b) {
        if (a.start !== b.start) return a.start < b.start ? -1 : 1;
        if (a.end !== b.end) return a.end < b.end ? -1 : 1;
        return 0;
    });

    return data;
}

/**
 * Serializes yearData back into a clean, human-readable <YYYY>.md string.
 */
function serializeYearMarkdown(yearData) {
    var out = [];
    out.push("# " + yearData.year);
    if (yearData.folderId && yearData.folderId.trim().length > 0) {
        out.push("<!-- rm:folder=" + yearData.folderId.trim() + " -->");
    }
    out.push("");

    if (yearData.ranges && yearData.ranges.length > 0) {
        var sortedRanges = yearData.ranges.slice().sort(function(a, b) {
            if (a.start !== b.start) return a.start < b.start ? -1 : 1;
            if (a.end !== b.end) return a.end < b.end ? -1 : 1;
            return 0;
        });
        out.push("## Ranges");
        for (var r = 0; r < sortedRanges.length; r++) {
            var rng = sortedRanges[r];
            var span = (rng.start === rng.end) ? rng.start : (rng.start + ".." + rng.end);
            var color = RANGE_COLORS[rng.color] ? rng.color : "blue";
            var labelPart = (rng.label && rng.label.trim().length > 0) ? (" " + rng.label.trim()) : "";
            out.push("- " + span + " [" + color + "]" + labelPart);
        }
        out.push("");
    }

    if (yearData.extraSections && yearData.extraSections.length > 0) {
        for (var e = 0; e < yearData.extraSections.length; e++) {
            var sec = yearData.extraSections[e];
            out.push("## " + sec.heading);
            if (sec.body && sec.body.length > 0) {
                out.push(sec.body);
            }
            out.push("");
        }
    }

    var dateKeys = Object.keys(yearData.notes || {}).sort();
    for (var i = 0; i < dateKeys.length; i++) {
        var dateStr = dateKeys[i];
        var note = yearData.notes[dateStr];
        if (!note) continue;
        var text = (note.text || "").replace(/^\n+/, "").replace(/\n+$/, "");
        var hasInk = !!note.hasInk;
        var notebookId = (note.notebookId || "").trim();

        if (!text && !hasInk && !notebookId) continue;

        out.push("## " + dateStr);
        if (text) {
            out.push(text);
        }
        if (hasInk) {
            if (text) out.push("");
            out.push("![Ink](ink/" + dateStr + ".svg)");
        }
        if (notebookId) {
            out.push("<!-- rm:notebook=" + notebookId + " -->");
        }
        out.push("");
    }

    return out.join("\n").replace(/\n+$/, "\n");
}

// -----------------------------------------------------------------------------
// Interactive Markdown Helpers (Checkboxes, Blocks, Search, Ranges)
// -----------------------------------------------------------------------------

/**
 * Splits a date's Markdown text into renderable blocks so Preview mode can
 * render interactive 1-tap checkboxes alongside native Markdown blocks.
 */
function parsePreviewBlocks(markdownText) {
    var text = (markdownText || "").replace(/\r\n/g, "\n");
    if (!text.trim()) return [];

    var lines = text.split("\n");
    var blocks = [];
    var mdBuffer = [];
    var checkboxIndex = 0;

    function flushMd() {
        if (mdBuffer.length === 0) return;
        var chunk = mdBuffer.join("\n").replace(/^\n+/, "").replace(/\n+$/, "");
        if (chunk.length > 0) {
            blocks.push({ type: "markdown", text: chunk });
        }
        mdBuffer = [];
    }

    for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        var m = /^(\s*[-*+]\s+\[)([ xX])(\]\s*)(.*)$/.exec(line);
        if (m) {
            flushMd();
            blocks.push({
                type: "checkbox",
                index: checkboxIndex,
                checked: m[2].toLowerCase() === "x",
                label: m[4]
            });
            checkboxIndex++;
        } else {
            mdBuffer.push(line);
        }
    }
    flushMd();
    return blocks;
}

/**
 * Flips the Nth checkbox (- [ ] <-> - [x]) in raw Markdown text.
 */
function toggleCheckboxAtIndex(markdownText, targetIndex) {
    var lines = (markdownText || "").replace(/\r\n/g, "\n").split("\n");
    var idx = 0;
    for (var i = 0; i < lines.length; i++) {
        var m = /^(\s*[-*+]\s+\[)([ xX])(\]\s*)(.*)$/.exec(lines[i]);
        if (m) {
            if (idx === targetIndex) {
                var nextMark = (m[2].toLowerCase() === "x") ? " " : "x";
                lines[i] = m[1] + nextMark + m[3] + m[4];
                break;
            }
            idx++;
        }
    }
    return lines.join("\n");
}

/**
 * Returns all ranges covering a given YYYY-MM-DD date.
 */
function getRangesForDate(yearData, dateStr) {
    if (!yearData || !yearData.ranges || !dateStr) return [];
    var matched = [];
    for (var i = 0; i < yearData.ranges.length; i++) {
        var r = yearData.ranges[i];
        if (dateStr >= r.start && dateStr <= r.end) {
            matched.push(r);
        }
    }
    return matched;
}

/**
 * Computes ribbon styling flags for the primary range covering dateStr at column col (0..6).
 */
function getCellRangeInfo(yearData, dateStr, col, monthIndex0) {
    var ranges = getRangesForDate(yearData, dateStr);
    if (ranges.length === 0) return null;
    var r = ranges[0];
    var colorMeta = getRangeColorMeta(r.color);
    var p = parseIsoDate(dateStr);
    var lastDayOfMonth = p ? daysInMonth(p.year, monthIndex0) : 31;

    var isStart = (dateStr === r.start);
    var isEnd = (dateStr === r.end);
    var isLeftCap = isStart || col === 0 || (p && p.day === 1);
    var isRightCap = isEnd || col === 6 || (p && p.day === lastDayOfMonth);

    return {
        range: r,
        count: ranges.length,
        fill: colorMeta.fill,
        ink: colorMeta.ink,
        dot: colorMeta.dot,
        isStart: isStart,
        isEnd: isEnd,
        isLeftCap: isLeftCap,
        isRightCap: isRightCap
    };
}

/**
 * Instant full-year search across daily Markdown notes and Range labels.
 */
function searchYear(yearData, query) {
    var q = String(query || "").trim().toLowerCase();
    var result = { matchedDates: {}, items: [] };
    if (!q || !yearData) return result;

    // Search ranges
    var ranges = yearData.ranges || [];
    for (var r = 0; r < ranges.length; r++) {
        var rng = ranges[r];
        if ((rng.label || "").toLowerCase().indexOf(q) !== -1 || rng.color.toLowerCase().indexOf(q) !== -1) {
            // Mark every day in range (capped safely to 366 days)
            var cur = rng.start;
            var guard = 0;
            while (cur <= rng.end && guard < 366) {
                result.matchedDates[cur] = true;
                cur = addDays(cur, 1);
                guard++;
            }
            result.items.push({
                kind: "range",
                dateStr: rng.start,
                title: formatShortRange(rng.start, rng.end),
                snippet: rng.label || ("Highlighted (" + rng.color + ")"),
                color: getRangeColorMeta(rng.color).dot
            });
        }
    }

    // Search daily notes
    var keys = Object.keys(yearData.notes || {}).sort();
    for (var i = 0; i < keys.length; i++) {
        var d = keys[i];
        var note = yearData.notes[d];
        if (!note || !note.text) continue;
        var lower = note.text.toLowerCase();
        var pos = lower.indexOf(q);
        if (pos !== -1) {
            result.matchedDates[d] = true;
            // Extract matching line as snippet
            var lines = note.text.split("\n");
            var snippet = "";
            for (var k = 0; k < lines.length; k++) {
                if (lines[k].toLowerCase().indexOf(q) !== -1) {
                    snippet = stripInlineMarkdown(lines[k].replace(/^[-*+>#\s]+/, ""));
                    break;
                }
            }
            result.items.push({
                kind: "note",
                dateStr: d,
                title: formatHumanDate(d),
                snippet: snippet || stripInlineMarkdown(note.text).slice(0, 70),
                color: "#141414"
            });
        }
    }

    return result;
}

// -----------------------------------------------------------------------------
// SVG Vector Ink Serialization & Parsing
// -----------------------------------------------------------------------------

function round1(v) {
    return Math.round(v * 10) / 10;
}

/**
 * Serializes an array of strokes into a standard, portable SVG file.
 * Each stroke: { tool: "pen"|"highlighter", color: "#hex", width: number, opacity: number, points: [{x,y}] }
 */
function serializeStrokesToSvg(strokes) {
    var out = [];
    out.push('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + INK_VIEWBOX_W + ' ' + INK_VIEWBOX_H + '" width="' + INK_VIEWBOX_W + '" height="' + INK_VIEWBOX_H + '">');
    out.push('  <rect width="100%" height="100%" fill="#FAF9F6"/>');

    if (strokes && strokes.length > 0) {
        for (var i = 0; i < strokes.length; i++) {
            var s = strokes[i];
            if (!s || !s.points || s.points.length === 0) continue;
            var dParts = [];
            var p0 = s.points[0];
            dParts.push("M " + round1(p0.x) + " " + round1(p0.y));
            if (s.points.length === 1) {
                dParts.push("L " + round1(p0.x + 0.4) + " " + round1(p0.y + 0.4));
            } else {
                for (var j = 1; j < s.points.length; j++) {
                    dParts.push("L " + round1(s.points[j].x) + " " + round1(s.points[j].y));
                }
            }
            var tool = s.tool || "pen";
            var color = s.color || "#141414";
            var width = round1(s.width || 2.6);
            var opacity = (typeof s.opacity === "number") ? s.opacity : 1;
            out.push('  <path data-tool="' + tool + '" stroke="' + color + '" stroke-width="' + width + '" stroke-opacity="' + opacity + '" fill="none" stroke-linecap="round" stroke-linejoin="round" d="' + dParts.join(" ") + '"/>');
        }
    }

    out.push("</svg>\n");
    return out.join("\n");
}

/**
 * Parses an SVG written by serializeStrokesToSvg back into a strokes array.
 */
function parseSvgToStrokes(svgText) {
    var strokes = [];
    if (!svgText || typeof svgText !== "string") return strokes;

    var pathRegex = /<path\s+([^>]+?)\/?\s*>/g;
    var match;
    while ((match = pathRegex.exec(svgText)) !== null) {
        var attrs = match[1];
        var toolM = /data-tool="([^"]+)"/.exec(attrs);
        var strokeM = /stroke="([^"]+)"/.exec(attrs);
        var widthM = /stroke-width="([^"]+)"/.exec(attrs);
        var opacityM = /stroke-opacity="([^"]+)"/.exec(attrs);
        var dM = /\bd="([^"]+)"/.exec(attrs);
        if (!dM) continue;

        var points = [];
        var tokens = dM[1].trim().split(/\s+/);
        for (var t = 0; t < tokens.length; t++) {
            var tok = tokens[t];
            if (tok === "M" || tok === "L") {
                var x = parseFloat(tokens[t + 1]);
                var y = parseFloat(tokens[t + 2]);
                if (!isNaN(x) && !isNaN(y)) {
                    points.push({ x: x, y: y });
                }
                t += 2;
            }
        }
        if (points.length > 0) {
            strokes.push({
                tool: toolM ? toolM[1] : "pen",
                color: strokeM ? strokeM[1] : "#141414",
                width: widthM ? parseFloat(widthM[1]) : 2.6,
                opacity: opacityM ? parseFloat(opacityM[1]) : 1.0,
                points: points
            });
        }
    }
    return strokes;
}

// -----------------------------------------------------------------------------
// Local File I/O via Qt QML XMLHttpRequest (file:// GET & PUT)
// -----------------------------------------------------------------------------

function yearFileUri(year) {
    return BASE_DIR_URI + "/" + year + ".md";
}

function inkFileUri(dateStr) {
    return INK_DIR_URI + "/" + dateStr + ".svg";
}

function readLocalFile(fileUri, callback) {
    try {
        var xhr = new XMLHttpRequest();
        var settled = false;
        xhr.onreadystatechange = function() {
            if (xhr.readyState === 4 && !settled) {
                settled = true;
                if (xhr.status === 200 || xhr.status === 0) {
                    callback(null, xhr.responseText || "");
                } else {
                    callback(null, "");
                }
            }
        };
        xhr.open("GET", fileUri);
        xhr.send();
    } catch (e) {
        callback(e, "");
    }
}

function writeLocalFile(fileUri, content, callback) {
    try {
        var xhr = new XMLHttpRequest();
        var settled = false;
        xhr.onreadystatechange = function() {
            if (xhr.readyState === 4 && !settled) {
                settled = true;
                if (xhr.status === 200 || xhr.status === 201 || xhr.status === 204 || xhr.status === 0) {
                    verifyLocalFileWrite(fileUri, content.length, callback);
                } else {
                    if (callback) callback(false);
                }
            }
        };
        xhr.open("PUT", fileUri);
        xhr.send(content);
    } catch (e) {
        if (callback) callback(false);
    }
}

function verifyLocalFileWrite(fileUri, expectedLen, callback) {
    try {
        var rxhr = new XMLHttpRequest();
        var settled = false;
        rxhr.onreadystatechange = function() {
            if (rxhr.readyState === 4 && !settled) {
                settled = true;
                var ok = (rxhr.status === 200 || rxhr.status === 0) &&
                         typeof rxhr.responseText === "string" &&
                         rxhr.responseText.length >= Math.max(0, expectedLen - 2);
                if (callback) callback(ok);
            }
        };
        rxhr.open("GET", fileUri);
        rxhr.send();
    } catch (e) {
        if (callback) callback(false);
    }
}

function loadYear(year, callback) {
    readLocalFile(yearFileUri(year), function(err, text) {
        var parsed = parseYearMarkdown(year, text);
        callback(err, parsed);
    });
}

function saveYear(yearData, callback) {
    var content = serializeYearMarkdown(yearData);
    writeLocalFile(yearFileUri(yearData.year), content, function(ok) {
        if (callback) callback(ok, content);
    });
}

function loadInk(dateStr, callback) {
    readLocalFile(inkFileUri(dateStr), function(err, text) {
        var strokes = parseSvgToStrokes(text);
        callback(err, strokes);
    });
}

function saveInk(dateStr, strokes, callback) {
    var svg = serializeStrokesToSvg(strokes);
    writeLocalFile(inkFileUri(dateStr), svg, function(ok) {
        if (callback) callback(ok, svg);
    });
}
