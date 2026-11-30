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
    readonly property string sans: cfg.fontSans || Quickshell.env("CA_FONT_SANS") || "Cantarell"
    readonly property string mono: cfg.fontMono || Quickshell.env("CA_FONT_MONO") || "JetBrainsMono Nerd Font"

    // ------------------------------------------------------------ lane sizing
    readonly property int laneW:   cfg.laneWidth
    readonly property int laneGap:  4
    readonly property int barPad:   6
    readonly property int barH:    cfg.barHeight
    readonly property int grabH:   Math.max(18, barH + 8)  // generous, so the bar is easy to hit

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

    component LimitBar: RowLayout {
        property string label: ""
        property var d: null
        readonly property int pct: d ? d.pct : 0
        // The fill is animated through this fraction, never through its width.
        // A collapsed panel is laid out at zero width, so animating the width
        // directly meant every hover replayed the fill sweeping up from empty;
        // bound this way the width tracks the layout instantly and only a real
        // change in the number animates.
        property real frac: Math.min(1, pct / 100)
        Behavior on frac { NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
        visible: !!d
        spacing: 7

        Text {
            text: label
            color: root.muted
            font { family: root.mono; pixelSize: 9 }
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 3
            radius: 1.5
            color: root.edge
            Rectangle {
                width: parent.width * frac
                height: parent.height
                radius: 1.5
                color: root.pctTone(pct)
                Behavior on color { ColorAnimation { duration: 250 } }
            }
        }
        Text {
            text: pct + "%"
            color: root.text
            font { family: root.mono; pixelSize: 9 }
        }
        Text {
            text: d ? d.resets_in : ""
            color: root.muted
            font { family: root.mono; pixelSize: 9 }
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
            readonly property int barMinW: Math.round(panelW * 0.33)
            // What the session rows may take: the window, less the hitbox's
            // margin (12), the panel's padding (20) and the limits/settings foot.
            readonly property int rowsCap: Math.max(120, height - 32 - foot.implicitHeight)
            readonly property int barW: Math.max(
                barMinW,
                root.sessions.length * root.laneW
                    + Math.max(0, root.sessions.length - 1) * root.laneGap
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
            implicitHeight: 460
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
                width:  win.expanded ? panel.width + 8 : win.barW + 24
                height: win.expanded ? panel.targetH + 12 : root.grabH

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

            // ---------------------------------------------- collapsed: the meter
            Rectangle {
                id: meter
                anchors.horizontalCenter: parent.horizontalCenter
                y: root.atTop ? 0 : parent.height - height
                width: win.barW
                Behavior on width { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                height: root.barH
                // Flush with the screen edge, so only the two corners facing the
                // desktop round -- a fully rounded pill sitting on the edge reads
                // as floating. Per-corner radius needs Qt 6.7+; this is 6.11.
                topLeftRadius:     root.atTop ? 0 : 5
                topRightRadius:    root.atTop ? 0 : 5
                bottomLeftRadius:  root.atTop ? 5 : 0
                bottomRightRadius: root.atTop ? 5 : 0
                color: root.ink
                // No fade on expand. The panel is opaque, anchored to the same edge
                // and drawn after, so it simply covers this -- one surface rising,
                // rather than two things cross-dissolving into each other.

                // A rule along the inner edge rather than an outline around
                // everything: it separates the bar from the desktop without
                // drawing a box.
                Rectangle {
                    anchors { left: parent.left; right: parent.right
                              leftMargin: 5; rightMargin: 5 }
                    height: 1
                    y: root.atTop ? parent.height - height : 0
                    color: root.askingCount > 0
                           ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.55)
                           : root.edge
                    Behavior on color { ColorAnimation { duration: 300 } }
                }

                // Lanes share the bar's full width. Past the minimum width the bar
                // grows by a lane per session rather than subdividing what it has,
                // so opening a session never shrinks the others below laneW.
                RowLayout {
                    anchors { fill: parent; leftMargin: root.barPad; rightMargin: root.barPad }
                    spacing: root.laneGap

                    Repeater {
                        model: lanes
                        delegate: Item {
                            id: lane
                            required property var sess
                            readonly property string st: sess.status || "idle"
                            // Not readonly and not inline in the gradient: a
                            // Gradient's stops cannot animate, so the crossfade has
                            // to happen on the colour the stops are derived from.
                            property color tone: root.statusTone(st)
                            Behavior on tone { ColorAnimation { duration: 280 } }
                            readonly property bool busy: root.statusBusy(st)
                            // Carries the heartbeat. A finished turn you have not
                            // seen beats too, in its own colour -- a flat lane is
                            // what made "it finished" invisible in the first place.
                            readonly property bool asking: st === "waiting" || st === "done"
                            readonly property bool working: root.statusWorking(st)
                            Layout.fillWidth: true
                            Layout.preferredWidth: root.laneW
                            Layout.fillHeight: true

                            // Carries the heartbeat, so the bloom and the lane dim
                            // together instead of drifting out of step.
                            property real beat: 1.0

                            // The click target is the lane's whole column, not the
                            // few pixels it happens to be drawn at -- an idle lane
                            // is 2px tall and nobody can hit 2px on purpose.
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

                            // Lanes sit on the screen edge and grow upward, like a
                            // level meter -- so the bar's silhouette is the reading.
                            Rectangle {
                                id: fill
                                anchors { left: parent.left; right: parent.right }
                                y: root.atTop ? 0 : parent.height - height
                                topLeftRadius:     root.atTop ? 0 : 2
                                topRightRadius:    root.atTop ? 0 : 2
                                bottomLeftRadius:  root.atTop ? 2 : 0
                                bottomRightRadius: root.atTop ? 2 : 0
                                // The heartbeat deliberately does NOT touch this.
                                // Fading orange toward a near-black ground turns it
                                // brown however shallow the dip is -- dimming the
                                // colour was simply the wrong channel for it.

                                // Light spilling off the lane. A flat fill on a
                                // black strip reads as painted on; this reads as
                                // lit, and it is what makes a working session
                                // catch your eye without the lane getting taller.
                                // A gradient rectangle was the first attempt and
                                // looked like a smear, because a glow needs to fall
                                // off sideways too, not only upward.
                                layer.enabled: lane.busy
                                layer.effect: MultiEffect {
                                    shadowEnabled: true
                                    shadowColor: lane.tone
                                    shadowBlur: 1.0
                                    shadowVerticalOffset: root.atTop ? 2 : -2
                                    // The halo carries the beat instead. The lane
                                    // keeps its true colour and the light around it
                                    // is what swells, which reads as a beacon.
                                    shadowScale: lane.asking ? 1.00 + 0.14 * lane.beat : 1.06
                                    shadowOpacity: lane.asking ? 0.25 + 0.75 * lane.beat : 0.5
                                    Behavior on shadowOpacity {
                                        enabled: !lane.asking
                                        NumberAnimation { duration: 260 }
                                    }
                                }
                                // Brighter where it emerges: a lane lit from its own
                                // top edge, not a swatch of flat colour.
                                // Brightest where it emerges, which is the end
                                // away from the screen edge.
                                gradient: Gradient {
                                    GradientStop { position: 0.0
                                        color: root.atTop ? lane.tone : Qt.lighter(lane.tone, 1.22) }
                                    GradientStop { position: 1.0
                                        color: root.atTop ? Qt.lighter(lane.tone, 1.22) : lane.tone }
                                }

                                // Starts flat and rises once, so a session opening
                                // is a lane coming up rather than a lane appearing.
                                height: 0
                                Component.onCompleted: height = Qt.binding(function () {
                                    return root.statusRise(lane.st);
                                })
                                // A touch of overshoot: the lane arrives at its new
                                // level and settles, which reads as a meter rather
                                // than a value being set.
                                Behavior on height {
                                    NumberAnimation { duration: 340; easing.type: Easing.OutBack
                                                      easing.overshoot: 1.4 }
                                }
                            }

                                // Light travelling along the lane. The lane already
                            // says a session is working; this says it is still
                            // moving, which a static bar cannot. Only lanes that
                            // are actually producing get it -- putting it on a
                            // stalled or waiting lane would be a lie, and the
                            // waiting lane has the heartbeat to itself.
                            Item {
                                // Sits OUTSIDE the layered fill on purpose. Inside
                                // it, every frame of the sweep invalidated the layer
                                // and re-ran the glow's blur shader -- 3.5% of a
                                // core against 0.4% idle. Out here the blur stays
                                // cached and only this strip repaints.
                                anchors { left: parent.left; right: parent.right
                                          bottom: parent.bottom }
                                height: fill.height
                                clip: true
                                visible: lane.working
                                Rectangle {
                                    id: sheen
                                    width: Math.max(16, parent.width * 0.38)
                                    height: parent.height
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0.0; color: "transparent" }
                                        GradientStop { position: 0.5; color: Qt.rgba(1, 1, 1, 0.38) }
                                        GradientStop { position: 1.0; color: "transparent" }
                                    }
                                    SequentialAnimation on x {
                                        running: lane.working
                                        loops: Animation.Infinite
                                        NumberAnimation {
                                            from: -sheen.width
                                            to: lane.width + sheen.width
                                            duration: 1400
                                            easing.type: Easing.InOutSine
                                        }
                                        // A sweep with no gap reads as a progress
                                        // bar; the rest is what makes it a pulse of
                                        // light. The gap is also most of the cost
                                        // control -- the surface only repaints
                                        // while the sweep is moving, so the duty
                                        // cycle is the CPU bill. 1.4s on, 3s off.
                                        PauseAnimation { duration: 3000 }
                                    }
                                }
                            }

                            // Two quick beats and a rest -- a pulse, not a fade.
                            // A sine breath reads as "loading"; this reads as
                            // something asking for you, which is what it is.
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

            // ---------------------------------------------- expanded: the panel
            Rectangle {
                id: panel
                anchors.horizontalCenter: parent.horizontalCenter
                y: root.atTop ? 0 : parent.height - height
                width: win.panelW
                readonly property int targetH: body.implicitHeight + 20
                height: win.expanded ? targetH : 0
                topLeftRadius:     root.atTop ? 0 : 12
                topRightRadius:    root.atTop ? 0 : 12
                bottomLeftRadius:  root.atTop ? 12 : 0
                bottomRightRadius: root.atTop ? 12 : 0
                clip: true

                // Lit from the edge it emerges from, like the lanes. A single flat
                // slab of #1a1b26 is what made the panel read as a screenshot of a
                // panel.
                gradient: Gradient {
                    GradientStop { position: 0.0
                        color: root.atTop ? root.ink : Qt.lighter(root.base, 1.30) }
                    GradientStop { position: 0.5; color: root.base }
                    GradientStop { position: 1.0
                        color: root.atTop ? Qt.lighter(root.base, 1.30) : root.ink }
                }

                visible: height > 0
                // No opacity fade. The panel rises out of the bar and the bar is
                // still there underneath; fading it in as well made two surfaces
                // out of what should read as one.
                Behavior on height {
                    NumberAnimation { duration: 260; easing.type: Easing.OutBack
                                      easing.overshoot: 0.9 }
                }

                Rectangle {
                    anchors { left: parent.left; right: parent.right }
                    height: 1
                    y: root.atTop ? parent.height - height : 0
                    color: root.askingCount > 0
                           ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.6)
                           : Qt.rgba(root.bright.r, root.bright.g, root.bright.b, 0.14)
                    Behavior on color { ColorAnimation { duration: 300 } }
                }

                // The clock, riding the panel's own inner edge rather than taking
                // up room inside it. Only visible while the panel is showing itself
                // unasked, which is the only time it is about to leave unasked.
                Rectangle {
                    anchors.left: parent.left
                    height: 2
                    y: root.atTop ? parent.height - height : 0
                    width: parent.width * root.announceFrac
                    visible: root.announcing
                    color: root.signal_
                }

                ColumnLayout {
                    id: body
                    anchors { left: parent.left; right: parent.right; top: parent.top
                              topMargin: 11; leftMargin: 0; rightMargin: 0 }
                    spacing: 0

                    // The rows scroll inside whatever the window leaves them.
                    // The panel grew without bound and the window is a fixed
                    // height, so a fifth session pushed the first one off the
                    // top with nothing to say it was there -- and the one cut
                    // off could be the one asking.
                    Item {
                        id: rowsBox
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(rowsCol.implicitHeight, win.rowsCap)

                        Flickable {
                            id: flick
                            anchors.fill: parent
                            contentWidth: width
                            contentHeight: rowsCol.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            flickableDirection: Flickable.VerticalFlick

                            // Asking rows not wholly in view, by side. A row
                            // half in view counts as out: its buttons are the
                            // half you cannot see.
                            readonly property var offWaiting: {
                                let up = 0, down = 0;
                                for (let i = 0; i < rowsRep.count; i++) {
                                    const r = rowsRep.itemAt(i);
                                    if (!r || !r.pend) continue;
                                    if (r.y < contentY - 1) up++;
                                    else if (r.y + r.height > contentY + height + 1) down++;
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
                                const want = r.y < contentY ? r.y : r.y + r.height - height;
                                scrollAnim.to = Math.max(0, Math.min(contentHeight - height, want));
                                scrollAnim.restart();
                            }
                            // The nearest asking row out of view on that side.
                            function revealWaiting(dir) {
                                let hit = null;
                                for (let i = 0; i < rowsRep.count; i++) {
                                    const r = rowsRep.itemAt(i);
                                    if (!r || !r.pend) continue;
                                    if (dir < 0 && r.y < contentY - 1) hit = r;
                                    if (dir > 0 && r.y + r.height > contentY + height + 1) { hit = r; break; }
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
                                spacing: 0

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
                                            if (pendId) { flick.toReveal = row; revealTimer.restart(); }
                                        }
                                        Layout.fillWidth: true
                                        spacing: 0

                                        // One orchestrated reveal: rows come up in sequence
                                        // rather than the whole panel arriving at once, which
                                        // gives the eye an order to read them in. A row on its
                                        // way out of the model reports index -1, and a pause of
                                        // -45ms is a warning per frame, so the place in the
                                        // queue is floored rather than read raw.
                                        readonly property int place: Math.max(0, index)
                                        opacity: win.expanded ? 1 : 0
                                        Behavior on opacity {
                                            SequentialAnimation {
                                                PauseAnimation { duration: row.place * 45 }
                                                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                                            }
                                        }
                                        transform: Translate {
                                            y: win.expanded ? 0 : (root.atTop ? -7 : 7)
                                            Behavior on y {
                                                SequentialAnimation {
                                                    PauseAnimation { duration: row.place * 45 }
                                                    NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: index > 0
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 1
                                            Layout.leftMargin: 14
                                            Layout.rightMargin: 14
                                            Layout.topMargin: 3
                                            Layout.bottomMargin: 3
                                            color: root.edge
                                        }

                                        Rectangle {
                                            Layout.fillWidth: true
                                            implicitHeight: rowCol.implicitHeight + 18
                                            // Only the blocked session gets a ground, and it
                                            // is warm rather than a neutral lift -- the same
                                            // rationed hue as the lane, so the row that wants
                                            // you is the one warm thing on the panel.
                                            // On a click it takes the answer's colour for a
                                            // moment: you should see the decision land, not
                                            // just watch the row disappear a beat later.
                                            color: {
                                                if (row.decided === "allow")
                                                    return Qt.rgba(root.yes.r, root.yes.g, root.yes.b, 0.22);
                                                if (row.decided === "deny")
                                                    return Qt.rgba(root.no.r, root.no.g, root.no.b, 0.22);
                                                if (pend)
                                                    return Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.09);
                                                // A lift rather than a tint: the row you are
                                                // about to click should stand out without
                                                // borrowing a colour that already means
                                                // something on this panel.
                                                return rowMa.containsMouse ? Qt.rgba(1, 1, 1, 0.045)
                                                                           : "transparent";
                                            }
                                            Behavior on color { ColorAnimation { duration: 130 } }

                                            // The row's own lane colour, on the edge the bar
                                            // would be on -- so a row under the cursor is tied
                                            // back to the lane it came from.
                                            Rectangle {
                                                anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                                                width: 2
                                                color: root.statusTone(row.st)
                                                opacity: rowMa.containsMouse ? 1 : 0
                                                Behavior on opacity { NumberAnimation { duration: 140 } }
                                                Behavior on color { ColorAnimation { duration: 280 } }
                                            }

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
                                                        win.hint = row.sess.pid
                                                            ? "Click to focus " + root.tilde(row.sess.cwd)
                                                            : root.tilde(row.sess.cwd);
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

                                            ColumnLayout {
                                                id: rowCol
                                                anchors { left: parent.left; right: parent.right; top: parent.top
                                                          leftMargin: 14; rightMargin: 14; topMargin: 9 }
                                                spacing: 3

                                                // Title and location belong together -- which
                                                // project this is answers "whose session?"
                                                // faster than the name alone.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        text: sess.title
                                                        color: root.bright
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                        font { family: root.sans; pixelSize: 13; weight: Font.DemiBold }
                                                    }
                                                    Text {
                                                        text: sess.dir
                                                        color: root.muted
                                                        font { family: root.mono; pixelSize: 10 }
                                                    }
                                                }

                                                // One timer per line, and the live one carries
                                                // the status it belongs to. Two bare durations
                                                // side by side told you nothing about either.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        // A waiting with no request behind it is
                                                        // Claude Code prompting in its own
                                                        // terminal -- the island was told it is
                                                        // happening but has nothing to answer
                                                        // with, and showing a bare "waiting"
                                                        // with no buttons reads as a dead alert.
                                                        text: pend ? ("wants " + pend.tool)
                                                                   : (st === "waiting" ? "waiting in terminal" : st)
                                                        color: root.statusInk(st)
                                                        Behavior on color { ColorAnimation { duration: 280 } }
                                                        font { family: root.mono; pixelSize: 10
                                                               weight: root.statusBusy(st) ? Font.Medium : Font.Normal }
                                                    }
                                                    Text {
                                                        text: root.elapsed(sess.since)
                                                        color: root.statusBusy(st) ? root.text : root.muted
                                                        font { family: root.mono; pixelSize: 10 }
                                                    }
                                                    Item { Layout.fillWidth: true }
                                                    Text {
                                                        visible: sess.pmode !== ""
                                                        text: sess.pmode
                                                        color: sess.pmode === "bypassPermissions" ? root.no : root.muted
                                                        font { family: root.mono; pixelSize: 9 }
                                                    }
                                                    // A session that has fanned out is doing
                                                    // more than its own status suggests, and
                                                    // that is worth seeing before you judge how
                                                    // long it has been busy.
                                                    Text {
                                                        visible: sess.agents > 0
                                                        text: sess.agents + (sess.agents === 1 ? " agent" : " agents")
                                                        color: root.flow
                                                        font { family: root.mono; pixelSize: 9 }
                                                    }
                                                    Text {
                                                        visible: sess.model !== ""
                                                        text: root.shortModel(sess.model)
                                                        color: root.muted
                                                        font { family: root.mono; pixelSize: 9 }
                                                    }
                                                    Text {
                                                        visible: sess.turn_ms > 0 && !pend
                                                        text: "last turn " + root.shortMs(sess.turn_ms)
                                                        color: root.muted
                                                        font { family: root.mono; pixelSize: 9 }
                                                    }
                                                }

                                                Text {
                                                    visible: !pend && sess.last !== ""
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 4
                                                    text: sess.last
                                                    // Light rather than dim: the prompt is the
                                                    // one line you actually read, so it keeps
                                                    // its contrast and gives up weight instead.
                                                    color: root.text
                                                    wrapMode: Text.Wrap
                                                    maximumLineCount: 2
                                                    elide: Text.ElideRight
                                                    font { family: root.sans; pixelSize: 11; weight: Font.Light }
                                                }

                                                Text {
                                                    visible: !!pend
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 4
                                                    text: pend ? pend.body : ""
                                                    color: root.text
                                                    wrapMode: Text.Wrap
                                                    maximumLineCount: 4
                                                    elide: Text.ElideRight
                                                    font { family: root.mono; pixelSize: 11 }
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
                                                    font { family: root.sans; pixelSize: 11 }
                                                }

                                                // Optional note back to Claude. On a deny this
                                                // is the useful half -- "not on prod, use the
                                                // stage profile" tells it what to do instead,
                                                // where a bare refusal just makes it guess.
                                                Rectangle {
                                                    visible: !!pend
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 7
                                                    implicitHeight: 27
                                                    radius: 6
                                                    color: Qt.rgba(0, 0, 0, 0.22)
                                                    border.width: 1
                                                    border.color: why.activeFocus
                                                        ? Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.55)
                                                        : root.edge
                                                    Behavior on border.color { ColorAnimation { duration: 120 } }

                                                    TextInput {
                                                        id: why
                                                        anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                                                        verticalAlignment: TextInput.AlignVCenter
                                                        color: root.text
                                                        selectionColor: Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b, 0.35)
                                                        selectedTextColor: root.bright
                                                        selectByMouse: true
                                                        clip: true
                                                        maximumLength: 400
                                                        font { family: root.sans; pixelSize: 11 }
                                                        // Deliberately does nothing on Enter.
                                                        // Two buttons means Enter has no
                                                        // unambiguous target, and guessing one
                                                        // is how a keystroke becomes an approval.
                                                        Keys.onEscapePressed: focus = false
                                                    }
                                                    Text {
                                                        anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                                                        verticalAlignment: Text.AlignVCenter
                                                        visible: why.text === "" && !why.activeFocus
                                                        text: "Reason (optional) — sent back to Claude"
                                                        color: root.muted
                                                        font { family: root.sans; pixelSize: 11 }
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.IBeamCursor
                                                        acceptedButtons: Qt.LeftButton
                                                        onClicked: function (m) { why.forceActiveFocus(); }
                                                        z: -1
                                                    }
                                                }

                                                RowLayout {
                                                    visible: !!pend
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 6
                                                    spacing: 8
                                                    Text {
                                                        text: root.tilde(sess.cwd)
                                                        color: root.muted
                                                        elide: Text.ElideLeft
                                                        Layout.fillWidth: true
                                                        font { family: root.mono; pixelSize: 9 }
                                                    }
                                                    Repeater {
                                                        model: [
                                                            { label: "Deny",  answer: "deny",  col: root.no },
                                                            { label: "Allow", answer: "allow", col: root.yes }
                                                        ]
                                                        delegate: Rectangle {
                                                            id: btn
                                                            required property var modelData
                                                            readonly property bool chosen: row.decided === modelData.answer
                                                            readonly property bool dropped: row.decided !== "" && !chosen
                                                            radius: 6
                                                            implicitWidth: bt.implicitWidth + 24
                                                            implicitHeight: 25
                                                            color: Qt.rgba(modelData.col.r, modelData.col.g, modelData.col.b,
                                                                           chosen ? 0.9 : (bma.containsMouse ? 0.22 : 0.10))
                                                            border.width: 1
                                                            border.color: Qt.rgba(modelData.col.r, modelData.col.g, modelData.col.b,
                                                                                  chosen ? 1.0 : (bma.containsMouse ? 0.7 : 0.35))
                                                            // The button not taken steps back
                                                            // rather than vanishing, so the one
                                                            // you picked is unambiguous.
                                                            opacity: dropped ? 0.25 : 1
                                                            scale: chosen ? 1.06 : (bma.containsMouse ? 1.03 : 1.0)
                                                            Behavior on color        { ColorAnimation  { duration: 120 } }
                                                            Behavior on border.color { ColorAnimation  { duration: 120 } }
                                                            Behavior on opacity      { NumberAnimation { duration: 120 } }
                                                            Behavior on scale {
                                                                NumberAnimation { duration: 150; easing.type: Easing.OutBack
                                                                                  easing.overshoot: 2.5 }
                                                            }
                                                            Text {
                                                                id: bt
                                                                anchors.centerIn: parent
                                                                text: modelData.label
                                                                // Fills solid on the answer, so
                                                                // the label flips to read against
                                                                // it rather than disappearing.
                                                                color: btn.chosen ? root.ink : modelData.col
                                                                Behavior on color { ColorAnimation { duration: 120 } }
                                                                font { family: root.sans; pixelSize: 12; weight: Font.DemiBold }
                                                            }
                                                            MouseArea {
                                                                id: bma
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                enabled: row.decided === ""
                                                                // Answering disables this area
                                                                // and then the feed deletes it,
                                                                // both with the pointer on top.
                                                                onContainsMouseChanged: containsMouse ? win.hold(bma) : win.release(bma)
                                                                Component.onDestruction: win.release(bma)
                                                                onClicked: {
                                                                    row.decided = modelData.answer;
                                                                    root.decide(pend.id, modelData.answer, why.text);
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
                                radius: height / 2
                                implicitWidth: pt.implicitWidth + 18
                                implicitHeight: 19
                                color: Qt.rgba(root.base.r, root.base.g, root.base.b, 0.94)
                                border.width: 1
                                border.color: Qt.rgba(root.signal_.r, root.signal_.g, root.signal_.b,
                                                      pma.containsMouse ? 0.9 : 0.5)
                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                Text {
                                    id: pt
                                    anchors.centerIn: parent
                                    text: (pill.modelData < 0 ? "↑ " : "↓ ") + pill.n + " waiting"
                                    color: root.signal_
                                    font { family: root.mono; pixelSize: 10; weight: Font.Medium }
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

                    ColumnLayout {
                        id: foot
                        Layout.fillWidth: true
                        spacing: 0

                        // ------------------------------------------------- limits
                        Rectangle {
                            visible: !!root.usage
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            Layout.leftMargin: 14
                            Layout.rightMargin: 14
                            Layout.topMargin: 8
                            color: root.edge
                        }

                        RowLayout {
                            visible: !!root.usage
                            Layout.fillWidth: true
                            Layout.leftMargin: 14
                            Layout.rightMargin: 14
                            Layout.topMargin: 9
                            Layout.bottomMargin: 1
                            spacing: 18

                            LimitBar {
                                Layout.fillWidth: true
                                label: "5h"
                                d: root.usage ? root.usage.session : null
                            }
                            LimitBar {
                                Layout.fillWidth: true
                                label: "7d"
                                d: root.usage ? root.usage.week : null
                            }
                        }

                        Text {
                            // The cache only refreshes while a session renders its status
                            // line, so say so rather than showing stale numbers as live.
                            readonly property double staleFor:
                                root.usage ? root.usage.age + Math.max(0, root.clock - root.usageAt) : 0
                            visible: !!root.usage && staleFor > 120
                            Layout.leftMargin: 14
                            Layout.topMargin: 4
                            text: "limits last read " + Math.round(staleFor / 60) + "m ago"
                            color: root.muted
                            font { family: root.sans; pixelSize: 10 }
                        }

                        // The way in. Right-click works anywhere on the surface, but
                        // a gesture nobody can see is a gesture nobody finds, so the
                        // panel says so once it is open.
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.leftMargin: 14
                            Layout.rightMargin: 14
                            Layout.topMargin: 9
                            Layout.bottomMargin: 1
                            spacing: 8

                            Text {
                                Layout.fillWidth: true
                                text: win.hint
                                color: root.muted
                                elide: Text.ElideMiddle
                                opacity: win.hint === "" ? 0 : 1
                                Behavior on opacity { NumberAnimation { duration: 140 } }
                                font { family: root.sans; pixelSize: 10 }
                            }

                            Text {
                                id: gear
                                text: "settings"
                                color: gm.containsMouse ? root.bright : root.muted
                                Behavior on color { ColorAnimation { duration: 120 } }
                                font { family: root.sans; pixelSize: 10
                                       underline: gm.containsMouse }
                                MouseArea {
                                    id: gm
                                    anchors { fill: parent; margins: -6 }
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
    // and chips still say it.
    readonly property var calling: sessions.filter(s => s.attn)
    readonly property bool calledAny: calling.length > 0
    function rank(st) { return st === "waiting" ? 3 : (st === "error" ? 2 : 1); }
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
            // Just the chips now; the ring is the compositor's.
            visible: root.calledAny

            // Only the chips take the pointer; everywhere else clicks go through
            // to whatever is underneath. A null item is an empty region.
            mask: Region { item: chips.visible ? chips : null }

            // Which session, and since when: one chip each, just off the bar.
            // Click one to jump to its tab, which is also what clears it. Hidden
            // while the island panel is up, since that lists them all anyway.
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
                        height: 28
                        width: chipRow.implicitWidth + 24
                        radius: height / 2
                        color: Qt.rgba(root.base.r, root.base.g, root.base.b, 0.94)
                        border.width: 1
                        border.color: Qt.rgba(tone.r, tone.g, tone.b, chipMa.containsMouse ? 1 : 0.6)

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
                                width: Math.min(implicitWidth, 260)
                                elide: Text.ElideRight
                                color: root.bright
                                font { family: root.sans; pixelSize: 13 }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.callWord(chip.modelData.status) + " " + root.elapsed(chip.modelData.since)
                                color: chip.tone
                                font { family: root.mono; pixelSize: 12 }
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
