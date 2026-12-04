import QtQuick 2.15
import "CalendarStore.js" as Store

// =============================================================================
// CalendarApp.qml — Minimal Markdown & Ink Calendar for reMarkable Paper Pro
//
// Features:
//   - Year-at-a-Glance static 3x4 (portrait) / 4x3 (landscape) grid
//   - Multi-day pastel Gallery 3 color span markups (## Ranges in YYYY.md)
//   - Zoomed Hobonichi/Muji-style Month view with inline Markdown previews
//   - Slide-over Day Note Sheet: Preview (1-tap checkboxes) | Edit | Ink (SVG)
//   - Instant full-year search across notes and range labels
//   - Optional native reMarkable notebook launch callback
// =============================================================================
Item {
    id: root
    anchors.fill: parent
    visible: false
    // Stay below xochitl VirtualKeyboard (z: 10000) so on-screen keyboard works
    z: 5000

    // Theme tokens (Paper Pro Gallery 3 Matte E-Ink — crisp pure ink & vivid pigments)
    readonly property color colPaper: "#FAF9F6"
    readonly property color colWhite: "#FFFFFF"
    readonly property color colInk: "#000000"
    readonly property color colInkSub: "#45433E"
    readonly property color colInkMuted: "#76736B"
    readonly property color colBorder: "#CFCBC2"
    readonly property color colPillBg: "#EDEAE2"
    readonly property color colSapphire: "#0052CC"
    readonly property color colTerracotta: "#D9381E"

    // Layout / Keyboard metrics
    readonly property bool isLandscape: width > height
    readonly property real keyboardHeight: (Qt.inputMethod && Qt.inputMethod.visible && Qt.inputMethod.keyboardRectangle)
                                           ? Qt.inputMethod.keyboardRectangle.height
                                           : 0

    // Calendar navigation state
    property int currentYear: new Date().getFullYear()
    property int currentMonth: new Date().getMonth() // 0..11
    property string viewMode: "year"                 // "year" | "month"
    property bool mondayStart: true

    // Loaded year data (bumped via dataVersion to refresh bindings cleanly)
    property var yearData: Store.createEmptyYearData(new Date().getFullYear())
    property int dataVersion: 0

    // Day Note Sheet state
    property bool daySheetOpen: false
    property string selectedDate: ""
    property string dayTab: "preview"                // "preview" | "edit" | "ink"
    property string editorDraft: ""
    property bool syncingEditor: false
    property bool isDirtyText: false
    property bool isDirtyInk: false
    property string saveStatus: ""
    property bool confirmClearInk: false
    property var currentInkStrokes: []
    property bool inkLoadedForDate: false

    // Range Markup ("Mark" / "Unmark") mode state
    property bool markMode: false
    property bool unmarkMode: false
    property string markColor: "blue"
    property string markStartDate: ""
    property string markEndDate: ""
    property string markLabel: ""

    // Search state
    property bool searchOpen: false
    property string searchQuery: ""
    property var searchResults: ({ matchedDates: {}, items: [] })

    // Toast notification
    property string toastText: ""

    signal closed()

    // -------------------------------------------------------------------------
    // Public API (called by rmCalendar.qmd sidebar hook)
    // -------------------------------------------------------------------------

    function openCalendar() {
        visible = true;
        dismissKeyboard();
        loadCurrentYear();
    }

    function closeCalendar() {
        flushPendingSaves();
        dismissKeyboard();
        daySheetOpen = false;
        markMode = false;
        searchOpen = false;
        visible = false;
        closed();
    }

    // -------------------------------------------------------------------------
    // Data Lifecycle & Persistence
    // -------------------------------------------------------------------------

    function showToast(msg) {
        toastText = msg;
        toastTimer.restart();
    }

    function dismissKeyboard() {
        if (Qt.inputMethod) Qt.inputMethod.hide();
        root.forceActiveFocus();
    }

    function loadCurrentYear(onDone) {
        var yr = currentYear;
        Store.loadYear(yr, function(err, parsed) {
            if (yr !== currentYear) return;
            yearData = parsed || Store.createEmptyYearData(yr);
            dataVersion++;
            refreshSearch();
            if (daySheetOpen && selectedDate) {
                syncDaySheetFromYearData();
            }
            if (onDone) onDone();
        });
    }

    function persistYearData(statusLabel) {
        saveStatus = "Saving...";
        Store.saveYear(yearData, function(ok) {
            saveStatus = ok ? (statusLabel || "Saved ✓") : "Save failed";
            dataVersion++;
            refreshSearch();
        });
    }

    function switchYear(newYear) {
        if (newYear === currentYear) return;
        flushPendingSaves();
        daySheetOpen = false;
        cancelMarkMode();
        currentYear = newYear;
        loadCurrentYear();
    }

    function jumpToToday() {
        var today = Store.todayIso();
        var p = Store.parseIsoDate(today);
        if (!p) return;
        if (p.year !== currentYear) {
            switchYear(p.year);
        }
        currentMonth = p.month - 1;
        if (!markMode) {
            openDay(today);
        }
    }

    function flushPendingSaves() {
        if (textSaveTimer.running) {
            textSaveTimer.stop();
        }
        if (inkSaveTimer.running) {
            inkSaveTimer.stop();
        }
        if (isDirtyText && selectedDate) {
            commitTextDraftNow();
        }
        if (isDirtyInk && selectedDate) {
            commitInkNow();
        }
    }

    function ensureNoteEntry(dateStr) {
        if (!yearData.notes) yearData.notes = {};
        if (!yearData.notes[dateStr]) {
            yearData.notes[dateStr] = { text: "", hasInk: false, notebookId: "" };
        }
        return yearData.notes[dateStr];
    }

    function pruneIfEmpty(dateStr) {
        var n = yearData.notes && yearData.notes[dateStr];
        if (!n) return;
        if ((!n.text || !n.text.trim()) && !n.hasInk && !n.notebookId) {
            delete yearData.notes[dateStr];
        }
    }

    function commitTextDraftNow() {
        if (!selectedDate) return;
        var entry = ensureNoteEntry(selectedDate);
        entry.text = editorDraft.replace(/\r\n/g, "\n").replace(/\n+$/, "");
        pruneIfEmpty(selectedDate);
        isDirtyText = false;
        persistYearData("Saved ✓");
    }

    function commitInkNow() {
        if (!selectedDate) return;
        var dateKey = selectedDate;
        var strokesCopy = currentInkStrokes ? currentInkStrokes.slice() : [];
        var hasStrokes = strokesCopy.length > 0;
        isDirtyInk = false;
        saveStatus = "Saving ink...";

        Store.saveInk(dateKey, strokesCopy, function(ok) {
            var entry = ensureNoteEntry(dateKey);
            entry.hasInk = hasStrokes;
            pruneIfEmpty(dateKey);
            persistYearData(ok ? "Saved ✓" : "Ink save err");
        });
    }

    // -------------------------------------------------------------------------
    // Day Sheet Navigation & Actions
    // -------------------------------------------------------------------------

    function syncDaySheetFromYearData() {
        var n = (yearData.notes && yearData.notes[selectedDate]) || null;
        editorDraft = n ? (n.text || "") : "";
        syncingEditor = true;
        mdEditor.text = editorDraft;
        syncingEditor = false;
        isDirtyText = false;
        confirmClearInk = false;
        saveStatus = "";
    }

    function loadInkForSelectedDate() {
        var dateKey = selectedDate;
        inkLoadedForDate = false;
        currentInkStrokes = [];
        inkCanvasItem.loadStrokes([]);
        Store.loadInk(dateKey, function(err, strokes) {
            if (dateKey !== selectedDate) return;
            currentInkStrokes = strokes || [];
            inkLoadedForDate = true;
            inkCanvasItem.loadStrokes(currentInkStrokes);
        });
    }

    function openDay(dateStr) {
        if (!dateStr) return;

        // If Mark mode is active, tapping a date sets start/end range instead
        if (markMode) {
            handleMarkDateTap(dateStr);
            return;
        }

        flushPendingSaves();
        dismissKeyboard();

        var p = Store.parseIsoDate(dateStr);
        if (p && p.year !== currentYear) {
            currentYear = p.year;
            selectedDate = dateStr;
            daySheetOpen = true;
            loadCurrentYear(function() {
                chooseInitialDayTab();
            });
            return;
        }

        selectedDate = dateStr;
        syncDaySheetFromYearData();
        daySheetOpen = true;
        chooseInitialDayTab();
    }

    function chooseInitialDayTab() {
        var n = (yearData.notes && yearData.notes[selectedDate]) || null;
        if (n && n.hasInk && (!n.text || !n.text.trim())) {
            dayTab = "ink";
            loadInkForSelectedDate();
        } else if (n && n.text && n.text.trim().length > 0) {
            dayTab = "preview";
        } else {
            dayTab = "preview";
        }
    }

    function stepDay(delta) {
        if (!selectedDate) return;
        var next = Store.addDays(selectedDate, delta);
        openDay(next);
    }

    function switchDayTab(tabName) {
        if (tabName === dayTab) return;
        flushPendingSaves();
        if (tabName !== "edit") {
            dismissKeyboard();
        }
        dayTab = tabName;
        confirmClearInk = false;

        if (tabName === "ink") {
            loadInkForSelectedDate();
        } else if (tabName === "edit") {
            focusEditorAtEnd();
        }
    }

    function focusEditorAtEnd() {
        mdEditor.forceActiveFocus();
        mdEditor.cursorPosition = mdEditor.text.length;
        if (Qt.inputMethod) Qt.inputMethod.show();
    }

    function insertMarkdownSnippet(snippet, prefixNewLine) {
        var cur = mdEditor.text || "";
        var pos = mdEditor.cursorPosition;
        if (pos < 0 || pos > cur.length) pos = cur.length;

        var before = cur.slice(0, pos);
        var after = cur.slice(pos);
        var lead = "";
        if (prefixNewLine && before.length > 0 && before.charAt(before.length - 1) !== "\n") {
            lead = "\n";
        }
        var inserted = lead + snippet;
        mdEditor.text = before + inserted + after;
        var cursorOffset = (snippet === "****") ? (inserted.length - 2) : inserted.length;
        mdEditor.cursorPosition = before.length + cursorOffset;
        mdEditor.forceActiveFocus();
    }

    function startQuickTask() {
        switchDayTab("edit");
        insertMarkdownSnippet("- [ ] ", true);
    }

    function toggleCheckbox(cbIndex) {
        if (!selectedDate) return;
        editorDraft = Store.toggleCheckboxAtIndex(editorDraft, cbIndex);
        syncingEditor = true;
        mdEditor.text = editorDraft;
        syncingEditor = false;
        isDirtyText = true;
        commitTextDraftNow();
    }

    // -------------------------------------------------------------------------
    // Multi-Day Range Markup ("Mark") Actions
    // -------------------------------------------------------------------------

    function toggleMarkMode() {
        if (markMode) {
            cancelMarkMode();
        } else {
            flushPendingSaves();
            daySheetOpen = false;
            searchOpen = false;
            markMode = true;
            unmarkMode = false;
            markStartDate = "";
            markEndDate = "";
            markLabel = "";
            markLabelInput.text = "";
        }
    }

    function startRangeFromSelectedDate() {
        var start = selectedDate;
        flushPendingSaves();
        daySheetOpen = false;
        markMode = true;
        unmarkMode = false;
        markStartDate = start;
        markEndDate = "";
        markLabel = "";
        markLabelInput.text = "";
        showToast("Tap end date to highlight span");
    }

    function cancelMarkMode() {
        dismissKeyboard();
        markMode = false;
        unmarkMode = false;
        markStartDate = "";
        markEndDate = "";
        markLabel = "";
        markLabelInput.text = "";
    }

    function unmarkDate(dateStr) {
        if (!yearData.ranges || yearData.ranges.length === 0) {
            showToast("No marked spans to remove");
            return;
        }
        var kept = [];
        var removed = [];
        for (var i = 0; i < yearData.ranges.length; i++) {
            var r = yearData.ranges[i];
            if (dateStr >= r.start && dateStr <= r.end) {
                removed.push(r);
            } else {
                kept.push(r);
            }
        }
        if (removed.length === 0) {
            showToast("Date is not marked");
            return;
        }
        yearData.ranges = kept;
        persistYearData("Unmarked ✓");
        var first = removed[0];
        var desc = Store.formatShortRange(first.start, first.end) + (first.label ? (" " + first.label) : "");
        showToast("Unmarked " + desc);
    }

    function handleMarkDateTap(dateStr) {
        if (unmarkMode) {
            unmarkDate(dateStr);
            return;
        }
        if (!markStartDate) {
            markStartDate = dateStr;
            markEndDate = "";
        } else if (!markEndDate) {
            if (dateStr < markStartDate) {
                markEndDate = markStartDate;
                markStartDate = dateStr;
            } else {
                markEndDate = dateStr;
            }
        } else {
            // Start a fresh selection
            markStartDate = dateStr;
            markEndDate = "";
        }
    }

    function saveMarkedRange() {
        if (!markStartDate) return;
        var s = markStartDate;
        var e = markEndDate || markStartDate;
        if (e < s) {
            var tmp = s; s = e; e = tmp;
        }
        if (!yearData.ranges) yearData.ranges = [];
        yearData.ranges.push({
            id: "r_" + Date.now(),
            start: s,
            end: e,
            color: markColor,
            label: (markLabel || "").trim()
        });
        cancelMarkMode();
        persistYearData("Marked ✓");
        showToast("Marked " + Store.formatShortRange(s, e));
    }

    function deleteRangeById(rangeId) {
        if (!yearData.ranges) return;
        var kept = [];
        for (var i = 0; i < yearData.ranges.length; i++) {
            if (yearData.ranges[i].id !== rangeId) {
                kept.push(yearData.ranges[i]);
            }
        }
        yearData.ranges = kept;
        persistYearData("Removed ✓");
    }

    function isInMarkPreview(dateStr) {
        if (!markMode || !markStartDate || !dateStr) return false;
        if (!markEndDate) return dateStr === markStartDate;
        return dateStr >= markStartDate && dateStr <= markEndDate;
    }

    // -------------------------------------------------------------------------
    // Search
    // -------------------------------------------------------------------------

    function refreshSearch() {
        if (!searchOpen || !searchQuery.trim()) {
            searchResults = { matchedDates: {}, items: [] };
        } else {
            searchResults = Store.searchYear(yearData, searchQuery);
        }
    }

    // -------------------------------------------------------------------------
    // Timers
    // -------------------------------------------------------------------------

    Timer {
        id: textSaveTimer
        interval: 650
        repeat: false
        onTriggered: root.commitTextDraftNow()
    }

    Timer {
        id: inkSaveTimer
        interval: 750
        repeat: false
        onTriggered: root.commitInkNow()
    }

    Timer {
        id: toastTimer
        interval: 2400
        repeat: false
        onTriggered: root.toastText = ""
    }

    // -------------------------------------------------------------------------
    // Full-Screen Paper Surface & Input Blocker
    // -------------------------------------------------------------------------

    Rectangle {
        anchors.fill: parent
        color: root.colPaper
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.dismissKeyboard()
    }

    // =========================================================================
    // MAIN COLUMN (Top Header + Optional Mark/Search Bar + Calendar + Legend)
    // =========================================================================
    Column {
        anchors.fill: parent
        spacing: 0

        // ---------------------------------------------------------------------
        // 1. SLIM TOP HEADER BAR
        // ---------------------------------------------------------------------
        Rectangle {
            id: topHeader
            width: parent.width
            height: 82
            color: root.colPaper

            // Left controls: Year/Month navigation
            Row {
                anchors.left: parent.left
                anchors.leftMargin: 32
                anchors.verticalCenter: parent.verticalCenter
                spacing: 14

                // Back to Year button (only in Month view)
                Rectangle {
                    visible: root.viewMode === "month"
                    width: 108
                    height: 44
                    radius: 22
                    color: root.colPaper
                    border.color: root.colInk
                    border.width: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "← Year"
                        color: root.colInk
                        font.pixelSize: 20
                        font.weight: Font.Medium
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            root.dismissKeyboard();
                            root.viewMode = "year";
                        }
                    }
                }

                // Previous year/month arrow
                Rectangle {
                    width: 44
                    height: 44
                    radius: 22
                    color: "transparent"
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.centerIn: parent
                        text: "‹"
                        color: root.colInk
                        font.pixelSize: 34
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            if (root.viewMode === "year") {
                                root.switchYear(root.currentYear - 1);
                            } else {
                                if (root.currentMonth === 0) {
                                    root.currentMonth = 11;
                                    root.switchYear(root.currentYear - 1);
                                } else {
                                    root.currentMonth--;
                                }
                            }
                        }
                    }
                }

                // Title (2026 or December 2026)
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.viewMode === "year"
                          ? String(root.currentYear)
                          : (Store.MONTH_NAMES[root.currentMonth] + " " + root.currentYear)
                    color: root.colInk
                    font.pixelSize: 34
                    font.bold: true
                }

                // Next year/month arrow
                Rectangle {
                    width: 44
                    height: 44
                    radius: 22
                    color: "transparent"
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        anchors.centerIn: parent
                        text: "›"
                        color: root.colInk
                        font.pixelSize: 34
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            if (root.viewMode === "year") {
                                root.switchYear(root.currentYear + 1);
                            } else {
                                if (root.currentMonth === 11) {
                                    root.currentMonth = 0;
                                    root.switchYear(root.currentYear + 1);
                                } else {
                                    root.currentMonth++;
                                }
                            }
                        }
                    }
                }
            }

            // Right controls: Mark | Today | Search | Close
            Row {
                anchors.right: parent.right
                anchors.rightMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 14

                // Mark (Range Highlighter) button
                Rectangle {
                    width: 112
                    height: 44
                    radius: 22
                    color: root.markMode ? root.colInk : root.colPaper
                    border.color: root.markMode ? root.colInk : root.colBorder
                    border.width: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: root.markMode ? "Marking" : "✎ Mark"
                        color: root.markMode ? root.colWhite : root.colInk
                        font.pixelSize: 19
                        font.weight: Font.Medium
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.toggleMarkMode()
                    }
                }

                // Today pill
                Rectangle {
                    width: 98
                    height: 44
                    radius: 22
                    color: root.colPaper
                    border.color: root.colBorder
                    border.width: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "Today"
                        color: root.colInk
                        font.pixelSize: 19
                        font.weight: Font.Medium
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.jumpToToday()
                    }
                }

                // Search button
                Rectangle {
                    width: 46
                    height: 44
                    radius: 22
                    color: root.searchOpen ? root.colInk : "transparent"
                    border.color: root.searchOpen ? root.colInk : "transparent"
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "⌕"
                        color: root.searchOpen ? root.colWhite : root.colInk
                        font.pixelSize: 30
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            root.searchOpen = !root.searchOpen;
                            if (root.searchOpen) {
                                root.cancelMarkMode();
                                searchInput.forceActiveFocus();
                                if (Qt.inputMethod) Qt.inputMethod.show();
                            } else {
                                searchInput.text = "";
                                root.searchQuery = "";
                                root.refreshSearch();
                                root.dismissKeyboard();
                            }
                        }
                    }
                }

                // Close button
                Rectangle {
                    width: 46
                    height: 44
                    radius: 22
                    color: "transparent"
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "×"
                        color: root.colInk
                        font.pixelSize: 34
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.closeCalendar()
                    }
                }
            }

            // Bottom hairline divider
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: root.colInk
                opacity: 0.25
            }
        }

        // ---------------------------------------------------------------------
        // 2. CONTEXTUAL MARK / UNMARK RANGE BAR (only visible in Mark mode)
        // ---------------------------------------------------------------------
        Rectangle {
            id: markBar
            width: parent.width
            height: root.markMode ? 84 : 0
            visible: root.markMode
            clip: true
            color: root.colWhite

            Row {
                anchors.left: parent.left
                anchors.leftMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 14

                // Color swatch picker (vivid RMPP Gallery 3 swatches)
                Repeater {
                    model: Store.RANGE_COLOR_ORDER
                    delegate: Rectangle {
                        property var meta: Store.getRangeColorMeta(modelData)
                        property bool isSelected: !root.unmarkMode && root.markColor === modelData
                        width: 40
                        height: 40
                        radius: 20
                        color: meta.fill
                        border.color: isSelected ? root.colInk : meta.dot
                        border.width: isSelected ? 3.5 : 1.5
                        anchors.verticalCenter: parent.verticalCenter

                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -4
                            onClicked: {
                                root.unmarkMode = false;
                                root.markColor = modelData;
                            }
                        }
                    }
                }

                // Unmark toggle button (1-tap removal of any marked date span!)
                Rectangle {
                    width: 118
                    height: 44
                    radius: 22
                    color: root.unmarkMode ? root.colTerracotta : root.colPaper
                    border.color: root.unmarkMode ? root.colTerracotta : root.colInk
                    border.width: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "✕ Unmark"
                        color: root.unmarkMode ? root.colWhite : root.colInk
                        font.pixelSize: 19
                        font.weight: Font.DemiBold
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            root.unmarkMode = !root.unmarkMode;
                            root.markStartDate = "";
                            root.markEndDate = "";
                            root.dismissKeyboard();
                        }
                    }
                }

                // Selection status text
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.unmarkMode
                          ? "Tap any highlighted date (or × below)"
                          : (!root.markStartDate
                             ? "Tap start date"
                             : (!root.markEndDate
                                ? (Store.formatShortRange(root.markStartDate, root.markStartDate) + " → tap end date")
                                : Store.formatShortRange(root.markStartDate, root.markEndDate)))
                    color: root.colInk
                    font.pixelSize: 21
                    font.weight: Font.Medium
                }

                // Optional short label input
                Rectangle {
                    visible: !root.unmarkMode && root.markStartDate.length > 0
                    width: 260
                    height: 46
                    radius: 8
                    color: root.colPaper
                    border.color: root.colInk
                    border.width: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    TextInput {
                        id: markLabelInput
                        anchors.fill: parent
                        anchors.margins: 10
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.colInk
                        font.pixelSize: 21
                        onTextChanged: root.markLabel = text
                    }
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        visible: markLabelInput.text.length === 0
                        text: "Label (e.g. SFO Trip)"
                        color: root.colInkMuted
                        font.pixelSize: 19
                    }
                }
            }

            Row {
                anchors.right: parent.right
                anchors.rightMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 12

                Rectangle {
                    visible: !root.unmarkMode && root.markStartDate.length > 0
                    width: 104
                    height: 46
                    radius: 23
                    color: root.colInk
                    Text {
                        anchors.centerIn: parent
                        text: "Apply"
                        color: root.colWhite
                        font.pixelSize: 20
                        font.weight: Font.DemiBold
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.saveMarkedRange()
                    }
                }

                Rectangle {
                    width: 96
                    height: 46
                    radius: 23
                    color: root.colPaper
                    border.color: root.colInk
                    border.width: 1.5
                    Text {
                        anchors.centerIn: parent
                        text: "Done"
                        color: root.colInk
                        font.pixelSize: 19
                        font.weight: Font.Medium
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.cancelMarkMode()
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: root.colBorder
            }
        }

        // ---------------------------------------------------------------------
        // 3. CONTEXTUAL SEARCH BAR (only visible when Search is open)
        // ---------------------------------------------------------------------
        Rectangle {
            id: searchBar
            width: parent.width
            height: root.searchOpen ? (root.searchResults.items.length > 0 ? 220 : 72) : 0
            visible: root.searchOpen
            clip: true
            color: root.colWhite

            Column {
                anchors.fill: parent
                anchors.margins: 14
                spacing: 10

                Rectangle {
                    width: parent.width
                    height: 44
                    radius: 8
                    color: root.colPaper
                    border.color: root.colInk
                    border.width: 1.2

                    TextInput {
                        id: searchInput
                        anchors.fill: parent
                        anchors.leftMargin: 14
                        anchors.rightMargin: 60
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.colInk
                        font.pixelSize: 20
                        onTextChanged: {
                            root.searchQuery = text;
                            root.refreshSearch();
                        }
                    }
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchInput.text.length === 0
                        text: "Search notes & marked spans in " + root.currentYear + "..."
                        color: root.colInkMuted
                        font.pixelSize: 19
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchInput.text.length > 0
                        text: "Clear"
                        color: root.colInkSub
                        font.pixelSize: 17
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                searchInput.text = "";
                                root.searchQuery = "";
                                root.refreshSearch();
                            }
                        }
                    }
                }

                // Compact clickable search results
                Flickable {
                    visible: root.searchResults.items.length > 0
                    width: parent.width
                    height: 136
                    contentHeight: searchResultsCol.height
                    clip: true

                    Column {
                        id: searchResultsCol
                        width: parent.width
                        spacing: 6

                        Repeater {
                            model: root.searchResults.items
                            delegate: Rectangle {
                                width: searchResultsCol.width
                                height: 40
                                radius: 6
                                color: root.colPaper
                                border.color: root.colBorder
                                border.width: 1

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 12
                                    spacing: 10

                                    Rectangle {
                                        width: 10
                                        height: 10
                                        radius: 5
                                        color: modelData.color
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Text {
                                        text: modelData.title
                                        color: root.colInk
                                        font.pixelSize: 17
                                        font.bold: true
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Text {
                                        text: modelData.snippet
                                        color: root.colInkSub
                                        font.pixelSize: 17
                                        elide: Text.ElideRight
                                        width: parent.width - 220
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        root.searchOpen = false;
                                        root.dismissKeyboard();
                                        root.openDay(modelData.dateStr);
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: root.colBorder
            }
        }

        // ---------------------------------------------------------------------
        // 4. MAIN CALENDAR AREA (Year Grid OR Zoomed Month Grid)
        // ---------------------------------------------------------------------
        Item {
            id: calendarBody
            width: parent.width
            height: parent.height - topHeader.height - markBar.height - searchBar.height - legendBar.height

            // =================================================================
            // VIEW A: YEAR-AT-A-GLANCE STATIC 12-MONTH GRID (Zero Scroll!)
            // Tuned for Paper Pro 1620x2160 (229 PPI) high legibility
            // =================================================================
            Grid {
                id: yearGrid
                visible: root.viewMode === "year"
                anchors.fill: parent
                anchors.leftMargin: 24
                anchors.rightMargin: 24
                anchors.topMargin: 14
                anchors.bottomMargin: 10
                columns: root.isLandscape ? 4 : 3
                rows: root.isLandscape ? 3 : 4
                columnSpacing: 22
                rowSpacing: 14

                readonly property real cellBlockW: (width - columnSpacing * (columns - 1)) / columns
                readonly property real cellBlockH: (height - rowSpacing * (rows - 1)) / rows

                Repeater {
                    model: 12
                    delegate: Item {
                        id: monthCard
                        property int mIndex: index
                        property var monthModel: {
                            var _v = root.dataVersion;
                            return Store.buildMonthCells(root.currentYear, mIndex, root.mondayStart, false);
                        }
                        width: yearGrid.cellBlockW
                        height: yearGrid.cellBlockH

                        Column {
                            anchors.fill: parent
                            spacing: 4

                            // Month title (tap to zoom into Month View!)
                            Item {
                                width: parent.width
                                height: 42
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: monthCard.monthModel.monthName
                                    color: root.colInk
                                    font.pixelSize: 32
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        if (!root.markMode) {
                                            root.currentMonth = monthCard.mIndex;
                                            root.viewMode = "month";
                                        }
                                    }
                                }
                            }

                            // Weekday header row (M T W T F S S) — high contrast for E-Ink
                            Row {
                                width: parent.width
                                height: 30
                                Repeater {
                                    model: Store.weekdayHeaders(root.mondayStart)
                                    delegate: Item {
                                        width: monthCard.width / 7
                                        height: 30
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData
                                            color: root.colInkSub
                                            font.pixelSize: 22
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }
                            }

                            // 5 or 6 week rows of dates
                            Grid {
                                id: miniDayGrid
                                width: parent.width
                                height: parent.height - 80
                                columns: 7
                                rows: 6

                                readonly property real dayW: width / 7
                                readonly property real dayH: height / 6
                                readonly property int dayFontSize: Math.max(22, Math.min(30, Math.round(Math.min(dayW, dayH) * 0.45)))
                                readonly property real pillHeight: Math.min(dayH - 6, 46)

                                Repeater {
                                    model: monthCard.monthModel.cells
                                    delegate: Item {
                                        id: miniCell
                                        width: miniDayGrid.dayW
                                        height: miniDayGrid.dayH

                                        property var cellData: modelData
                                        property var rangeInfo: {
                                            var _v = root.dataVersion;
                                            return cellData.inMonth
                                                ? Store.getCellRangeInfo(root.yearData, cellData.dateStr, cellData.col, monthCard.mIndex)
                                                : null;
                                        }
                                        property var noteMeta: {
                                            var _v = root.dataVersion;
                                            return (cellData.inMonth && root.yearData.notes && root.yearData.notes[cellData.dateStr])
                                                ? Store.analyzeNote(root.yearData.notes[cellData.dateStr])
                                                : null;
                                        }
                                        property bool isMarkSel: cellData.inMonth && root.isInMarkPreview(cellData.dateStr)
                                        property bool isSearchHit: cellData.inMonth && !!root.searchResults.matchedDates[cellData.dateStr]

                                        // Continuous Multi-Day Vivid RMPP Gallery 3 Ribbon
                                        Item {
                                            visible: miniCell.rangeInfo !== null
                                            anchors.verticalCenter: parent.verticalCenter
                                            height: miniDayGrid.pillHeight
                                            x: (miniCell.rangeInfo && miniCell.rangeInfo.isLeftCap) ? 2 : 0
                                            width: parent.width
                                                   - ((miniCell.rangeInfo && miniCell.rangeInfo.isLeftCap) ? 2 : 0)
                                                   - ((miniCell.rangeInfo && miniCell.rangeInfo.isRightCap) ? 2 : 0)

                                            // Rounded cap layer
                                            Rectangle {
                                                anchors.fill: parent
                                                radius: height / 2
                                                color: miniCell.rangeInfo ? miniCell.rangeInfo.fill : "transparent"
                                            }
                                            // Square-off left edge if continuing from previous cell
                                            Rectangle {
                                                visible: miniCell.rangeInfo && !miniCell.rangeInfo.isLeftCap
                                                anchors.left: parent.left
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                width: parent.radius + 2
                                                color: miniCell.rangeInfo ? miniCell.rangeInfo.fill : "transparent"
                                            }
                                            // Square-off right edge if continuing to next cell
                                            Rectangle {
                                                visible: miniCell.rangeInfo && !miniCell.rangeInfo.isRightCap
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                width: parent.radius + 2
                                                color: miniCell.rangeInfo ? miniCell.rangeInfo.fill : "transparent"
                                            }
                                        }

                                        // Mark Mode active selection preview highlight
                                        Rectangle {
                                            visible: miniCell.isMarkSel
                                            anchors.centerIn: parent
                                            width: Math.min(parent.width - 2, miniDayGrid.pillHeight + 2)
                                            height: miniDayGrid.pillHeight + 2
                                            radius: height / 2
                                            color: Store.getRangeColorMeta(root.markColor).fill
                                            border.color: root.colInk
                                            border.width: 2.5
                                        }

                                        // Search match highlight ring
                                        Rectangle {
                                            visible: miniCell.isSearchHit && !cellData.isToday
                                            anchors.centerIn: parent
                                            width: Math.min(parent.width - 4, miniDayGrid.pillHeight)
                                            height: miniDayGrid.pillHeight
                                            radius: height / 2
                                            color: "transparent"
                                            border.color: root.colSapphire
                                            border.width: 2.5
                                        }

                                        // Today solid black circle
                                        Rectangle {
                                            visible: cellData.isToday
                                            anchors.centerIn: parent
                                            width: Math.min(parent.width - 4, miniDayGrid.pillHeight)
                                            height: miniDayGrid.pillHeight
                                            radius: height / 2
                                            color: root.colInk
                                        }

                                        // Day numeral — large, crisp, high-contrast E-Ink
                                        Text {
                                            visible: cellData.inMonth
                                            anchors.centerIn: parent
                                            text: cellData.day > 0 ? String(cellData.day) : ""
                                            color: cellData.isToday ? root.colWhite : root.colInk
                                            font.pixelSize: miniDayGrid.dayFontSize
                                            font.weight: (cellData.isToday || (miniCell.noteMeta && miniCell.noteMeta.hasContent) || miniCell.rangeInfo !== null)
                                                         ? Font.DemiBold : Font.Normal
                                        }

                                        // Vivid note/task/ink indicator dot beneath numeral
                                        Rectangle {
                                            visible: cellData.inMonth && miniCell.noteMeta && miniCell.noteMeta.hasContent && !cellData.isToday
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            anchors.bottom: parent.bottom
                                            anchors.bottomMargin: 2
                                            width: 8
                                            height: 8
                                            radius: 4
                                            color: (miniCell.noteMeta && miniCell.noteMeta.openTasks > 0)
                                                   ? root.colTerracotta
                                                   : root.colSapphire
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            enabled: cellData.inMonth
                                            onClicked: root.openDay(cellData.dateStr)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // =================================================================
            // VIEW B: ZOOMED MONTH VIEW (Hobonichi / Muji Planner Grid)
            // =================================================================
            Item {
                id: monthViewContainer
                visible: root.viewMode === "month"
                anchors.fill: parent
                anchors.leftMargin: 32
                anchors.rightMargin: 32
                anchors.topMargin: 16
                anchors.bottomMargin: 16

                property var monthData: {
                    var _v = root.dataVersion;
                    return Store.buildMonthCells(root.currentYear, root.currentMonth, root.mondayStart, true);
                }

                // Weekday Header Row (Mon .. Sun) — crisp & large for 229 PPI Paper Pro
                Row {
                    id: monthWeekdayRow
                    width: parent.width
                    height: 54
                    Repeater {
                        model: Store.weekdayHeadersShort(root.mondayStart)
                        delegate: Item {
                            width: monthWeekdayRow.width / 7
                            height: 54
                            Text {
                                anchors.centerIn: parent
                                text: modelData
                                color: root.colInk
                                font.pixelSize: 28
                                font.weight: Font.DemiBold
                            }
                        }
                    }
                }

                // Bordered Full-Height Month Grid
                Rectangle {
                    anchors.top: monthWeekdayRow.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    color: root.colPaper
                    border.color: root.colBorder
                    border.width: 1

                    Grid {
                        id: monthCellGrid
                        anchors.fill: parent
                        columns: 7
                        rows: monthViewContainer.monthData.rowCount

                        readonly property real cellW: width / 7
                        readonly property real cellH: height / rows

                        Repeater {
                            model: monthViewContainer.monthData.cells
                            delegate: Rectangle {
                                id: mCell
                                width: monthCellGrid.cellW
                                height: monthCellGrid.cellH
                                color: cellObj.inMonth ? root.colPaper : "#F4F2EC"
                                border.color: root.colBorder
                                border.width: 0.5

                                property var cellObj: modelData
                                property var rInfo: {
                                    var _v = root.dataVersion;
                                    return cellObj.dateStr
                                        ? Store.getCellRangeInfo(root.yearData, cellObj.dateStr, cellObj.col, root.currentMonth)
                                        : null;
                                }
                                property var nMeta: {
                                    var _v = root.dataVersion;
                                    return (cellObj.dateStr && root.yearData.notes && root.yearData.notes[cellObj.dateStr])
                                        ? Store.analyzeNote(root.yearData.notes[cellObj.dateStr])
                                        : null;
                                }

                                // Mark mode highlight
                                Rectangle {
                                    anchors.fill: parent
                                    visible: root.isInMarkPreview(cellObj.dateStr)
                                    color: Store.getRangeColorMeta(root.markColor).fill
                                    opacity: 0.75
                                }

                                Column {
                                    anchors.fill: parent
                                    anchors.margins: 12
                                    spacing: 8

                                    // Top row: Date number + Ink indicator
                                    Item {
                                        width: parent.width
                                        height: 54

                                        Rectangle {
                                            width: 50
                                            height: 50
                                            radius: 25
                                            color: cellObj.isToday ? root.colInk : "transparent"
                                            Text {
                                                anchors.centerIn: parent
                                                text: String(cellObj.day)
                                                color: cellObj.isToday
                                                       ? root.colWhite
                                                       : (cellObj.inMonth ? root.colInk : root.colInkMuted)
                                                font.pixelSize: 32
                                                font.weight: cellObj.isToday ? Font.Bold : Font.DemiBold
                                            }
                                        }

                                        // Crisp pen badge if handwritten ink exists
                                        Text {
                                            visible: mCell.nMeta && mCell.nMeta.hasInk
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "✎"
                                            color: root.colSapphire
                                            font.pixelSize: 26
                                        }
                                    }

                                    // Optional Range Ribbon Bar inside Month cell
                                    Rectangle {
                                        visible: mCell.rInfo !== null
                                        width: parent.width
                                        height: 34
                                        radius: 6
                                        color: mCell.rInfo ? mCell.rInfo.fill : "transparent"

                                        Text {
                                            visible: mCell.rInfo && (mCell.rInfo.isStart || cellObj.col === 0)
                                            anchors.left: parent.left
                                            anchors.leftMargin: 8
                                            anchors.right: parent.right
                                            anchors.rightMargin: 6
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: (mCell.rInfo && mCell.rInfo.range.label) ? mCell.rInfo.range.label : ""
                                            color: root.colInk
                                            font.pixelSize: 20
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }
                                    }

                                    // Up to 2 clean Markdown preview lines
                                    Repeater {
                                        model: (mCell.nMeta && mCell.nMeta.previewLines) ? mCell.nMeta.previewLines : []
                                        delegate: Text {
                                            width: parent.width
                                            text: (modelData.kind === "todo" ? "☐ " :
                                                   modelData.kind === "done" ? "☑ " :
                                                   modelData.kind === "bullet" ? "• " : "") + modelData.text
                                            color: modelData.kind === "todo" ? root.colTerracotta :
                                                   (modelData.kind === "done" ? root.colInkMuted : root.colInk)
                                            font.pixelSize: 21
                                            elide: Text.ElideRight
                                            maximumLineCount: 2
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.openDay(cellObj.dateStr)
                                }
                            }
                        }
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        // 5. SLIM BOTTOM RANGE LEGEND BAR (shows year's marked spans + 1-tap × in Mark mode)
        // ---------------------------------------------------------------------
        Rectangle {
            id: legendBar
            property var rangesList: {
                var _v = root.dataVersion;
                return (root.yearData && root.yearData.ranges) ? root.yearData.ranges : [];
            }
            width: parent.width
            height: rangesList.length > 0 ? 64 : 0
            visible: rangesList.length > 0
            color: root.colPaper

            Rectangle {
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.top: parent.top
                height: 1
                color: root.colBorder
            }

            Flickable {
                anchors.fill: parent
                anchors.leftMargin: 24
                anchors.rightMargin: 24
                contentWidth: legendRow.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                clip: true

                Row {
                    id: legendRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 16

                    Repeater {
                        model: legendBar.rangesList
                        delegate: Rectangle {
                            property var meta: Store.getRangeColorMeta(modelData.color)
                            height: 40
                            width: legendPillContent.width + 24
                            radius: 20
                            color: meta.fill
                            border.color: meta.dot
                            border.width: 1.2
                            anchors.verticalCenter: parent.verticalCenter

                            Row {
                                id: legendPillContent
                                anchors.centerIn: parent
                                spacing: 10

                                Rectangle {
                                    width: 12
                                    height: 12
                                    radius: 6
                                    color: meta.dot
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: Store.formatShortRange(modelData.start, modelData.end)
                                          + (modelData.label ? (" " + modelData.label) : "")
                                    color: root.colInk
                                    font.pixelSize: 19
                                    font.weight: Font.Medium
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    visible: root.markMode
                                    text: "×"
                                    color: root.colInk
                                    font.pixelSize: 22
                                    font.bold: true
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    if (root.markMode) {
                                        root.deleteRangeById(modelData.id);
                                        root.showToast("Unmarked " + Store.formatShortRange(modelData.start, modelData.end));
                                    } else {
                                        root.openDay(modelData.start);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // SLIDE-OVER DAY NOTE SHEET (Markdown Preview | Edit | Handwritten Ink)
    // =========================================================================
    Item {
        id: daySheetOverlay
        anchors.fill: parent
        visible: root.daySheetOpen
        z: 100

        // Dimmed backdrop on left — tap to close sheet
        Rectangle {
            anchors.fill: parent
            color: "#141414"
            opacity: 0.14

            MouseArea {
                anchors.fill: parent
                onClicked: {
                    root.flushPendingSaves();
                    root.dismissKeyboard();
                    root.daySheetOpen = false;
                }
            }
        }

        // Pure white Paper Sheet on the right (64% width; full width when editing with keyboard if narrow)
        Rectangle {
            id: sheetPanel
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: Math.min(parent.width, Math.max(660, parent.width * 0.64))
            color: root.colPaper

            // Crisp 1.5px solid black left border (zero drop shadow for E-Ink)
            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 2
                color: root.colInk
            }

            // Swallow clicks inside sheet
            MouseArea {
                anchors.fill: parent
                onClicked: {
                    if (root.dayTab !== "edit") root.dismissKeyboard();
                }
            }

            Column {
                anchors.fill: parent
                anchors.leftMargin: 2
                spacing: 0

                // -------------------------------------------------------------
                // Sheet Top Control Row: ‹ › | Preview / Edit / ✎ Ink | ×
                // -------------------------------------------------------------
                Item {
                    id: sheetTopBar
                    width: parent.width
                    height: 68

                    Row {
                        anchors.left: parent.left
                        anchors.leftMargin: 22
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 12

                        Rectangle {
                            width: 40; height: 40; radius: 20; color: "transparent"
                            Text { anchors.centerIn: parent; text: "‹"; font.pixelSize: 32; color: root.colInk }
                            MouseArea { anchors.fill: parent; onClicked: root.stepDay(-1) }
                        }
                        Rectangle {
                            width: 40; height: 40; radius: 20; color: "transparent"
                            Text { anchors.centerIn: parent; text: "›"; font.pixelSize: 32; color: root.colInk }
                            MouseArea { anchors.fill: parent; onClicked: root.stepDay(1) }
                        }
                    }

                    // 3-Mode Segmented Pill: Preview | Edit | ✎ Ink
                    Rectangle {
                        anchors.centerIn: parent
                        width: 312
                        height: 44
                        radius: 22
                        color: root.colWhite
                        border.color: root.colInk
                        border.width: 1.5

                        Row {
                            anchors.fill: parent
                            Repeater {
                                model: [
                                    { id: "preview", label: "Preview" },
                                    { id: "edit",    label: "Edit" },
                                    { id: "ink",     label: "✎ Ink" }
                                ]
                                delegate: Rectangle {
                                    width: 104
                                    height: 44
                                    radius: 22
                                    color: root.dayTab === modelData.id ? root.colInk : "transparent"

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: root.dayTab === modelData.id ? root.colWhite : root.colInk
                                        font.pixelSize: 18
                                        font.weight: Font.Medium
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: root.switchDayTab(modelData.id)
                                    }
                                }
                            }
                        }
                    }

                    // Close Sheet Button
                    Rectangle {
                        anchors.right: parent.right
                        anchors.rightMargin: 20
                        anchors.verticalCenter: parent.verticalCenter
                        width: 44; height: 44; radius: 22; color: "transparent"
                        Text { anchors.centerIn: parent; text: "×"; font.pixelSize: 34; color: root.colInk }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                root.flushPendingSaves();
                                root.dismissKeyboard();
                                root.daySheetOpen = false;
                            }
                        }
                    }
                }

                // -------------------------------------------------------------
                // Date Heading + Save Status + Active Range Banner(s)
                // -------------------------------------------------------------
                Item {
                    id: sheetDateHeader
                    width: parent.width
                    height: dateHeaderCol.height + 16

                    property var activeRanges: {
                        var _v = root.dataVersion;
                        return Store.getRangesForDate(root.yearData, root.selectedDate);
                    }

                    Column {
                        id: dateHeaderCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 28
                        anchors.rightMargin: 28
                        spacing: 10

                        Item {
                            width: parent.width
                            height: 40
                            Text {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                text: Store.formatHumanDate(root.selectedDate)
                                color: root.colInk
                                font.pixelSize: 30
                                font.bold: true
                            }
                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.saveStatus
                                color: root.colInkMuted
                                font.pixelSize: 17
                            }
                        }

                        // Active range pills + "+ Mark span" shortcut
                        Flow {
                            width: parent.width
                            spacing: 8

                            Repeater {
                                model: sheetDateHeader.activeRanges
                                delegate: Rectangle {
                                    property var meta: Store.getRangeColorMeta(modelData.color)
                                    height: 32
                                    width: rangePillRow.width + 20
                                    radius: 16
                                    color: meta.fill

                                    Row {
                                        id: rangePillRow
                                        anchors.centerIn: parent
                                        spacing: 8

                                        Rectangle {
                                            width: 9; height: 9; radius: 4.5
                                            color: meta.dot
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            text: (modelData.label ? (modelData.label + " · ") : "")
                                                  + Store.formatShortRange(modelData.start, modelData.end)
                                            color: meta.ink
                                            font.pixelSize: 16
                                            font.weight: Font.Medium
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            text: "×"
                                            color: root.colInk
                                            font.pixelSize: 22
                                            font.bold: true
                                            anchors.verticalCenter: parent.verticalCenter
                                            MouseArea {
                                                anchors.fill: parent
                                                anchors.margins: -10
                                                onClicked: root.deleteRangeById(modelData.id)
                                            }
                                        }
                                    }
                                }
                            }

                            // Subtle "+ Mark range" chip
                            Rectangle {
                                height: 32
                                width: 124
                                radius: 16
                                color: "transparent"
                                border.color: root.colBorder
                                border.width: 1

                                Text {
                                    anchors.centerIn: parent
                                    text: "+ Mark span"
                                    color: root.colInkSub
                                    font.pixelSize: 15
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.startRangeFromSelectedDate()
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: 1
                        color: root.colBorder
                    }
                }

                // -------------------------------------------------------------
                // TAB 1: MARKDOWN PREVIEW (Interactive 1-Tap Checkboxes)
                // -------------------------------------------------------------
                Item {
                    id: previewTabContainer
                    visible: root.dayTab === "preview"
                    width: parent.width
                    height: parent.height - sheetTopBar.height - sheetDateHeader.height - sheetFooter.height

                    property var blocks: Store.parsePreviewBlocks(root.editorDraft)
                    property bool dateHasInk: {
                        var _v = root.dataVersion;
                        return !!(root.yearData.notes && root.yearData.notes[root.selectedDate] && root.yearData.notes[root.selectedDate].hasInk);
                    }

                    Flickable {
                        anchors.fill: parent
                        anchors.margins: 28
                        contentWidth: width
                        contentHeight: previewCol.height + 24
                        clip: true

                        Column {
                            id: previewCol
                            width: parent.width
                            spacing: 14

                            // Empty state
                            Column {
                                visible: previewTabContainer.blocks.length === 0 && !previewTabContainer.dateHasInk
                                width: parent.width
                                topPadding: 48
                                spacing: 16

                                Text {
                                    text: "No notes for this date yet."
                                    color: root.colInkMuted
                                    font.pixelSize: 22
                                }
                                Row {
                                    spacing: 14
                                    Rectangle {
                                        width: 176; height: 48; radius: 24
                                        color: root.colInk
                                        Text {
                                            anchors.centerIn: parent
                                            text: "Write Markdown"
                                            color: root.colWhite
                                            font.pixelSize: 18
                                            font.weight: Font.Medium
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.switchDayTab("edit")
                                        }
                                    }
                                    Rectangle {
                                        width: 176; height: 48; radius: 24
                                        color: root.colPaper
                                        border.color: root.colInk
                                        border.width: 1.5
                                        Text {
                                            anchors.centerIn: parent
                                            text: "✎ Handwrite"
                                            color: root.colInk
                                            font.pixelSize: 18
                                            font.weight: Font.Medium
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.switchDayTab("ink")
                                        }
                                    }
                                }
                            }

                            // Rendered Markdown + Interactive Checkboxes
                            Repeater {
                                model: previewTabContainer.blocks
                                delegate: Item {
                                    width: previewCol.width
                                    height: modelData.type === "checkbox" ? cbRow.height + 6 : mdBlockText.height + 4

                                    // Interactive Checkbox Block
                                    Row {
                                        id: cbRow
                                        visible: modelData.type === "checkbox"
                                        width: parent.width
                                        spacing: 14

                                        Rectangle {
                                            width: 26
                                            height: 26
                                            radius: 4
                                            color: modelData.checked ? root.colInk : root.colWhite
                                            border.color: root.colInk
                                            border.width: 2
                                            anchors.top: parent.top
                                            anchors.topMargin: 3

                                            Text {
                                                visible: modelData.checked
                                                anchors.centerIn: parent
                                                text: "✓"
                                                color: root.colWhite
                                                font.pixelSize: 18
                                                font.bold: true
                                            }
                                        }

                                        Text {
                                            width: parent.width - 42
                                            text: modelData.label || ""
                                            color: modelData.checked ? root.colInkMuted : root.colInk
                                            font.pixelSize: 22
                                            font.strikeout: modelData.checked
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    MouseArea {
                                        visible: modelData.type === "checkbox"
                                        anchors.fill: parent
                                        onClicked: root.toggleCheckbox(modelData.index)
                                    }

                                    // Native Qt 6 Markdown Text Block
                                    Text {
                                        id: mdBlockText
                                        visible: modelData.type === "markdown"
                                        width: parent.width
                                        text: modelData.text || ""
                                        textFormat: Text.MarkdownText
                                        color: root.colInk
                                        font.pixelSize: 22
                                        lineHeight: 1.35
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }

                            // Handwritten Ink badge card (if date has saved SVG ink)
                            Rectangle {
                                visible: previewTabContainer.dateHasInk
                                width: parent.width
                                height: 64
                                radius: 10
                                color: root.colWhite
                                border.color: root.colBorder
                                border.width: 1.5

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 18
                                    anchors.rightMargin: 18
                                    spacing: 12

                                    Text {
                                        text: "✎"
                                        color: root.colSapphire
                                        font.pixelSize: 24
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Text {
                                        text: "Handwritten note attached (" + root.selectedDate + ".svg) — tap to view"
                                        color: root.colInk
                                        font.pixelSize: 18
                                        elide: Text.ElideRight
                                        width: parent.width - 44
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.switchDayTab("ink")
                                }
                            }
                        }
                    }
                }

                // -------------------------------------------------------------
                // TAB 2: MARKDOWN EDIT MODE (Keyboard-Aware + Quick-Insert Bar)
                // -------------------------------------------------------------
                Item {
                    visible: root.dayTab === "edit"
                    width: parent.width
                    height: Math.max(160, parent.height - sheetTopBar.height - sheetDateHeader.height - sheetFooter.height - root.keyboardHeight)

                    Flickable {
                        id: editorFlick
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: mdHelperBar.top
                        anchors.margins: 24
                        contentWidth: width
                        contentHeight: Math.max(height, mdEditor.paintedHeight + 48)
                        clip: true

                        TextEdit {
                            id: mdEditor
                            width: editorFlick.width
                            height: Math.max(editorFlick.height, paintedHeight + 40)
                            color: root.colInk
                            font.family: "monospace"
                            font.pixelSize: 21
                            wrapMode: TextEdit.Wrap
                            selectByMouse: true

                            onTextChanged: {
                                if (!root.syncingEditor && text !== root.editorDraft) {
                                    root.editorDraft = text;
                                    root.isDirtyText = true;
                                    root.saveStatus = "Editing...";
                                    textSaveTimer.restart();
                                }
                            }

                            onCursorRectangleChanged: {
                                var cy = cursorRectangle.y + cursorRectangle.height;
                                if (cy > editorFlick.contentY + editorFlick.height - 20) {
                                    editorFlick.contentY = cy - editorFlick.height + 30;
                                } else if (cursorRectangle.y < editorFlick.contentY) {
                                    editorFlick.contentY = Math.max(0, cursorRectangle.y - 20);
                                }
                            }
                        }

                        Text {
                            visible: mdEditor.text.length === 0
                            text: "Type Markdown notes...\n- [ ] Task\n### Heading\n> Quote"
                            color: root.colInkMuted
                            font.family: "monospace"
                            font.pixelSize: 21
                        }
                    }

                    // 1-Row Markdown Quick-Insert Pill Strip (sits right above keyboard!)
                    Rectangle {
                        id: mdHelperBar
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: 58
                        color: root.colWhite

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            height: 1
                            color: root.colBorder
                        }

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: 18
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 10

                            Repeater {
                                model: [
                                    { label: "[ ] Task",   snippet: "- [ ] ",  newline: true },
                                    { label: "• Bullet",   snippet: "- ",      newline: true },
                                    { label: "### H3",     snippet: "### ",    newline: true },
                                    { label: "**Bold**",   snippet: "****",    newline: false },
                                    { label: "> Quote",    snippet: "> ",      newline: true }
                                ]
                                delegate: Rectangle {
                                    width: pillTxt.implicitWidth + 24
                                    height: 38
                                    radius: 19
                                    color: root.colPaper
                                    border.color: root.colInk
                                    border.width: 1.2

                                    Text {
                                        id: pillTxt
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: root.colInk
                                        font.pixelSize: 16
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: root.insertMarkdownSnippet(modelData.snippet, modelData.newline)
                                    }
                                }
                            }
                        }
                    }
                }

                // -------------------------------------------------------------
                // TAB 3: HANDWRITTEN PEN CANVAS (✎ Ink — SVG Vector Strokes)
                // -------------------------------------------------------------
                Item {
                    visible: root.dayTab === "ink"
                    width: parent.width
                    height: parent.height - sheetTopBar.height - sheetDateHeader.height - sheetFooter.height

                    // Slim 1-Row Pen Toolbar
                    Rectangle {
                        id: inkToolbar
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: 60
                        color: root.colPaper

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: 22
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 14

                            // Pen button
                            Rectangle {
                                width: 64; height: 38; radius: 19
                                color: inkCanvasItem.activeTool === "pen" ? root.colInk : root.colWhite
                                border.color: root.colInk; border.width: 1.2
                                Text {
                                    anchors.centerIn: parent
                                    text: "✎ Pen"
                                    color: inkCanvasItem.activeTool === "pen" ? root.colWhite : root.colInk
                                    font.pixelSize: 16
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: inkCanvasItem.activeTool = "pen"
                                }
                            }

                            // 4 Pen ink colors
                            Repeater {
                                model: Store.PEN_COLORS
                                delegate: Rectangle {
                                    width: 30; height: 30; radius: 15
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: modelData.hex
                                    border.color: (inkCanvasItem.activeTool === "pen" && inkCanvasItem.activeColor === modelData.hex)
                                                  ? root.colInk : "#CCCCCC"
                                    border.width: (inkCanvasItem.activeTool === "pen" && inkCanvasItem.activeColor === modelData.hex) ? 3 : 1

                                    MouseArea {
                                        anchors.fill: parent
                                        anchors.margins: -4
                                        onClicked: {
                                            inkCanvasItem.activeTool = "pen";
                                            inkCanvasItem.activeColor = modelData.hex;
                                        }
                                    }
                                }
                            }

                            // Highlighter button
                            Rectangle {
                                width: 58; height: 38; radius: 19
                                color: inkCanvasItem.activeTool === "highlighter" ? "#FFEE44" : root.colWhite
                                border.color: root.colInk; border.width: 1.5
                                Text {
                                    anchors.centerIn: parent
                                    text: "Hi"
                                    color: root.colInk
                                    font.pixelSize: 16
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: inkCanvasItem.activeTool = "highlighter"
                                }
                            }

                            // Eraser button
                            Rectangle {
                                width: 76; height: 38; radius: 19
                                color: inkCanvasItem.activeTool === "eraser" ? root.colInk : root.colWhite
                                border.color: root.colInk; border.width: 1.2
                                Text {
                                    anchors.centerIn: parent
                                    text: "Erase"
                                    color: inkCanvasItem.activeTool === "eraser" ? root.colWhite : root.colInk
                                    font.pixelSize: 16
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: inkCanvasItem.activeTool = "eraser"
                                }
                            }

                            // Undo button
                            Rectangle {
                                width: 66; height: 38; radius: 19
                                color: root.colWhite
                                border.color: root.colBorder; border.width: 1.2
                                Text {
                                    anchors.centerIn: parent
                                    text: "↩"
                                    color: root.colInk
                                    font.pixelSize: 22
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: inkCanvasItem.undo()
                                }
                            }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 1
                            color: root.colBorder
                        }
                    }

                    // Dot-grid Vector Pen Surface
                    InkCanvas {
                        id: inkCanvasItem
                        anchors.top: inkToolbar.bottom
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom

                        onInkUpdated: function(updated) {
                            root.currentInkStrokes = updated;
                            root.isDirtyInk = true;
                            root.confirmClearInk = false;
                            root.saveStatus = "Drawing...";
                            inkSaveTimer.restart();
                        }
                    }
                }

                // -------------------------------------------------------------
                // Sheet Bottom Footer
                // -------------------------------------------------------------
                Rectangle {
                    id: sheetFooter
                    width: parent.width
                    height: 62
                    color: root.colPaper

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: 1
                        color: root.colBorder
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 28
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.dayTab === "ink"
                              ? (root.currentYear + ".md + ink/" + root.selectedDate + ".svg")
                              : (root.currentYear + ".md")
                        color: root.colInkMuted
                        font.family: "monospace"
                        font.pixelSize: 15
                    }

                    // Preview mode: + Quick task pill
                    Rectangle {
                        visible: root.dayTab === "preview"
                        anchors.right: parent.right
                        anchors.rightMargin: 24
                        anchors.verticalCenter: parent.verticalCenter
                        width: 144; height: 40; radius: 20
                        color: root.colWhite
                        border.color: root.colInk
                        border.width: 1.5

                        Text {
                            anchors.centerIn: parent
                            text: "+ Quick task"
                            color: root.colInk
                            font.pixelSize: 17
                            font.weight: Font.Medium
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: root.startQuickTask()
                        }
                    }

                    // Edit mode: Done pill
                    Rectangle {
                        visible: root.dayTab === "edit"
                        anchors.right: parent.right
                        anchors.rightMargin: 24
                        anchors.verticalCenter: parent.verticalCenter
                        width: 100; height: 40; radius: 20
                        color: root.colInk

                        Text {
                            anchors.centerIn: parent
                            text: "Done"
                            color: root.colWhite
                            font.pixelSize: 17
                            font.weight: Font.Medium
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: root.switchDayTab("preview")
                        }
                    }

                    // Ink mode: 2-tap Clear button
                    Rectangle {
                        visible: root.dayTab === "ink"
                        anchors.right: parent.right
                        anchors.rightMargin: 24
                        anchors.verticalCenter: parent.verticalCenter
                        width: root.confirmClearInk ? 164 : 84
                        height: 38
                        radius: 19
                        color: root.confirmClearInk ? root.colTerracotta : "transparent"
                        border.color: root.confirmClearInk ? root.colTerracotta : root.colBorder
                        border.width: 1.2

                        Text {
                            anchors.centerIn: parent
                            text: root.confirmClearInk ? "Confirm Clear" : "Clear"
                            color: root.confirmClearInk ? root.colWhite : root.colInkSub
                            font.pixelSize: 16
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                if (!root.confirmClearInk) {
                                    root.confirmClearInk = true;
                                } else {
                                    root.confirmClearInk = false;
                                    inkCanvasItem.clearAll();
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Floating Toast Pill
    // -------------------------------------------------------------------------
    Rectangle {
        visible: root.toastText.length > 0
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 72
        width: toastLbl.implicitWidth + 36
        height: 44
        radius: 22
        color: root.colInk
        z: 200

        Text {
            id: toastLbl
            anchors.centerIn: parent
            text: root.toastText
            color: root.colWhite
            font.pixelSize: 18
        }
    }
}
