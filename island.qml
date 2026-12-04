// Claude session meter.
//
// Collapsed: a lane per live session along the bottom edge. Lane HEIGHT carries
// state (quiet 2px -> working 5px -> needs you 8px) so the bar is readable at a
// glance without relying on colour at all; colour only says which category.
// Hover: it grows into a panel with per-session detail, Allow/Deny for a pending
// request, and the 5h / 7d limits.
//
// State comes from a long-lived state.py --serve feed; a decision goes
// back as a file the approve.sh hook is blocking on.
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import "themes.js" as Themes

ShellRoot {
    id: root

    readonly property string dir: Quickshell.shellDir
    readonly property string stateRoot: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/claude-approve"
    readonly property string cfgDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/claude-island"
    readonly property string cfgPath: cfgDir + "/config.json"

    // ----------------------------------------------------------------- config
    // Watched, not read once: the settings window writes this file and the
    // surface picks the change up, so there is one path in and no second
    // channel to keep in step. A missing or broken file is a normal state --
    // it means the defaults, not an error.
    property var cfg: Themes.settle({})

    FileView {
        id: cfgFile
        path: root.cfgPath
        watchChanges: true
        // No file is the common case, not a fault worth a line in the journal.
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.cfg = Themes.settle(JSON.parse(text() || "{}"));
            } catch (e) {
                root.cfg = Themes.settle({});
            }
        }
        onLoadFailed: root.cfg = Themes.settle({})
    }

    // FileView will not make the directory for a path that has none.
    Process {
        id: cfgDirProc
        command: ["mkdir", "-p", root.cfgDir]
        running: true
    }

    function saveCfg(next) {
        root.cfg = Themes.settle(next);
        cfgFile.setText(JSON.stringify(root.cfg, null, 2) + "\n");
    }

    // Right-click anything on the surface, click "settings" in the panel, or
    // call in from outside -- the last one is the only route that works when no
    // session is open, because the surface hides itself when there is nothing
    // to show:
    //
    //   quickshell ipc -p <this dir>/island.qml call settings toggle
    //
    // settings.sh wraps that, so a keybind is one line.
    property bool settingsOpen: false

    IpcHandler {
        target: "settings"
        function open(): void { root.settingsOpen = true; }
        function close(): void { root.settingsOpen = false; }
        function toggle(): void { root.settingsOpen = !root.settingsOpen; }
    }

    Settings {
        isl: root
        visible: root.settingsOpen
        // Closing it from the titlebar has to put the flag back, or the next
        // right-click toggles a window that is already "open" and nothing shows.
        onVisibleChanged: if (!visible) root.settingsOpen = false
    }

    // One key at a time, which is every edit the settings window makes.
    function setCfg(key, value) {
        const next = Themes.settle(root.cfg);
        next[key] = value;
        saveCfg(next);
    }

    property var sessions: []
    property string sig: ""     // what the lanes last drew; an identical feed
                            // line then costs nothing to re-apply

    // What the delegates draw from. `sessions` is a fresh JS array every time
    // the feed speaks, and a Repeater handed a new array throws away every
    // delegate it has: one session changing status rebuilt the whole bar, so
    // every lane rose from zero again, every colour arrived instead of
    // crossfading, and every sheen restarted in lockstep. A ListModel can be
    // edited in place, so a change reaches the lane it belongs to and the rest
    // hold still. dynamicRoles because a session is a whole object, not a set
    // of scalars.
    ListModel { id: lanes; dynamicRoles: true }

    // Reconciled against the feed by session id, in feed order -- state.py
    // holds a session's place once it has one, so this is nearly always an
    // in-place write to the single row that moved.
    function applyFeed(ss) {
        let sig = "";
        for (let i = 0; i < ss.length; i++) {
            const sess = ss[i];
            const one = JSON.stringify(sess);
            sig += one;
            let at = -1;
            for (let j = i; j < lanes.count; j++) {
                if (lanes.get(j).sid === sess.id) { at = j; break; }
            }
            if (at < 0) {
                lanes.insert(i, { sid: sess.id, sig: one, sess: sess });
                continue;
            }
            if (at !== i)
                lanes.move(at, i, 1);
            // Only the session that actually changed is written back: assigning
            // an identical object still re-runs every binding in its delegate.
            if (lanes.get(i).sig !== one) {
                lanes.setProperty(i, "sig", one);
                lanes.setProperty(i, "sess", sess);
            }
        }
        while (lanes.count > ss.length)
            lanes.remove(lanes.count - 1);

        // The array is still what the counts, the bar width and the announce
        // clock read; it just no longer drives a delegate.
        if (sig !== root.sig) {
            root.sig = sig;
            root.sessions = ss;
        }
    }
    property var usage: null
    // When the usage reading arrived. The feed no longer re-sends just because
    // the reading got a second older, so the surface ages it against its own
    // clock -- the same trick the per-session timers use.
    property double usageAt: 0
    // Hover is per surface but the announce clock is not: one counter, so
    // reaching for any monitor's panel takes the request off the clock.
    property int hoverCount: 0
    readonly property bool hovered: hoverCount > 0
    // A new request opens the panel on its own, but only long enough to be seen.
    // Holding it open until answered meant a surface that cannot take your
    // keyboard sat over the screen indefinitely; after this it collapses back to
    // the bar and the pulsing lane carries the request until you deal with it.
    property bool announcing: false
    property int prevAsking: 0

    onAskingCountChanged: {
        if (askingCount > prevAsking) {
            announcing = true;
            announceTimer.restart();
            countdownAnim.restart();
        } else if (askingCount === 0) {
            announcing = false;
            announceTimer.stop();
        }
        prevAsking = askingCount;
    }

    Timer {
        id: announceTimer
        interval: root.cfg.announceMs
        onTriggered: root.announcing = false
    }

    // Drains 1 -> 0 across the announce window so the panel visibly has a clock
    // on it, rather than vanishing on you mid-read.
    property real announceFrac: 0
    NumberAnimation {
        id: countdownAnim
        target: root
        property: "announceFrac"
        from: 1; to: 0
        duration: announceTimer.interval
    }

    // Reaching for the panel takes it off the clock: from then on it is yours
    // until you leave, and the countdown has nothing left to say.
    onHoveredChanged: if (hovered) {
        announceTimer.stop();
        countdownAnim.stop();
        announcing = false;
    }

    readonly property int askingCount: {
        let n = 0;
        for (const s of sessions) if (s.pending) n++;
        return n;
    }

    // ---------------------------------------------------------------- palette
    // The default is Tokyo Night, rationed: four grounds forming one luminance
    // ramp, and hue spent only on status. Any of it can be replaced from the
    // config -- see themes.js for what each key is answering.
    readonly property var pal: Themes.palette(cfg)

    readonly property color ink:    pal.ink      // the bar, hard against the edge
    readonly property color base:   pal.base     // panel ground
    readonly property color edge:   pal.edge     // hairlines
    readonly property color muted:  pal.muted    // secondary type
    readonly property color text:   pal.text     // body
    readonly property color bright: pal.bright   // titles, emphasis

    // Hue is the scarce resource. Warm appears in exactly one situation -- a
    // session is blocked on you -- so it never has to compete for attention.
    // The other two are pushed apart on the wheel rather than kept neighbours:
    // cyan against blue was a distinction only a colour picker could see in a
    // 5px lane, so thinking moved to violet. Cyan is the machine acting on the
    // world, violet is the machine thinking, orange is you.
    readonly property color signal_: pal.signal_ // waiting on you
    readonly property color flow:    pal.flow    // producing: a tool, or text
    readonly property color relay:   pal.relay   // parked, only its subagents are working
    readonly property color mull:    pal.mull    // waiting on the model
    readonly property color fault:   pal.fault   // the turn died on an API error
    readonly property color stall:   pal.stall   // parked on the usage limit
    readonly property color quiet:   pal.quiet   // idle
    readonly property color finish:  pal.done    // finished, and you have not looked yet
    // Earned their saturation by being a two-way choice, and used nowhere else.
    readonly property color yes:     pal.yes
    readonly property color no:      pal.no

    // Two families with a job each: one for what a person meant, one for what the
    // machine is doing. Override if you do not have these; Qt substitutes a
    // default rather than failing, but the contrast is the point.
    // A neutral grotesque, the way Raycast and Linear set a dense list: Inter
    // where it is installed, Noto Sans (always there) where it is not.
    readonly property string sans: cfg.fontSans || Quickshell.env("CA_FONT_SANS")
                                   || (Qt.fontFamilies().indexOf("Inter") >= 0 ? "Inter" : "Noto Sans")
    readonly property string mono: cfg.fontMono || Quickshell.env("CA_FONT_MONO") || "JetBrainsMono Nerd Font"

    // ------------------------------------------------------------ lane sizing
    readonly property int laneW:   cfg.laneWidth
    readonly property int laneGap:  4
    readonly property int barH:    cfg.barHeight

    readonly property int grabH:   Math.max(18, barH + 8)  // generous, so the bar is easy to hit
    readonly property int barPad:  6
    readonly property int inset:   10     // the panel's rim to anything inside it
    // The panel's own ground, and a second neutral layer under it for the
    // footer bar -- the split Raycast uses between list and action bar.
    readonly property color ground: base
    readonly property color sunk: Qt.darker(base, 1.18)
    // One radius per size of thing, used everywhere.
    readonly property int rPanel: 12
    readonly property int rRow: 8
    readonly property int rControl: 6

    // Which side of the screen this lives on. Everything that touches an edge
    // reads this rather than assuming the bottom.
    readonly property bool atTop: cfg.position === "top"

    // Screens to draw on. An unknown name in the list is simply not matched, so
    // a config written on a docked laptop does not break on the train.
    readonly property var monitors: {
        const want = cfg.monitors;
        if (!want || want === "all" || !want.length)
            return Quickshell.screens;
        return Quickshell.screens.filter(function (s) { return want.indexOf(s.name) >= 0; });
    }

    // Cool means the machine is busy and you can ignore it. Anything warm means
    // the session is stopped and you are the reason it stays stopped, or it
    // cannot continue on its own -- which is why there are now four warm-ish
    // states rather than one: they call for different things from you.
    function statusTone(st) {
        if (st === "waiting") return signal_;
        if (st === "error")   return fault;
        if (st === "limit")   return stall;
        if (st === "done")    return finish;
        if (st === "awaiting agents") return relay;
        if (st.indexOf("running") === 0 || st === "responding") return flow;
        if (st === "thinking" || st === "compacting" || st === "queued") return mull;
        return quiet;
    }
    // Actually producing something, as opposed to stopped or asking. Only these
    // shimmer -- a stalled lane that still looked alive would be a lie.
    function statusWorking(st) {
        return st.indexOf("running") === 0 || st === "responding"
            || st === "awaiting agents" || st === "thinking" || st === "compacting" || st === "queued";
    }
    function shortModel(m) {
        if (!m) return "";
        return m.replace(/^claude-/, "").replace(/-\d{8}$/, "");
    }
    // Height is the primary channel: a glance down the screen edge reads the
    // shape of the bar before it reads any colour. Three steps, not five --
    // inside a 10px bar a 4px lane and a 5px lane are the same lane, so height
    // answers the only two questions worth asking from across the room: is it
    // working, and does it want me. Colour says which kind of working.
    function statusRise(st) {
        // done stands up with them: state.py only says done until you have
        // looked, so a done lane is by definition one that wants a glance.
        if (st === "waiting" || st === "error" || st === "done") return 8;
        return statusBusy(st) ? 5 : 2;
    }
    // `quiet` is tuned to sit against the near-black bar, which makes it far too
    // dark to set type in. Idle text steps up to the secondary type colour.
    function statusInk(st) {
        return statusBusy(st) ? statusTone(st) : muted;
    }
    function statusBusy(st) {
        return st !== "idle" && st !== "";
    }
    // Sessions by kind, for the header. "working" is every kind of busy.
    function tally(kind) {
        let n = 0;
        for (const s of sessions) {
            const st = s.status || "idle";
            if (kind === "working" ? statusWorking(st) : st === kind) n++;
        }
        return n;
    }
    // Ticks the elapsed readouts. `since` only moves when the state does, and
    // the feed stays silent in between, so without this every timer on screen
    // would sit frozen until something happened.
    property double clock: Date.now() / 1000
    Timer {
        interval: 1000; running: true; repeat: true
        onTriggered: root.clock = Date.now() / 1000
    }

    function elapsed(since) {
        if (!since) return "";
        const s = Math.max(0, Math.floor(root.clock - since));
        if (s < 60) return s + "s";
        const m = Math.floor(s / 60);
        if (m < 60) return m + "m " + ("0" + (s % 60)).slice(-2) + "s";
        return Math.floor(m / 60) + "h " + ("0" + (m % 60)).slice(-2) + "m";
    }
    function shortMs(ms) {
        if (!ms) return "";
        const s = Math.round(ms / 1000);
        return s < 60 ? s + "s" : Math.floor(s / 60) + "m " + ("0" + (s % 60)).slice(-2) + "s";
    }
    function pctTone(p) {
        return p >= 85 ? no : (p >= 60 ? signal_ : mull);
    }
    function tilde(p) {
        return (p || "").replace(Quickshell.env("HOME") || "", "~");
    }

    // A small tinted label: the tool asking, a permission mode, a subagent
    // count. Sentence case in the body face, so it reads as part of the row.
    component Tag: Rectangle {
        property string label: ""
        property color tone: root.muted
        radius: 4
        implicitWidth: tagText.implicitWidth + 10
        implicitHeight: 18
        color: Qt.rgba(tone.r, tone.g, tone.b, 0.14)
        Text {
            id: tagText
            anchors.centerIn: parent
            text: parent.label
            textFormat: Text.PlainText
            color: parent.tone
            font { family: root.sans; pixelSize: 11; weight: Font.Medium }
        }
    }

    // One usage window for the footer bar: label, a short bar, the number.
    // The reset time rides in the tooltip line, not here.
    component Meter: RowLayout {
        property string label: ""
        property var d: null
        readonly property int pct: d ? d.pct : 0
        // The fill is animated through this fraction, never through its width.
        // A collapsed panel is laid out at zero width, so animating the width
        // directly meant every hover replayed the fill sweeping up from empty.
        property real frac: Math.min(1, pct / 100)
        Behavior on frac { NumberAnimation { duration: 200; easing.type: Easing.OutQuint } }
        visible: !!d
        spacing: 6
        Text {
            text: label
            color: root.muted
            font { family: root.sans; pixelSize: 11 }
        }
        Rectangle {
            implicitWidth: 44
            implicitHeight: 4
            radius: 2
            color: Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.10)
            Rectangle {
                width: parent.width * frac
                height: parent.height
                radius: 2
                color: root.pctTone(pct)
            }
        }
        Text {
            text: pct + "%"
            color: pct >= 85 ? root.no : root.text
            font { family: root.sans; pixelSize: 11; weight: Font.Medium }
        }
    }

    // Verdict on the first line, the optional reason on the second. Written
    // through FileView rather than `sh -c`: the reason is free text a person
    // typed, and building a shell command string out of it would make every
    // decision an injection site. approve.sh needs no nudge -- decisions/ is
    // one of the directories the feed already watches.
    //
    // preload matters more than it looks. It defaults to true, which means
    // assigning `path` immediately starts a background READ -- of a decision
    // file that by definition does not exist yet. Every click was therefore a
    // write racing its own doomed read through one job queue, and the write
    // lost often enough that Allow worked, then did not, then did. The log
    // said so from both ends at once: "Read of decisions/<id> failed" from
    // here, and the hook waiting out its full timeout for a file that was
    // never written. Nothing in here ever reads, so nothing should load.
    //
    // blockWrites finishes the job: the write lands before the click returns,
    // rather than being queued behind whatever the last decision left running.
    // One FileView per decision, never reused. A single long-lived one with its
    // path reassigned per click writes the FIRST decision and silently drops
    // every one after it: assigning `path` retargets the view asynchronously,
    // and the setText issued behind it in the same tick goes nowhere. It fails
    // without a word -- no error, no saved(), just an Allow button that worked
    // once and then did nothing, and a hook waiting out its timeout for a file
    // that was never written.
    //
    // preload because nothing here ever reads, and the file cannot exist yet
    // anyway; blockWrites so the write has landed by the time setText returns,
    // which is what makes it safe to drop the object straight after.
    Component {
        id: verdictFile
        FileView {
            preload: false
            blockWrites: true
        }
    }

    function decide(reqId, answer, reason) {
        const note = (reason || "").replace(/[\r\n]+/g, " ").trim();
        const f = verdictFile.createObject(root, {
            path: stateRoot + "/decisions/" + reqId
        });
        if (!f) {
            console.warn("[island] could not open a decision file for", reqId);
            return;
        }
        f.setText(answer + "\n" + note + "\n");
        // blockWrites means the file is on disk by now. The delay is only so
        // the object is not torn down inside its own call; a click is rare
        // enough that five seconds of it costs nothing.
        f.destroy(5000);
    }

    // One long-lived feed, not a poll. state.py --serve watches the state files
    // and prints a line only when something drawn changed; spawning it per frame
    // cost 48ms of CPU a time (16ms of that bare interpreter startup), which at
    // 5Hz was a quarter of a core to redraw a 10px bar.
    Process {
        id: feed
        command: [root.dir + "/state.py", "--serve"]
        running: true
        onExited: feedGuard.restart()
        stdout: SplitParser {
            onRead: function (line) {
                try {
                    const d = JSON.parse(line);
                    root.applyFeed(d.sessions || []);
                    root.usage = d.usage || null;
                    root.usageAt = root.clock;
                } catch (e) { /* transient: a torn line */ }
            }
        }
    }

    // Clicking a session brings its terminal to the front. A claude process owns
    // no window -- the terminal above it does, and that terminal may be holding
    // several sessions in tabs -- so the walking happens in focus.sh, which has
    // the process tree and the session's own environment to work from.
    Process { id: focusProc }

    function focusSession(pid) {
        if (!pid)
            return;
        focusProc.running = false;
        focusProc.command = [root.dir + "/focus.sh", String(pid)];
        focusProc.running = true;
    }

    Timer {
        // If the feed dies the surface would silently freeze on stale state, so
        // bring it back. The delay keeps a crash-looping binary from spinning.
        id: feedGuard
        interval: 2000
        onTriggered: feed.running = true
    }

    // One surface per monitor. A single PanelWindow lands on whichever screen
    // Quickshell picked and nowhere else, which on a two-monitor desk means the
    // bar is missing from the half you are looking at. Each gets its own hover
    // state -- reaching for one panel must not open the other.
    Variants {
        model: root.monitors
        PanelWindow {
            id: win
            required property var modelData
            screen: modelData

            property bool hovered: false
            readonly property bool expanded: hovered || root.announcing
            // What the row under the cursor wants to say. It lives at the foot of
            // the panel rather than inside the row, so nothing reflows and the
            // panel does not change height as you read down it -- a panel that
            // resizes under the pointer moves the thing you were pointing at.
            property string hint: ""
            // Hover is exclusive: a hoverEnabled MouseArea sits above the
            // hitbox's own, so entering a control inside the panel tells the
            // hitbox the pointer LEFT the bar. Every control that wants hover
            // therefore claims the surface, and the enter of one arrives before
            // the exit of the other -- a release that simply restarted the timer
            // collapsed the panel out from under the cursor a fifth of a second
            // later. Only the last release standing starts the clock.
            //
            // The claims are held BY THE AREA that made them rather than tallied
            // in an int. A bare count only balances if every claim comes back,
            // and the panel's areas live on rows the feed rebuilds whenever
            // anything drawn changes: an area destroyed under the pointer never
            // sends its exit, so the count went up and never came back down and
            // the panel stayed open for good. A claim tied to its area can be
            // handed back on the way out, and anything still holding one can be
            // asked whether it really still has the pointer.
            property var claims: []
            readonly property int holds: claims.length
            function hold(area) {
                if (claims.indexOf(area) >= 0)
                    return;
                claims = claims.concat([area]);   // a new array, or nothing notifies
                collapseTimer.stop();
                win.hovered = true;
            }
            function release(area) {
                const rest = claims.filter(c => c !== area);
                if (rest.length === claims.length)
                    return;
                claims = rest;
                // The timer is the grace period for crossing the seam between
                // two of these areas, where neither is entered for a frame --
                // including the seam a rebuilt row leaves under a still cursor.
                if (claims.length === 0)
                    collapseTimer.restart();
            }

            // The count is what the announce clock watches; a monitor unplugged
            // mid-hover would otherwise leave it stuck above zero forever.
            onHoveredChanged: root.hoverCount += hovered ? 1 : -1
            Component.onDestruction: if (hovered) root.hoverCount -= 1

            // A 468px panel is right on a 1280px-wide desktop and mean on a
            // 3440px one, so both widths are a fraction of the screen inside
            // sane bounds rather than a constant that was tuned on one laptop.
            readonly property int panelW: root.cfg.panelWidth > 0
                ? root.cfg.panelWidth
                : Math.round(Math.max(400, Math.min(680, (screen ? screen.width : 1280) * 0.36)))
            // What the session rows may take: the window, less the gap and the
            // hitbox margin under the island, its padding, the header and foot.
            readonly property int rowsCap: Math.max(120, height - 12 - 2 * root.inset - foot.implicitHeight)
            // The bar lies flush on the screen edge, as thin as the config says,
            // so it never covers what you are working on. Past a third of the
            // panel's width it grows a lane per session rather than squeezing.
            readonly property int barW: Math.max(Math.round(panelW * 0.33),
                root.sessions.length * root.laneW + Math.max(0, root.sessions.length - 1) * root.laneGap
                    + 2 * root.barPad)

            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "claude-island"
            // Keyboard focus only while something is actually asking, and only on a
            // click. Holding it permanently is how a stray keypress once produced a
            // spurious allow; OnDemand means the surface takes focus when you click
            // into the reason box and at no other time.
            WlrLayershell.keyboardFocus: (win.expanded && root.askingCount > 0)
                                         ? WlrKeyboardFocus.OnDemand
                                         : WlrKeyboardFocus.None
            exclusionMode: ExclusionMode.Ignore

            anchors { top: root.atTop; bottom: !root.atTop; left: true; right: true }
            implicitHeight: 620
            color: "transparent"
            visible: root.sessions.length > 0

            // The mask must NOT follow the animating panel: if the pointer lands
            // outside it mid-animation the compositor delivers the event to the
            // window below, which fires onExited, collapses, and re-expands -- the
            // flicker that made the buttons unclickable. hitbox snaps to its target
            // size with no Behavior, so it always covers the panel.
            mask: Region { item: hitbox }

            Item {
                id: hitbox
                anchors.horizontalCenter: parent.horizontalCenter
                // Positioned, not anchored. Re-binding an anchor to undefined
                // does not release it once it has been established, so flipping
                // the bar to the other edge left everything anchored to BOTH
                // and stretched down the whole screen.
                y: root.atTop ? 0 : parent.height - height
                // Both dimensions jump straight to the final size, and the height
                // reads the panel's TARGET rather than its animating height. A mask
                // that tracks the animation is a mask that is smaller than what you
                // can see for a fifth of a second: reach for Allow at the right edge
                // during that window and the click lands on the window underneath,
                // which fires onExited and collapses the panel out from under you.
                width:  win.expanded ? win.panelW + 8 : win.barW + 24
                height: win.expanded ? island.targetH + 12 : root.grabH

                MouseArea {
                    id: barMa
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                    // containsMouse rather than entered/exited: it is the one
                    // signal that also goes false when an area is hidden or
                    // disabled under the pointer, which is how the Allow button
                    // used to keep a claim it could never give back.
                    onContainsMouseChanged: containsMouse ? win.hold(barMa) : win.release(barMa)
                    Component.onDestruction: win.release(barMa)
                }
            }

            Timer {
                id: collapseTimer
                interval: 220
                onTriggered: { win.claims = []; win.hovered = false; win.hint = ""; }
            }

            // Whatever the areas forget to say, this notices: a claimant that
            // cannot report the pointer inside itself -- hidden, disabled, or
            // already destroyed -- is not holding the panel open any more. It
            // only runs while the panel is up, so it costs nothing at rest.
            Timer {
                id: reconcile
                interval: 400
                repeat: true
                running: win.hovered
                onTriggered: {
                    const live = win.claims.filter(function (c) {
                        try { return !!(c && c.containsMouse); } catch (e) { return false; }
                    });
                    if (live.length === win.claims.length)
                        return;
                    win.claims = live;
                    if (live.length === 0)
                        collapseTimer.restart();
                }
            }

            // ------------------------------------------------------- the island
            // One object that changes shape: a pill when you are not looking, a
            // panel when you are. It used to be two -- a strip flush with the
            // screen edge and an opaque box dropped over it -- which read as a
            // status line with a popup rather than one thing coming toward you.
            //
            // The shadow is analytic, not a layer. A MultiEffect over the panel
            // would re-blur all of it every time a timer ticked inside.
            RectangularShadow {
                anchors.fill: island
                radius: island.corner
                blur: 32
                color: Qt.rgba(0, 0, 0, 0.5)
                visible: win.expanded
            }

            Rectangle {
                id: island
                readonly property int targetH: body.implicitHeight
                x: Math.round((parent.width - width) / 2)
                y: root.atTop ? 0 : parent.height - height
                width: win.expanded ? win.panelW : win.barW
                height: win.expanded ? targetH : root.barH
                // Flush with the screen edge, so only the two corners facing the
                // desktop round -- the panel rises out of the bar rather than
                // floating over your work.
                property real corner: win.expanded ? root.rPanel : 5
                topLeftRadius:     root.atTop ? 0 : corner
                topRightRadius:    root.atTop ? 0 : corner
                bottomLeftRadius:  root.atTop ? corner : 0
                bottomRightRadius: root.atTop ? corner : 0
                // Quick and decelerating, no overshoot: the panel is something
                // you reach for mid-task, and a spring made you wait for it.
                Behavior on width  { NumberAnimation { duration: 150; easing.type: Easing.OutQuint } }
                Behavior on height { NumberAnimation { duration: 150; easing.type: Easing.OutQuint } }
                Behavior on corner { NumberAnimation { duration: 150; easing.type: Easing.OutQuint } }
                color: win.expanded ? root.ground : root.ink
                // A rule along the inner edge rather than a box: it separates the
                // bar from the desktop, and turns warm while anything asks.
                Rectangle {
                    anchors { left: parent.left; right: parent.right
                              leftMargin: island.corner; rightMargin: island.corner }
                    height: 1
                    y: root.atTop ? parent.height - height : 0
                    color: root.askingCount > 0
                           ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.6)
                           : Qt.rgba(root.bright.r, root.bright.g, root.bright.b, win.expanded ? 0.1 : 0.06)
                    Behavior on color { ColorAnimation { duration: 200 } }
                }
                // Clips to the box, not the rounded corners; everything inside
                // keeps off the corners by its own margins.
                clip: true

                // The announce clock, along the edge away from the screen's.
                // Only while the panel is showing itself unasked, which is the
                // only time it is about to leave unasked.
                Rectangle {
                    x: 24
                    y: root.atTop ? parent.height - height - 2 : 2
                    width: (parent.width - 48) * root.announceFrac
                    height: 2
                    radius: 1
                    visible: root.announcing && win.expanded
                    color: root.signal_
                }

                // ------------------------------------------------ collapsed: bar
                RowLayout {
                    id: pillRow
                    anchors { left: parent.left; right: parent.right
                              leftMargin: root.barPad; rightMargin: root.barPad }
                    y: root.atTop ? 0 : parent.height - height
                    height: root.barH
                    spacing: 0
                    opacity: win.expanded ? 0 : 1
                    visible: opacity > 0
                    Behavior on opacity { NumberAnimation { duration: 100 } }

                    // Past the minimum width the pill grows by a lane per session
                    // rather than subdividing what it has, so opening a session
                    // never shrinks the others.
                    RowLayout {
                        Layout.fillHeight: true
                        Layout.fillWidth: true
                        spacing: root.laneGap

                        Repeater {
                            model: lanes
                            delegate: Item {
                                id: lane
                                required property var sess
                                readonly property string st: sess.status || "idle"
                                // Not readonly: the crossfade happens on this
                                // colour, which the glow is derived from.
                                property color tone: root.statusTone(st)
                                Behavior on tone { ColorAnimation { duration: 280 } }
                                readonly property bool busy: root.statusBusy(st)
                                // Carries the heartbeat. A finished turn you have not
                                // seen beats too, in its own colour -- a flat lane is
                                // what made "it finished" invisible in the first place.
                                readonly property bool asking: st === "waiting" || st === "done"
                                readonly property bool working: root.statusWorking(st)
                                Layout.preferredWidth: root.laneW
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                // Carries the heartbeat, so the bloom and the lane dim
                                // together instead of drifting out of step.
                                property real beat: 1.0

                                // The click target is the lane's whole column, not the
                                // few pixels it happens to be drawn at.
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onClicked: function (m) {
                                        if (m.button === Qt.RightButton)
                                            root.settingsOpen = true;
                                        else
                                            root.focusSession(lane.sess.pid);
                                    }
                                }

                                // Height is still the primary channel: idle is a
                                // hairline, working stands up, wanting you stands
                                // up further. Colour only says which kind.
                                Rectangle {
                                    id: fill
                                    // Sits on the screen edge and grows away from it,
                                    // like a level meter.
                                    anchors { left: parent.left; right: parent.right }
                                    y: root.atTop ? 0 : parent.height - height
                                    topLeftRadius:     root.atTop ? 0 : 2
                                    topRightRadius:    root.atTop ? 0 : 2
                                    bottomLeftRadius:  root.atTop ? 2 : 0
                                    bottomRightRadius: root.atTop ? 2 : 0
                                    color: lane.tone
                                    // Only a lane that wants you glows, and the halo
                                    // carries its heartbeat; the lane keeps its true
                                    // colour, since fading orange toward near-black
                                    // turns it brown. Working lanes have the sheen.
                                    layer.enabled: lane.asking
                                    layer.effect: MultiEffect {
                                        shadowEnabled: true
                                        shadowColor: lane.tone
                                        shadowBlur: 1.0
                                        shadowVerticalOffset: root.atTop ? 2 : -2
                                        shadowScale: 1.00 + 0.14 * lane.beat
                                        shadowOpacity: 0.25 + 0.75 * lane.beat
                                    }
                                    // Starts flat and rises once, so a session opening
                                    // is a lane coming up rather than a lane appearing.
                                    height: 0
                                    Component.onCompleted: height = Qt.binding(function () {
                                        return root.statusRise(lane.st);
                                    })
                                    Behavior on height {
                                        NumberAnimation { duration: 200; easing.type: Easing.OutQuint }
                                    }
                                }

                                // Light travelling along a lane that is producing.
                                // Outside the layered fill on purpose: inside it,
                                // every frame of the sweep re-ran the glow's blur.
                                Item {
                                    anchors { left: parent.left; right: parent.right }
                                    y: fill.y
                                    height: fill.height
                                    clip: true
                                    visible: lane.working
                                    Rectangle {
                                        id: sheen
                                        width: Math.max(12, parent.width * 0.4)
                                        height: parent.height
                                        gradient: Gradient {
                                            orientation: Gradient.Horizontal
                                            GradientStop { position: 0.0; color: "transparent" }
                                            GradientStop { position: 0.5; color: Qt.rgba(1, 1, 1, 0.45) }
                                            GradientStop { position: 1.0; color: "transparent" }
                                        }
                                        // 1.4s on, 3s off: the rest is what makes it a
                                        // pulse of light rather than a progress bar,
                                        // and the duty cycle is the CPU bill.
                                        SequentialAnimation on x {
                                            running: lane.working
                                            loops: Animation.Infinite
                                            NumberAnimation {
                                                from: -sheen.width
                                                to: lane.width + sheen.width
                                                duration: 1400
                                                easing.type: Easing.InOutSine
                                            }
                                            PauseAnimation { duration: 3000 }
                                        }
                                    }
                                }

                                // Two quick beats and a rest -- a pulse, not a fade.
                                SequentialAnimation on beat {
                                    running: lane.asking
                                    loops: Animation.Infinite
                                    alwaysRunToEnd: true
                                    onStopped: lane.beat = 1.0
                                    NumberAnimation { to: 0.15; duration: 170; easing.type: Easing.OutQuad }
                                    NumberAnimation { to: 1.0;  duration: 170; easing.type: Easing.InQuad }
                                    NumberAnimation { to: 0.15; duration: 170; easing.type: Easing.OutQuad }
                                    NumberAnimation { to: 1.0;  duration: 200; easing.type: Easing.InQuad }
                                    PauseAnimation  { duration: 820 }
                                }
                            }
                        }
                    }
                }

                // --------------------------------------------- expanded: panel
                // Laid out at the panel's full width from the start and revealed
                // by the island growing around it: laid out at the animating
                // width, every line of text would reflow on every frame. It
                // sticks to the screen-edge side, so the panel opens away from
                // the edge the pill sits on.
                ColumnLayout {
                    id: body
                    width: win.panelW
                    x: Math.round((parent.width - width) / 2)
                    y: root.atTop ? 0 : parent.height - implicitHeight
                    spacing: 0
                    opacity: win.expanded ? 1 : 0
                    visible: opacity > 0
                    Behavior on opacity { NumberAnimation { duration: 100 } }

                    // The rows scroll inside whatever the window leaves them.
                    // The panel grew without bound and the window is a fixed
                    // height, so a fifth session pushed the first one off the
                    // top with nothing to say it was there -- and the one cut
                    // off could be the one asking.
                    Item {
                        id: rowsBox
                        Layout.fillWidth: true
                        Layout.margins: 6
                        Layout.preferredHeight: Math.min(rowsCol.implicitHeight, win.rowsCap)

                        Flickable {
                            id: flick
                            anchors.fill: parent
                            contentWidth: width
                            contentHeight: rowsCol.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            flickableDirection: Flickable.VerticalFlick

                            // Asking rows whose buttons are out of view, by side.
                            // The buttons are what decide it, not the whole row:
                            // a question with a few choices is taller than the
                            // panel, and counting it out while its buttons sat
                            // under the pointer put an "up" pill on top of it.
                            readonly property int buttonsH: 44
                            function buttonsAbove(r) { return r.y + r.height - buttonsH < contentY - 1; }
                            function buttonsBelow(r) { return r.y + r.height > contentY + height + 1; }
                            readonly property var offWaiting: {
                                let up = 0, down = 0;
                                for (let i = 0; i < rowsRep.count; i++) {
                                    const r = rowsRep.itemAt(i);
                                    if (!r || !r.pend) continue;
                                    if (buttonsBelow(r)) down++;
                                    else if (buttonsAbove(r)) up++;
                                }
                                return { up: up, down: down };
                            }

                            NumberAnimation on contentY {
                                id: scrollAnim
                                running: false
                                duration: 260
                                easing.type: Easing.OutCubic
                            }
                            function reveal(r) {
                                if (!r) return;
                                // A row taller than the view shows its foot, where
                                // the buttons are; the rest is a scroll away.
                                const want = (r.y < contentY && r.height <= height) ? r.y : r.y + r.height - height;
                                scrollAnim.to = Math.max(0, Math.min(contentHeight - height, want));
                                scrollAnim.restart();
                            }
                            // The nearest asking row out of view on that side.
                            function revealWaiting(dir) {
                                let hit = null;
                                for (let i = 0; i < rowsRep.count; i++) {
                                    const r = rowsRep.itemAt(i);
                                    if (!r || !r.pend) continue;
                                    if (dir < 0 && buttonsAbove(r)) hit = r;
                                    if (dir > 0 && buttonsBelow(r)) { hit = r; break; }
                                }
                                reveal(hit);
                            }

                            // A new request scrolls itself into view. Deferred a
                            // beat: the row grows its buttons in the same tick,
                            // and revealing the old height leaves them cut off.
                            property Item toReveal: null
                            Timer {
                                id: revealTimer
                                interval: 60
                                onTriggered: { flick.reveal(flick.toReveal); flick.toReveal = null; }
                            }

                            ColumnLayout {
                                id: rowsCol
                                width: flick.width
                                spacing: 2

                                Repeater {
                                    id: rowsRep
                                    model: lanes
                                    delegate: ColumnLayout {
                                        id: row
                                        required property var sess
                                        required property int index
                                        readonly property var pend: sess.pending
                                        readonly property string st: sess.status || "idle"
                                        // Set on click so the row can acknowledge the answer.
                                        // The feed removes the request about 250ms later, which
                                        // is just enough for the confirmation to land.
                                        property string decided: ""
                                        // ...and then it has to be forgotten. The row is no
                                        // longer thrown away and rebuilt on every feed line, so
                                        // nothing else clears this: one answered request left
                                        // the next one on that session showing an answer it
                                        // never got, with both buttons dead.
                                        readonly property string pendId: pend ? pend.id : ""
                                        onPendIdChanged: {
                                            decided = "";
                                            loadQuestions();
                                            if (pendId) { flick.toReveal = row; revealTimer.restart(); }
                                        }
                                        Component.onCompleted: loadQuestions()

                                        // Strings, so what reads them re-runs only when they
                                        // actually change -- pend is a new object on every feed
                                        // line, and a button Repeater bound to it straight would
                                        // be rebuilt under the pointer each time.
                                        readonly property string kind: !pend ? ""
                                            : pend.questions ? "question"
                                            : pend.tool === "ExitPlanMode" ? "plan" : "permission"
                                        readonly property string alwaysWhat: pend ? (pend.always || "") : ""

                                        // A question's choices live here, and are parsed once per
                                        // request rather than per feed line: a fresh array handed
                                        // to the question Repeater would rebuild it and throw away
                                        // what you had picked so far.
                                        property var qs: []
                                        property var picks: ({})    // question -> [labels]
                                        property var others: ({})   // question -> typed answer
                                        readonly property bool complete: qs.length > 0 && qs.every(q =>
                                            (others[q.q] || "").trim() !== "" || (picks[q.q] || []).length > 0)
                                        function loadQuestions() {
                                            picks = {};
                                            others = {};
                                            try { qs = (pend && pend.questions) ? JSON.parse(pend.questions) : []; }
                                            catch (e) { qs = []; console.warn("[island] unreadable question", pendId); }
                                        }
                                        function pick(q, label) {
                                            const p = Object.assign({}, picks);
                                            const cur = p[q.q] || [];
                                            if (q.multi)
                                                p[q.q] = cur.indexOf(label) >= 0 ? cur.filter(l => l !== label) : cur.concat([label]);
                                            else
                                                p[q.q] = cur[0] === label ? [] : [label];
                                            picks = p;
                                        }
                                        function setOther(q, text) {
                                            const o = Object.assign({}, others);
                                            o[q.q] = text;
                                            others = o;
                                            if (text !== "" && (picks[q.q] || []).length) {
                                                const p = Object.assign({}, picks);
                                                p[q.q] = [];
                                                picks = p;
                                            }
                                        }
                                        // Keyed by the question's text, as AskUserQuestion wants.
                                        // Typed text is the answer itself, never the word "Other".
                                        function answers() {
                                            const a = {};
                                            for (const q of qs) {
                                                const typed = (others[q.q] || "").trim();
                                                const got = picks[q.q] || [];
                                                a[q.q] = typed !== "" ? typed : (q.multi ? got : got[0]);
                                            }
                                            return a;
                                        }
                                        Layout.fillWidth: true
                                        spacing: 0

                                        Rectangle {
                                            id: card
                                            readonly property color tone: root.statusTone(row.st)
                                            readonly property bool idle: row.st === "idle"
                                            Layout.fillWidth: true
                                            implicitHeight: rowCol.implicitHeight + 18
                                            radius: root.rRow
                                            // Every row carries its status hue, faintly, so
                                            // the list reads by colour before by word. The
                                            // one blocked on you is a step stronger and
                                            // ringed. On a click it takes the answer's
                                            // colour for a moment, so you see it land.
                                            color: {
                                                if (row.decided === "deny")
                                                    return Qt.rgba(root.no.r, root.no.g, root.no.b, 0.16);
                                                if (row.decided !== "")
                                                    return Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.16);
                                                const t = idle ? root.bright : tone;
                                                // Orange over the panel's blue-black turns brown
                                                // fast, so the asking row stays faint and the
                                                // ring does the shouting; hover adds nothing to it.
                                                const a = pend ? 0.05 : (idle ? 0 : 0.05) + (rowMa.containsMouse ? 0.05 : 0);
                                                return Qt.rgba(t.r, t.g, t.b, a);
                                            }
                                            Behavior on color { ColorAnimation { duration: 120 } }
                                            border.width: 1
                                            border.color: pend && row.decided === ""
                                                ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.3)
                                                : "transparent"

                                            // Declared before the content so it sits underneath
                                            // it: the buttons and the reason box take their own
                                            // clicks, and everything else falls through to here.
                                            MouseArea {
                                                id: rowMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                onContainsMouseChanged: {
                                                    if (containsMouse) {
                                                        win.hold(rowMa);
                                                        win.hint = (row.sess.pid ? "Click to focus " : "")
                                                            + root.tilde(row.sess.cwd)
                                                            + (row.sess.turn_ms > 0 ? "  ·  last turn " + root.shortMs(row.sess.turn_ms) : "");
                                                        return;
                                                    }
                                                    win.release(rowMa);
                                                    // Only clear what is still ours: moving to
                                                    // the next row sets the new hint first.
                                                    if (win.hint.indexOf(root.tilde(row.sess.cwd)) >= 0)
                                                        win.hint = "";
                                                }
                                                // A session ending takes its row with it, pointer
                                                // or no pointer, and a destroyed area sends no
                                                // exit -- so give the claim back here.
                                                Component.onDestruction: win.release(rowMa)
                                                onClicked: function (m) {
                                                    if (m.button === Qt.RightButton)
                                                        root.settingsOpen = true;
                                                    else
                                                        root.focusSession(row.sess.pid);
                                                }
                                            }

                                            // Status by shape as well as hue, Linear-style: an
                                            // empty ring when idle, a turning arc while it
                                            // works, a filled disc with a mark once it has
                                            // stopped -- so it still reads in greyscale.
                                            Item {
                                                id: icon
                                                readonly property color tone: card.idle ? root.muted : card.tone
                                                readonly property bool spinning: root.statusWorking(row.st)
                                                readonly property bool solid: !spinning && !card.idle
                                                anchors { left: parent.left; leftMargin: 12; top: parent.top; topMargin: 12 }
                                                width: 14
                                                height: 14
                                                Rectangle {
                                                    anchors.fill: parent
                                                    radius: 7
                                                    color: icon.solid ? icon.tone : "transparent"
                                                    border.width: icon.solid ? 0 : 1.5
                                                    border.color: Qt.rgba(icon.tone.r, icon.tone.g, icon.tone.b, icon.spinning ? 0.3 : 1)
                                                }
                                                Shape {
                                                    id: spin
                                                    anchors.fill: parent
                                                    visible: icon.spinning
                                                    preferredRendererType: Shape.CurveRenderer
                                                    ShapePath {
                                                        strokeColor: icon.tone
                                                        strokeWidth: 1.5
                                                        fillColor: "transparent"
                                                        capStyle: ShapePath.RoundCap
                                                        PathAngleArc { centerX: 7; centerY: 7; radiusX: 6.25; radiusY: 6.25
                                                                       startAngle: -90; sweepAngle: 110 }
                                                    }
                                                    // Only while you can see it.
                                                    RotationAnimator on rotation {
                                                        from: 0; to: 360; duration: 900
                                                        loops: Animation.Infinite
                                                        running: spin.visible && win.expanded
                                                    }
                                                }
                                                Text {
                                                    anchors.centerIn: parent
                                                    visible: icon.solid
                                                    text: row.st === "waiting" ? (row.kind === "question" ? "?" : "!")
                                                        : row.st === "done" ? "✓"
                                                        : row.st === "error" ? "✕"
                                                        : "–"
                                                    color: root.ground
                                                    font { family: root.sans; pixelSize: 9; weight: Font.Black }
                                                }
                                            }

                                            ColumnLayout {
                                                id: rowCol
                                                anchors { left: icon.right; right: parent.right; top: parent.top
                                                          leftMargin: 10; rightMargin: 12; topMargin: 9 }
                                                spacing: 2

                                                // Title, then where, then the accessories on the
                                                // right -- the Raycast list row.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        Layout.maximumWidth: rowCol.width * 0.62
                                                        text: sess.title
                                                        textFormat: Text.PlainText
                                                        color: root.bright
                                                        elide: Text.ElideRight
                                                        font { family: root.sans; pixelSize: 13; weight: Font.Medium }
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: sess.dir
                                                        textFormat: Text.PlainText
                                                        color: root.muted
                                                        elide: Text.ElideRight
                                                        font { family: root.sans; pixelSize: 12 }
                                                    }
                                                    // A session that has fanned out is doing more
                                                    // than its own status suggests.
                                                    Tag {
                                                        visible: sess.agents > 0
                                                        tone: root.flow
                                                        label: sess.agents + (sess.agents === 1 ? " agent" : " agents")
                                                    }
                                                    Tag {
                                                        visible: sess.pmode !== "" && sess.pmode !== "default"
                                                        tone: sess.pmode === "bypassPermissions" ? root.no : root.muted
                                                        label: sess.pmode === "bypassPermissions" ? "bypass"
                                                             : sess.pmode === "acceptEdits" ? "accept edits"
                                                             : sess.pmode
                                                    }
                                                    Text {
                                                        visible: sess.model !== ""
                                                        text: root.shortModel(sess.model)
                                                        color: root.muted
                                                        font { family: root.sans; pixelSize: 11 }
                                                    }
                                                    Text {
                                                        Layout.preferredWidth: Math.max(implicitWidth, 40)
                                                        horizontalAlignment: Text.AlignRight
                                                        text: root.elapsed(sess.since)
                                                        color: root.statusBusy(st) ? root.text : root.muted
                                                        font { family: root.sans; pixelSize: 11; features: { "tnum": 1 } }
                                                    }
                                                }

                                                // What it is doing, in its own colour, then the
                                                // last thing you asked it.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    // What is asking, as a tag: the tool is the
                                                    // first thing you weigh. An MCP tool reads
                                                    // as server · tool.
                                                    Tag {
                                                        visible: !!pend
                                                        tone: root.signal_
                                                        label: !pend ? ""
                                                            : row.kind === "question" ? "Question"
                                                            : row.kind === "plan" ? "Plan"
                                                            : pend.tool.replace(/^mcp__([^_]+(?:_[^_]+)*?)__/, "$1 · ")
                                                    }
                                                    Text {
                                                        // A waiting with no request behind it is
                                                        // Claude Code prompting in its own
                                                        // terminal -- the island has nothing to
                                                        // answer with, so it says where to go.
                                                        text: pend ? (row.kind === "question" ? "asks you"
                                                                      : row.kind === "plan" ? "wants your sign-off"
                                                                      : "wants to run")
                                                                   : (st === "waiting" ? "waiting in terminal" : st)
                                                        color: root.statusInk(st)
                                                        Behavior on color { ColorAnimation { duration: 200 } }
                                                        font { family: root.sans; pixelSize: 12; weight: Font.Medium }
                                                    }
                                                    Text {
                                                        visible: !pend && sess.last !== ""
                                                        Layout.fillWidth: true
                                                        text: "·  " + sess.last.replace(/\s+/g, " ")
                                                        textFormat: Text.PlainText
                                                        color: root.text
                                                        opacity: 0.7
                                                        elide: Text.ElideRight
                                                        font { family: root.sans; pixelSize: 12 }
                                                    }
                                                    Item { visible: !!pend || sess.last === ""; Layout.fillWidth: true }
                                                }

                                                // The thing being asked about, set in an inset well
                                                // so it reads as the object of the sentence above
                                                // rather than more of the row. PlainText: the default
                                                // guesses, and a command with a tag in it was drawn
                                                // as markup.
                                                Rectangle {
                                                    visible: row.kind === "permission"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 7
                                                    implicitHeight: cmdRow.implicitHeight + 18
                                                    radius: root.rControl
                                                    color: root.sunk
                                                    border.width: 1
                                                    border.color: root.edge
                                                    RowLayout {
                                                        id: cmdRow
                                                        anchors { left: parent.left; right: parent.right; top: parent.top
                                                                  leftMargin: 11; rightMargin: 11; topMargin: 9 }
                                                        spacing: 8
                                                        Text {
                                                            Layout.alignment: Qt.AlignTop
                                                            text: pend && pend.tool === "Bash" ? "$" : "›"
                                                            color: root.signal_
                                                            font { family: root.mono; pixelSize: 11; weight: Font.Bold }
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: pend ? pend.body : ""
                                                            textFormat: Text.PlainText
                                                            color: root.bright
                                                            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                                            maximumLineCount: 5
                                                            elide: Text.ElideRight
                                                            lineHeight: 1.15
                                                            font { family: root.mono; pixelSize: 11 }
                                                        }
                                                    }
                                                }

                                                // A plan is approved as a whole, so all of it is
                                                // reachable: four lines and an ellipsis asked you to
                                                // sign off on a plan you could not finish reading.
                                                // Rendered as the markdown it is written in, with
                                                // images and raw <img> reduced away -- a plan has no
                                                // business making the panel fetch anything.
                                                Rectangle {
                                                    id: planBox
                                                    visible: row.kind === "plan"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 7
                                                    // Whatever the panel has left once the rest of the
                                                    // row is in: a fixed height made the row taller than
                                                    // a 1080p panel, and revealing its buttons pushed its
                                                    // own title out of the top.
                                                    Layout.preferredHeight: Math.min(planText.implicitHeight + 22,
                                                                                     Math.max(100, win.rowsCap - 205))
                                                    radius: root.rControl
                                                    color: root.sunk
                                                    border.width: 1
                                                    border.color: root.edge
                                                    Flickable {
                                                        id: planFlick
                                                        anchors { fill: parent; leftMargin: 13; rightMargin: 14; topMargin: 10; bottomMargin: 10 }
                                                        contentHeight: planText.implicitHeight
                                                        clip: true
                                                        interactive: contentHeight > height
                                                        boundsBehavior: Flickable.StopAtBounds
                                                        Text {
                                                            id: planText
                                                            width: planFlick.width
                                                            text: row.kind !== "plan" ? ""
                                                                : pend.body.replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1")
                                           // Two levels down: a top-level heading is
                                           // set at twice the body size, which in an
                                           // 11px panel is a billboard.
                                           .replace(/^(#{1,4})(?=\s)/gm, "$1##")
                                                                           .replace(/<img\b[^>]*>/gi, "")
                                                            textFormat: Text.MarkdownText
                                                            color: root.text
                                                            linkColor: root.flow
                                                            wrapMode: Text.Wrap
                                                            font { family: root.sans; pixelSize: 12 }
                                                        }
                                                    }
                                                    // There is more below: the text fades into the well
                                                    // instead of being cut mid-line, and a thumb says how
                                                    // much is left.
                                                    Rectangle {
                                                        visible: planFlick.interactive && !planFlick.atYEnd
                                                        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 1 }
                                                        height: 38
                                                        bottomLeftRadius: 5
                                                        bottomRightRadius: 5
                                                        gradient: Gradient {
                                                            GradientStop { position: 0.0; color: Qt.rgba(root.sunk.r, root.sunk.g, root.sunk.b, 0) }
                                                            GradientStop { position: 1.0; color: root.sunk }
                                                        }
                                                    }
                                                    Rectangle {
                                                        visible: planFlick.interactive
                                                        x: parent.width - width - 4
                                                        y: 8 + planFlick.visibleArea.yPosition * (parent.height - 16)
                                                        width: 3
                                                        height: planFlick.visibleArea.heightRatio * (parent.height - 16)
                                                        radius: 1.5
                                                        color: Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.22)
                                                    }
                                                }

                                                // Every question in the call, each with its choices
                                                // and a line to type your own. Picking a choice clears
                                                // what you typed and typing clears the pick, so what
                                                // is lit is exactly what gets sent. Radio marks for
                                                // one answer, check marks for several -- choices that
                                                // looked like the text box below them read as more
                                                // boxes to type in.
                                                ColumnLayout {
                                                    visible: row.kind === "question"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 7
                                                    spacing: 14
                                                    Repeater {
                                                        model: row.qs
                                                        delegate: ColumnLayout {
                                                            id: qd
                                                            required property var modelData
                                                            readonly property var q: modelData
                                                            Layout.fillWidth: true
                                                            spacing: 5
                                                            RowLayout {
                                                                Layout.fillWidth: true
                                                                Layout.bottomMargin: 2
                                                                spacing: 7
                                                                Rectangle {
                                                                    visible: qd.q.h !== ""
                                                                    Layout.alignment: Qt.AlignTop
                                                                    Layout.topMargin: 0
                                                                    radius: 4
                                                                    implicitWidth: qh.implicitWidth + 10
                                                                    implicitHeight: 18
                                                                    color: Qt.rgba(root.mull.r, root.mull.g, root.mull.b, 0.14)
                                                                    Text {
                                                                        id: qh
                                                                        anchors.centerIn: parent
                                                                        text: qd.q.h
                                                                        textFormat: Text.PlainText
                                                                        color: root.mull
                                                                        font { family: root.sans; pixelSize: 11; weight: Font.Medium }
                                                                    }
                                                                }
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: qd.q.q
                                                                    textFormat: Text.PlainText
                                                                    color: root.bright
                                                                    wrapMode: Text.Wrap
                                                                    font { family: root.sans; pixelSize: 13; weight: Font.Medium }
                                                                }
                                                                Text {
                                                                    visible: qd.q.multi
                                                                    Layout.alignment: Qt.AlignTop
                                                                    Layout.topMargin: 2
                                                                    text: "pick any"
                                                                    color: root.muted
                                                                    font { family: root.sans; pixelSize: 12 }
                                                                }
                                                            }
                                                            Repeater {
                                                                model: qd.q.opts
                                                                delegate: Rectangle {
                                                                    id: opt
                                                                    required property var modelData
                                                                    readonly property bool on: (row.picks[qd.q.q] || []).indexOf(modelData.label) >= 0
                                                                    Layout.fillWidth: true
                                                                    implicitHeight: optCol.implicitHeight + 12
                                                                    radius: root.rControl
                                                                    color: on ? Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.11)
                                                                         : oma.containsMouse ? Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.08)
                                                                         : Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.04)
                                                                    border.width: 1
                                                                    border.color: on ? Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.5) : "transparent"
                                                                    Behavior on color        { ColorAnimation { duration: 110 } }
                                                                    Behavior on border.color { ColorAnimation { duration: 110 } }
                                                                    Rectangle {
                                                                        id: mark
                                                                        anchors { left: parent.left; leftMargin: 11; top: parent.top; topMargin: 7 }
                                                                        width: 13
                                                                        height: 13
                                                                        radius: qd.q.multi ? 3.5 : 6.5
                                                                        color: opt.on ? root.yes : "transparent"
                                                                        border.width: 1.5
                                                                        border.color: opt.on ? root.yes
                                                                                    : Qt.rgba(root.bright.r, root.bright.g, root.bright.b, oma.containsMouse ? 0.55 : 0.3)
                                                                        Behavior on color { ColorAnimation { duration: 110 } }
                                                                        Rectangle {
                                                                            visible: opt.on && !qd.q.multi
                                                                            anchors.centerIn: parent
                                                                            width: 5; height: 5; radius: 2.5
                                                                            color: root.sunk
                                                                        }
                                                                        Text {
                                                                            visible: opt.on && qd.q.multi
                                                                            anchors.centerIn: parent
                                                                            text: "✓"
                                                                            color: root.sunk
                                                                            font { pixelSize: 10; weight: Font.Black }
                                                                        }
                                                                    }
                                                                    ColumnLayout {
                                                                        id: optCol
                                                                        anchors { left: mark.right; right: parent.right; top: parent.top
                                                                                  leftMargin: 10; rightMargin: 11; topMargin: 6 }
                                                                        spacing: 1
                                                                        Text {
                                                                            Layout.fillWidth: true
                                                                            text: opt.modelData.label
                                                                            textFormat: Text.PlainText
                                                                            color: opt.on ? root.bright : root.text
                                                                            wrapMode: Text.Wrap
                                                                            font { family: root.sans; pixelSize: 12; weight: Font.Medium }
                                                                        }
                                                                        Text {
                                                                            visible: opt.modelData.desc !== ""
                                                                            Layout.fillWidth: true
                                                                            text: opt.modelData.desc
                                                                            textFormat: Text.PlainText
                                                                            color: root.muted
                                                                            wrapMode: Text.Wrap
                                                                            font { family: root.sans; pixelSize: 12 }
                                                                        }
                                                                    }
                                                                    MouseArea {
                                                                        id: oma
                                                                        anchors.fill: parent
                                                                        hoverEnabled: true
                                                                        cursorShape: Qt.PointingHandCursor
                                                                        enabled: row.decided === ""
                                                                        onContainsMouseChanged: containsMouse ? win.hold(oma) : win.release(oma)
                                                                        Component.onDestruction: win.release(oma)
                                                                        onClicked: {
                                                                            other.text = "";
                                                                            row.pick(qd.q, opt.modelData.label);
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                            // Your own answer: shaped like a choice, so it
                                                            // reads as one more of them, but a well rather
                                                            // than a tile and a pen where the mark would be.
                                                            Rectangle {
                                                                readonly property bool on: other.text !== ""
                                                                Layout.fillWidth: true
                                                                implicitHeight: 30
                                                                radius: root.rControl
                                                                color: root.sunk
                                                                border.width: 1
                                                                border.color: on ? Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.55)
                                                                            : other.activeFocus ? Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.25)
                                                                            : root.edge
                                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                                Text {
                                                                    id: pen
                                                                    anchors { left: parent.left; leftMargin: 11; verticalCenter: parent.verticalCenter }
                                                                    width: 13
                                                                    horizontalAlignment: Text.AlignHCenter
                                                                    text: "✎"
                                                                    color: parent.on ? root.yes : root.muted
                                                                    font.pixelSize: 11
                                                                }
                                                                TextInput {
                                                                    id: other
                                                                    anchors { left: pen.right; right: parent.right; top: parent.top; bottom: parent.bottom
                                                                              leftMargin: 10; rightMargin: 11 }
                                                                    verticalAlignment: TextInput.AlignVCenter
                                                                    color: root.bright
                                                                    selectionColor: Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.35)
                                                                    selectedTextColor: root.bright
                                                                    selectByMouse: true
                                                                    clip: true
                                                                    maximumLength: 400
                                                                    readOnly: row.decided !== ""
                                                                    font { family: root.sans; pixelSize: 12 }
                                                                    onTextChanged: row.setOther(qd.q, text)
                                                                    Keys.onEscapePressed: focus = false
                                                                }
                                                                Text {
                                                                    anchors { left: other.left; verticalCenter: parent.verticalCenter }
                                                                    visible: other.text === "" && !other.activeFocus
                                                                    text: "Something else…"
                                                                    color: root.muted
                                                                    font { family: root.sans; pixelSize: 12 }
                                                                }
                                                                MouseArea {
                                                                    anchors.fill: parent
                                                                    cursorShape: Qt.IBeamCursor
                                                                    acceptedButtons: Qt.LeftButton
                                                                    onClicked: function (m) { other.forceActiveFocus(); }
                                                                    z: -1
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                Text {
                                                    // Says where the answer has to go, so you are
                                                    // not hunting the panel for a button.
                                                    visible: !pend && st === "waiting"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 3
                                                    text: "Answer it in the terminal — this prompt did not come through the island."
                                                    color: root.signal_
                                                    wrapMode: Text.Wrap
                                                    font { family: root.sans; pixelSize: 12 }
                                                }

                                                // Optional note back to Claude. On a deny this
                                                // is the useful half -- "not on prod, use the
                                                // stage profile" tells it what to do instead,
                                                // where a bare refusal just makes it guess.
                                                Rectangle {
                                                    visible: !!pend && row.kind !== "question"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 8
                                                    implicitHeight: 30
                                                    radius: root.rControl
                                                    color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.6)
                                                    border.width: 1
                                                    border.color: why.activeFocus
                                                        ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.55)
                                                        : Qt.rgba(root.edge.r, root.edge.g, root.edge.b, 0.8)
                                                    Behavior on border.color { ColorAnimation { duration: 120 } }

                                                    TextInput {
                                                        id: why
                                                        anchors { fill: parent; leftMargin: 11; rightMargin: 11 }
                                                        verticalAlignment: TextInput.AlignVCenter
                                                        color: root.bright
                                                        selectionColor: Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.35)
                                                        selectedTextColor: root.bright
                                                        selectByMouse: true
                                                        clip: true
                                                        maximumLength: 400
                                                        font { family: root.sans; pixelSize: 12 }
                                                        // Deliberately does nothing on Enter.
                                                        // Two buttons means Enter has no
                                                        // unambiguous target, and guessing one
                                                        // is how a keystroke becomes an approval.
                                                        Keys.onEscapePressed: focus = false
                                                    }
                                                    Text {
                                                        anchors { fill: parent; leftMargin: 11; rightMargin: 11 }
                                                        verticalAlignment: Text.AlignVCenter
                                                        visible: why.text === "" && !why.activeFocus
                                                        text: row.kind === "plan"
                                                            ? "What to change? Sent back with Deny"
                                                            : "Add a reason for Claude (optional)"
                                                        color: root.muted
                                                        font { family: root.sans; pixelSize: 12 }
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.IBeamCursor
                                                        acceptedButtons: Qt.LeftButton
                                                        onClicked: function (m) { why.forceActiveFocus(); }
                                                        z: -1
                                                    }
                                                }

                                                // What Always would write, in Claude Code's own
                                                // words, read before the button rather than after.
                                                // A rule that lands in a committed file or every
                                                // project turns amber: that one outlives the repo
                                                // on your disk.
                                                Text {
                                                    id: alwaysLine
                                                    readonly property bool wide: row.alwaysWhat.indexOf("COMMITTED") >= 0
                                                                                 || row.alwaysWhat.indexOf("every project") >= 0
                                                    visible: row.alwaysWhat !== "" && row.kind !== "question"
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 8
                                                    text: "Always: " + row.alwaysWhat
                                                    textFormat: Text.PlainText
                                                    color: wide ? root.stall : root.muted
                                                    elide: Text.ElideRight
                                                    font { family: root.sans; pixelSize: 11 }
                                                }

                                                // Right-aligned, primary last, the way an action
                                                // bar reads: the eye lands on the way forward.
                                                RowLayout {
                                                    visible: !!pend
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 10
                                                    Layout.bottomMargin: 1
                                                    spacing: 6
                                                    Item { Layout.fillWidth: true }
                                                    Repeater {
                                                        // Bound to strings only, so a feed line that
                                                        // changes nothing here rebuilds nothing here.
                                                        // Always is offered only when Claude Code sent
                                                        // a rule to remember. One filled button per row:
                                                        // the way forward is obvious, the way out is
                                                        // quieter, and Always sits between them.
                                                        model: row.kind === "question" ? [
                                                            { label: "Skip",   answer: "deny",   col: root.no,  role: "quiet" },
                                                            { label: "Answer", answer: "answer", col: root.yes, role: "primary" }
                                                        ] : row.alwaysWhat !== "" ? [
                                                            { label: "Deny",   answer: "deny",   col: root.no,  role: "quiet" },
                                                            { label: "Always", answer: "always", col: root.yes, role: "outline" },
                                                            { label: "Allow",  answer: "allow",  col: root.yes, role: "primary" }
                                                        ] : [
                                                            { label: "Deny",   answer: "deny",   col: root.no,  role: "quiet" },
                                                            { label: "Allow",  answer: "allow",  col: root.yes, role: "primary" }
                                                        ]
                                                        delegate: Rectangle {
                                                            id: btn
                                                            required property var modelData
                                                            readonly property bool chosen: row.decided === modelData.answer
                                                            readonly property bool dropped: row.decided !== "" && !chosen
                                                            readonly property bool primary: modelData.role === "primary"
                                                            readonly property bool hot: bma.containsMouse
                                                            // Answer waits until every question has one.
                                                            readonly property bool ready: modelData.answer !== "answer" || row.complete
                                                            radius: root.rControl
                                                            implicitWidth: Math.max(72, bt.implicitWidth + 24)
                                                            implicitHeight: 28
                                                            // One filled button. The others are neutral
                                                            // chips; Deny says itself in red type.
                                                            color: chosen || primary
                                                                ? Qt.rgba(modelData.col.r, modelData.col.g, modelData.col.b, hot ? 1.0 : 0.9)
                                                                : Qt.rgba(root.bright.r, root.bright.g, root.bright.b, hot ? 0.13 : 0.07)
                                                            // The button not taken steps back
                                                            // rather than vanishing, so the one
                                                            // you picked is unambiguous.
                                                            opacity: dropped ? 0.25 : (ready ? 1 : 0.4)
                                                            Behavior on color   { ColorAnimation  { duration: 100 } }
                                                            Behavior on opacity { NumberAnimation { duration: 100 } }
                                                            Text {
                                                                id: bt
                                                                anchors.centerIn: parent
                                                                text: modelData.label
                                                                color: btn.chosen || btn.primary ? root.ground
                                                                     : modelData.answer === "deny" ? root.no : root.bright
                                                                font { family: root.sans; pixelSize: 12; weight: Font.Medium }
                                                            }
                                                            MouseArea {
                                                                id: bma
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                enabled: row.decided === "" && btn.ready
                                                                // Answering disables this area
                                                                // and then the feed deletes it,
                                                                // both with the pointer on top.
                                                                onContainsMouseChanged: containsMouse ? win.hold(bma) : win.release(bma)
                                                                Component.onDestruction: win.release(bma)
                                                                onClicked: {
                                                                    const a = modelData.answer;
                                                                    row.decided = a;
                                                                    // An answer travels as JSON on the
                                                                    // reason line; a skipped question
                                                                    // says so rather than "denied".
                                                                    root.decide(pend.id, a,
                                                                        a === "answer" ? JSON.stringify(row.answers())
                                                                        : row.kind === "question" ? "The user skipped this question."
                                                                        : why.text);
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // The list fades out at whichever end has more, so a row
                        // cut off at the edge reads as "keeps going", not as a
                        // rendering fault.
                        Repeater {
                            model: [0, 1]
                            delegate: Rectangle {
                                required property int modelData
                                readonly property bool atTopEnd: modelData === 0
                                visible: atTopEnd ? !flick.atYBeginning : !flick.atYEnd
                                anchors { left: parent.left; right: parent.right }
                                y: atTopEnd ? 0 : parent.height - height
                                height: 28
                                z: 1
                                gradient: Gradient {
                                    GradientStop { position: 0.0
                                        color: Qt.rgba(root.ground.r, root.ground.g, root.ground.b, atTopEnd ? 1 : 0) }
                                    GradientStop { position: 1.0
                                        color: Qt.rgba(root.ground.r, root.ground.g, root.ground.b, atTopEnd ? 0 : 1) }
                                }
                            }
                        }

                        // Says an asking row is out of view and takes you to it.
                        Repeater {
                            model: [-1, 1]
                            delegate: Rectangle {
                                id: pill
                                required property int modelData
                                readonly property int n: modelData < 0 ? flick.offWaiting.up : flick.offWaiting.down
                                visible: n > 0
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: modelData < 0 ? 4 : parent.height - height - 4
                                z: 2
                                radius: root.rControl
                                implicitWidth: pt.implicitWidth + 20
                                implicitHeight: 22
                                color: Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, pma.containsMouse ? 1 : 0.88)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Text {
                                    id: pt
                                    anchors.centerIn: parent
                                    text: (pill.modelData < 0 ? "↑ " : "↓ ") + pill.n + " waiting"
                                    color: root.ground
                                    font { family: root.sans; pixelSize: 11; weight: Font.Medium }
                                }
                                MouseArea {
                                    id: pma
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onContainsMouseChanged: containsMouse ? win.hold(pma) : win.release(pma)
                                    Component.onDestruction: win.release(pma)
                                    onClicked: flick.revealWaiting(pill.modelData)
                                }
                            }
                        }
                    }

                    // The action bar: a second neutral layer under a hairline,
                    // full width. What the row under the cursor would do (or a
                    // count of who needs you), the limits, and settings. One
                    // line that never changes height, so nothing moves under
                    // the pointer.
                    Rectangle {
                        id: foot
                        Layout.fillWidth: true
                        implicitHeight: 36
                        color: root.sunk
                        // Square everywhere but the panel's own rounded corners,
                        // which on the bottom edge are not down here.
                        bottomLeftRadius: root.atTop ? root.rPanel : 0
                        bottomRightRadius: root.atTop ? root.rPanel : 0
                        Rectangle {
                            anchors { left: parent.left; right: parent.right; top: parent.top }
                            height: 1
                            color: Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.07)
                        }

                        RowLayout {
                            anchors { fill: parent; leftMargin: 14; rightMargin: 6 }
                            spacing: 14
                            Text {
                                readonly property int asking: root.tally("waiting")
                                Layout.fillWidth: true
                                text: win.hint !== "" ? win.hint
                                    : root.sessions.length + (root.sessions.length === 1 ? " session" : " sessions")
                                      + (asking ? "  ·  " + asking + (asking === 1 ? " needs you" : " need you") : "")
                                textFormat: Text.PlainText
                                color: win.hint === "" && asking ? root.signal_ : root.muted
                                elide: Text.ElideMiddle
                                font { family: root.sans; pixelSize: 11 }
                            }
                            Text {
                                // The cache only refreshes while a session renders its
                                // status line, so say so rather than show stale numbers
                                // as live.
                                readonly property double staleFor:
                                    root.usage ? root.usage.age + Math.max(0, root.clock - root.usageAt) : 0
                                visible: !!root.usage && staleFor > 120
                                text: Math.round(staleFor / 60) + "m old"
                                color: root.muted
                                font { family: root.sans; pixelSize: 11 }
                            }
                            Meter {
                                label: "5h"
                                d: root.usage ? root.usage.session : null
                            }
                            Meter {
                                label: "7d"
                                d: root.usage ? root.usage.week : null
                            }
                            // The way in to settings. Right-click works anywhere on
                            // the surface, but a gesture nobody can see is a gesture
                            // nobody finds.
                            Rectangle {
                                implicitWidth: 24
                                implicitHeight: 24
                                radius: root.rControl
                                color: gm.containsMouse ? Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.09) : "transparent"
                                Text {
                                    anchors.centerIn: parent
                                    text: "⚙"
                                    color: gm.containsMouse ? root.bright : root.muted
                                    font.pixelSize: 14
                                }
                                MouseArea {
                                    id: gm
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onContainsMouseChanged: containsMouse ? win.hold(gm) : win.release(gm)
                                    Component.onDestruction: win.release(gm)
                                    onClicked: root.settingsOpen = true
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------- the glow
    // A 10px lane only works if your eyes pass the bottom of the screen, so the
    // terminal a calling session runs in is outlined too: a thin lit border in
    // the window gap. It lasts until state.py sees that session's own tab
    // focused -- not its window, which here holds several sessions -- so each
    // clears separately and the ring goes out with the last tab that wanted you.
    //
    // The compositor draws it, through the beatglow Hyprland plugin
    // (`hyprctl beatglow ring`). Two earlier cuts were overlays: lighting every
    // screen edge was the whole screen shouting about one window, and a ring
    // drawn around the window's polled box stood still while a workspace swipe
    // slid the window away under it -- no client learns where a window is
    // mid-animation. Without the plugin the command fails quietly and the lane
    // and the chips still say it.
    readonly property var calling: sessions.filter(s => s.attn)
    function rank(st) { return st === "waiting" ? 3 : (st === "error" ? 2 : 1); }
    readonly property bool calledAny: calling.length > 0
    // One ring per window however many of its tabs are calling, in the most
    // demanding colour: blocked on you, then dead, then merely finished.
    readonly property var rings: {
        const by = {};
        for (const s of calling) {
            if (!s.win || s.win.full)
                continue;
            const r = by[s.win.addr];
            if (!r || rank(s.status) > rank(r.status))
                by[s.win.addr] = { status: s.status, win: s.win };
        }
        return Object.values(by);
    }
    // What the plugin was last told, address -> "r g b", so only changes go out.
    property var ringsSent: ({})
    onRingsChanged: {
        const want = {};
        for (const r of rings) {
            const c = statusTone(r.status);
            want[r.win.addr] = [c.r, c.g, c.b].map(v => v.toFixed(3)).join(" ");
        }
        const cmds = [];
        for (const a in want)
            if (ringsSent[a] !== want[a]) cmds.push("beatglow ring " + a + " " + want[a]);
        for (const a in ringsSent)
            if (!(a in want)) cmds.push("beatglow ring " + a);
        ringsSent = want;
        // Detached, one per change: a reused Process restarted mid-run kills
        // the call before it, and a lost "off" is a ring that never goes out.
        if (cmds.length)
            Quickshell.execDetached(["hyprctl", "--batch", cmds.join(" ; ")]);
    }
    // A restart forgets what it lit; put out anything a previous run left on.
    Component.onCompleted: Quickshell.execDetached(["hyprctl", "beatglow", "ring"])
    function callWord(st) {
        return st === "waiting" ? "wants you" : (st === "error" ? "failed" : "done");
    }

    Variants {
        model: root.monitors
        PanelWindow {
            id: glow
            required property var modelData
            screen: modelData
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "claude-island-glow"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            exclusionMode: ExclusionMode.Ignore
            anchors { top: true; bottom: true; left: true; right: true }
            color: "transparent"
            // Just the chips; the ring is the compositor's.
            visible: root.calledAny

            // Only the chips take the pointer; everywhere else clicks go through
            // to whatever is underneath. A null item is an empty region.
            mask: Region { item: chips.visible ? chips : null }

            // Which session, and since when: one chip each, just off the bar and
            // kept apart from it, so the bar itself stays a thin strip on the
            // edge. Click one to jump to its tab, which is also what clears it.
            // Hidden while the panel is up, since that lists them all anyway.
            Row {
                id: chips
                visible: !root.hovered && !root.announcing
                spacing: 8
                x: Math.round((parent.width - width) / 2)
                y: root.atTop ? root.grabH + 12 : parent.height - root.grabH - 12 - height

                // A fresh array per feed line, against the rule for lanes -- and
                // fine here: a chip holds no animation, no hover claim, nothing
                // a rebuild could lose.
                Repeater {
                    model: root.calling
                    delegate: Rectangle {
                        id: chip
                        required property var modelData
                        readonly property color tone: root.statusTone(modelData.status)
                        height: 30
                        width: chipRow.implicitWidth + 24
                        radius: root.rRow
                        color: chipMa.containsMouse ? Qt.lighter(root.ground, 1.15) : root.ground
                        border.width: 1
                        border.color: Qt.rgba(tone.r, tone.g, tone.b, chipMa.containsMouse ? 0.8 : 0.45)

                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 8
                            Rectangle {
                                width: 8; height: 8; radius: 4
                                anchors.verticalCenter: parent.verticalCenter
                                color: chip.tone
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: chip.modelData.title || chip.modelData.dir
                                textFormat: Text.PlainText
                                width: Math.min(implicitWidth, 260)
                                elide: Text.ElideRight
                                color: root.bright
                                font { family: root.sans; pixelSize: 13; weight: Font.Medium }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.callWord(chip.modelData.status) + " " + root.elapsed(chip.modelData.since)
                                color: chip.tone
                                font { family: root.sans; pixelSize: 12; weight: Font.Medium }
                            }
                        }

                        MouseArea {
                            id: chipMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.focusSession(chip.modelData.pid)
                        }
                    }
                }
            }
        }
    }
}
