const fs = require("fs");
const vm = require("vm");
const assert = require("assert");
const path = require("path");

const code = fs.readFileSync(path.join(__dirname, "../src/CalendarStore.js"), "utf8");
const sandbox = { console };
vm.createContext(sandbox);
vm.runInContext(code, sandbox);

const Store = sandbox;

// 1. Date & Calendar Math
assert.strictEqual(Store.formatIsoDate(2026, 1, 5), "2026-01-05");
assert.strictEqual(Store.addDays("2026-01-31", 1), "2026-02-01");
assert.strictEqual(Store.addDays("2024-02-28", 1), "2024-02-29"); // Leap year
assert.strictEqual(Store.formatHumanDate("2026-01-05"), "Mon, Jan 5, 2026");
assert.strictEqual(Store.formatHumanDate("2026-12-04"), "Fri, Dec 4, 2026");
assert.strictEqual(Store.formatShortRange("2026-01-05", "2026-01-15"), "Jan 5–15");
assert.strictEqual(Store.formatShortRange("2026-01-28", "2026-02-03"), "Jan 28–Feb 3");

// January 2026 starts on Thursday (Mon-start offset = 3)
const jan2026 = Store.buildMonthCells(2026, 0, true, false);
assert.strictEqual(jan2026.monthName, "January");
assert.strictEqual(jan2026.cells[3].day, 1);
assert.strictEqual(jan2026.cells[3].dateStr, "2026-01-01");
assert.strictEqual(jan2026.cells[7].day, 5); // Mon Jan 5 -> col 0
assert.strictEqual(jan2026.cells[7].col, 0);

// 2. Markdown Parse + Lossless Serialize
const sampleMd = `# 2026
<!-- rm:folder=folder-uuid-2026 -->

## Ranges
- 2026-01-05..2026-01-15 [blue] SFO Trip
- 2026-03-20..2026-03-24 [amber] Conf
- 2026-06-10..2026-06-18 [sage] Vacation

## Goals
Read 24 books this year.

## 2026-01-05
Flight UA 889 at 09:15
- [x] Passport & charger
- [ ] Airport pickup

![Ink](ink/2026-01-05.svg)
<!-- rm:notebook=abc123-def456 -->

## 2026-12-04
- [ ] Review calendar layout
> Dinner with team at 19:30
`;

const parsed = Store.parseYearMarkdown(2026, sampleMd);
assert.strictEqual(parsed.ranges.length, 3);
assert.strictEqual(parsed.ranges[0].start, "2026-01-05");
assert.strictEqual(parsed.ranges[0].end, "2026-01-15");
assert.strictEqual(parsed.ranges[0].color, "blue");
assert.strictEqual(parsed.ranges[0].label, "SFO Trip");
assert.strictEqual(parsed.extraSections.length, 1);
assert.strictEqual(parsed.extraSections[0].heading, "Goals");
assert.strictEqual(parsed.notes["2026-01-05"].hasInk, true);
assert.strictEqual(parsed.notes["2026-01-05"].notebookId, "abc123-def456");
assert.ok(!parsed.notes["2026-01-05"].text.includes("![Ink]"));
assert.ok(!parsed.notes["2026-01-05"].text.includes("rm:notebook"));

// Round-trip serialization preserves ranges, extraSections, ink, and notebook metadata
const serialized = Store.serializeYearMarkdown(parsed);
const reparsed = Store.parseYearMarkdown(2026, serialized);
assert.deepStrictEqual(reparsed.ranges.map(r => [r.start, r.end, r.color, r.label]),
                       parsed.ranges.map(r => [r.start, r.end, r.color, r.label]));
assert.strictEqual(parsed.folderId, "folder-uuid-2026");
assert.strictEqual(reparsed.folderId, "folder-uuid-2026");
assert.deepStrictEqual(reparsed.notes, parsed.notes);
assert.deepStrictEqual(reparsed.extraSections, parsed.extraSections);

// 3. Note Analysis & Ribbon Geometry
const meta = Store.analyzeNote(parsed.notes["2026-01-05"]);
assert.strictEqual(meta.hasContent, true);
assert.strictEqual(meta.hasInk, true);
assert.strictEqual(meta.openTasks, 1);
assert.strictEqual(meta.doneTasks, 1);
assert.strictEqual(meta.previewLines.length, 2);

const rInfoStart = Store.getCellRangeInfo(parsed, "2026-01-05", 0, 0);
assert.strictEqual(rInfoStart.isStart, true);
assert.strictEqual(rInfoStart.isLeftCap, true);
assert.strictEqual(rInfoStart.isRightCap, false);

const rInfoMid = Store.getCellRangeInfo(parsed, "2026-01-08", 3, 0);
assert.strictEqual(rInfoMid.isLeftCap, false);
assert.strictEqual(rInfoMid.isRightCap, false);

const rInfoEnd = Store.getCellRangeInfo(parsed, "2026-01-15", 3, 0);
assert.strictEqual(rInfoEnd.isEnd, true);
assert.strictEqual(rInfoEnd.isRightCap, true);

// 4. Interactive Checkboxes
const blocks = Store.parsePreviewBlocks(parsed.notes["2026-01-05"].text);
assert.strictEqual(blocks.filter(b => b.type === "checkbox").length, 2);
const toggled = Store.toggleCheckboxAtIndex(parsed.notes["2026-01-05"].text, 1);
assert.ok(toggled.includes("- [x] Airport pickup"));

// 5. Instant Full-Year Search
const searchRes = Store.searchYear(parsed, "sfo");
assert.strictEqual(searchRes.matchedDates["2026-01-05"], true);
assert.strictEqual(searchRes.matchedDates["2026-01-15"], true);
assert.strictEqual(searchRes.items.length, 1);

const noteSearch = Store.searchYear(parsed, "dinner");
assert.strictEqual(noteSearch.matchedDates["2026-12-04"], true);
assert.strictEqual(noteSearch.items[0].kind, "note");

// 6. SVG Ink Serialization & Parsing
const strokes = [
    { tool: "pen", color: "#141414", width: 2.6, opacity: 1.0, points: [{ x: 10, y: 20 }, { x: 45.5, y: 80.2 }] },
    { tool: "highlighter", color: "#D5E5F5", width: 16, opacity: 0.45, points: [{ x: 100, y: 200 }, { x: 300, y: 200 }] }
];
const svg = Store.serializeStrokesToSvg(strokes);
assert.ok(svg.includes('viewBox="0 0 800 1000"'));
const parsedStrokes = Store.parseSvgToStrokes(svg);
assert.strictEqual(parsedStrokes.length, 2);
assert.strictEqual(parsedStrokes[0].color, "#141414");
assert.strictEqual(parsedStrokes[0].points.length, 2);
assert.strictEqual(parsedStrokes[1].tool, "highlighter");
assert.strictEqual(parsedStrokes[1].opacity, 0.45);

console.log("ALL CalendarStore.js TESTS PASSED!");
