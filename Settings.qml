// The settings window: one place to change what the surface looks like and
// where it sits, writing the same config.json the surface is already watching.
// There is no apply button and no second channel -- every control writes the
// file, the surface reloads it, and you watch the bar change behind the window.
//
// The controls are hand-built rather than QtQuick.Controls. They have to sit
// next to the bar they are configuring, and the Basic style does not; these are
// the same rectangles, the same radii and the same two typefaces the surface
// uses, so the window reads as part of it.
import QtQuick
import QtQuick.Layouts
import Quickshell
import "themes.js" as Themes

FloatingWindow {
    id: sw

    // The island itself: the live palette, the current config, and the writer.
    required property var isl

    title: "claude-island"
    implicitWidth: 520
    implicitHeight: 680
    minimumSize.width: 420
    minimumSize.height: 420
    color: isl.base

    // ------------------------------------------------------------- primitives

    component Heading: Text {
        Layout.fillWidth: true
        Layout.topMargin: 20
        Layout.bottomMargin: 4
        color: sw.isl.bright
        font { family: sw.isl.sans; pixelSize: 13; weight: Font.Medium }
    }

    component Note: Text {
        Layout.fillWidth: true
        Layout.bottomMargin: 6
        color: sw.isl.muted
        wrapMode: Text.Wrap
        font { family: sw.isl.sans; pixelSize: 12 }
    }

    component Rule: Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 1
        Layout.topMargin: 16
        color: Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.07)
    }

    // A row of mutually exclusive choices. Wide enough to read, never a dropdown
    // -- there are never more than a handful and hiding them behind a click is
    // how a settings window stops telling you what it can do.
    component Seg: Rectangle {
        property var options: []        // [{ label, value }]
        property var current: null
        signal picked(var value)
        Layout.fillWidth: true
        implicitHeight: 32
        radius: sw.isl.rControl
        color: sw.isl.sunk
        RowLayout {
            anchors { fill: parent; margins: 3 }
            spacing: 3
            Repeater {
                model: options
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool on: modelData.value === current
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: sw.isl.rControl - 2
                    color: on ? Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.11)
                              : (ma.containsMouse ? Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.04) : "transparent")
                    Behavior on color { ColorAnimation { duration: 100 } }
                    Text {
                        anchors.centerIn: parent
                        text: modelData.label
                        color: on ? sw.isl.bright : sw.isl.muted
                        font { family: sw.isl.sans; pixelSize: 12; weight: Font.Medium }
                    }
                    MouseArea {
                        id: ma
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: picked(modelData.value)
                    }
                }
            }
        }
    }

    // A selectable list row, the same shape as a session row on the island.
    component Choice: Rectangle {
        property bool on: false
        property alias hovered: chm.containsMouse
        signal chosen()
        Layout.fillWidth: true
        implicitHeight: 34
        radius: sw.isl.rRow
        color: on ? Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.09)
                  : (chm.containsMouse ? Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.045) : "transparent")
        Behavior on color { ColorAnimation { duration: 100 } }
        MouseArea {
            id: chm
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.chosen()
        }
    }

    // Label, track, number. Dragging anywhere on the track moves it -- a handle
    // you have to hit exactly is a control that fights you.
    component Slide: RowLayout {
        property string label: ""
        property int from: 0
        property int to: 100
        property int value: 0
        property string suffix: ""
        property string zeroLabel: ""   // what 0 means, when it means something
        signal moved(int v)
        Layout.fillWidth: true
        spacing: 10

        Text {
            Layout.preferredWidth: 96
            text: label
            color: sw.isl.text
            font { family: sw.isl.sans; pixelSize: 12 }
        }
        Rectangle {
            id: track
            Layout.fillWidth: true
            implicitHeight: 4
            radius: 2
            color: Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.10)
            Rectangle {
                width: parent.width * Math.max(0, Math.min(1, (value - from) / (to - from)))
                height: parent.height
                radius: 2
                color: sw.isl.flow
            }
            Rectangle {
                x: parent.width * Math.max(0, Math.min(1, (value - from) / (to - from))) - width / 2
                anchors.verticalCenter: parent.verticalCenter
                width: 14; height: 14; radius: 7
                color: sw.isl.bright
                border.width: 3
                border.color: sw.isl.base
            }
            MouseArea {
                id: sma
                anchors.fill: parent
                anchors.margins: -10
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                function set(mx) {
                    const f = Math.max(0, Math.min(1, mx / track.width));
                    moved(Math.round(from + f * (to - from)));
                }
                onPressed: function (m) { set(m.x); }
                onPositionChanged: function (m) { if (pressed) set(m.x); }
            }
        }
        Text {
            Layout.preferredWidth: 54
            horizontalAlignment: Text.AlignRight
            text: (value === 0 && zeroLabel) ? zeroLabel : value + suffix
            color: sw.isl.muted
            font { family: sw.isl.sans; pixelSize: 12; features: { "tnum": 1 } }
        }
    }

    component Field: Rectangle {
        property string label: ""
        property string value: ""
        property string placeholder: ""
        signal committed(string v)
        Layout.fillWidth: true
        implicitHeight: 30
        radius: sw.isl.rControl
        color: sw.isl.sunk
        border.width: 1
        border.color: inp.activeFocus
            ? Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.35)
            : Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, 0.07)
        Behavior on border.color { ColorAnimation { duration: 110 } }
        TextInput {
            id: inp
            anchors { fill: parent; leftMargin: 9; rightMargin: 9 }
            verticalAlignment: TextInput.AlignVCenter
            text: value
            color: sw.isl.text
            selectByMouse: true
            clip: true
            font { family: sw.isl.sans; pixelSize: 12 }
            onEditingFinished: committed(text)
            Keys.onReturnPressed: { committed(text); focus = false; }
            Keys.onEscapePressed: { text = value; focus = false; }
        }
        Text {
            anchors { fill: parent; leftMargin: 9; rightMargin: 9 }
            verticalAlignment: Text.AlignVCenter
            visible: inp.text === "" && !inp.activeFocus
            text: placeholder
            color: sw.isl.muted
            font { family: sw.isl.sans; pixelSize: 12 }
        }
    }

    component Btn: Rectangle {
        property string label: ""
        property color tint: sw.isl.bright
        signal clicked()
        implicitWidth: bl.implicitWidth + 24
        implicitHeight: 28
        radius: sw.isl.rControl
        color: Qt.rgba(sw.isl.bright.r, sw.isl.bright.g, sw.isl.bright.b, bm.containsMouse ? 0.13 : 0.07)
        Behavior on color { ColorAnimation { duration: 110 } }
        Text {
            id: bl
            anchors.centerIn: parent
            text: label
            color: tint
            font { family: sw.isl.sans; pixelSize: 12; weight: Font.Medium }
        }
        MouseArea {
            id: bm
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.clicked()
        }
    }

    // ------------------------------------------------------------------ state
    readonly property var cfg: isl.cfg
    readonly property var pal: Themes.palette(isl.cfg)

    function put(key, value) {
        isl.setCfg(key, value);
    }

    function putColor(key, hex) {
        const next = {};
        for (const k in (cfg.colors || {}))
            next[k] = cfg.colors[k];
        const clean = (hex || "").trim();
        if (/^#[0-9a-fA-F]{6}$/.test(clean))
            next[key] = clean.toLowerCase();
        else
            delete next[key];
        put("colors", next);
    }

    // ----------------------------------------------------------------- layout
    Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: form.implicitHeight + 36
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: form
            anchors { left: parent.left; right: parent.right; top: parent.top
                      leftMargin: 20; rightMargin: 20; topMargin: 16 }
            spacing: 4

            Text {
                Layout.fillWidth: true
                text: "Settings"
                color: sw.isl.bright
                font { family: sw.isl.sans; pixelSize: 18; weight: Font.DemiBold }
            }
            Text {
                Layout.fillWidth: true
                Layout.bottomMargin: 4
                text: "Changes are saved as you make them and take effect immediately."
                color: sw.isl.muted
                wrapMode: Text.Wrap
                font { family: sw.isl.sans; pixelSize: 12 }
            }

            // ---------------------------------------------------------- theme
            Heading { text: "Theme" }

            Repeater {
                model: Themes.themeNames
                delegate: Choice {
                    required property var modelData
                    readonly property var preset: Themes.presets[modelData]
                    on: modelData === sw.cfg.theme
                    onChosen: sw.put("theme", modelData)

                    RowLayout {
                        anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                        spacing: 6
                        Text {
                            Layout.preferredWidth: 16
                            text: parent.parent.on ? "✓" : ""
                            color: sw.isl.bright
                            font { family: sw.isl.sans; pixelSize: 12; weight: Font.Bold }
                        }
                        Text {
                            Layout.fillWidth: true
                            text: modelData
                            color: parent.parent.on ? sw.isl.bright : sw.isl.text
                            font { family: sw.isl.sans; pixelSize: 13 }
                        }
                        // The palette itself is the label: the four hues the
                        // island actually spends, as the status dots it draws.
                        Repeater {
                            model: ["flow", "mull", "signal_", "fault"]
                            delegate: Rectangle {
                                required property var modelData
                                width: 10; height: 10; radius: 5
                                color: preset[modelData]
                            }
                        }
                    }
                }
            }

            // --------------------------------------------------------- colour
            Heading { text: "Colours" }
            Note {
                text: Object.keys(sw.cfg.colors || {}).length
                      ? "Overrides sit on top of the theme. Clear a field to go back to it."
                      : "Six-digit hex. Anything you set here overrides the theme above."
            }

            Repeater {
                model: Themes.keys
                delegate: RowLayout {
                    required property var modelData
                    readonly property bool overridden: !!(sw.cfg.colors || {})[modelData]
                    Layout.fillWidth: true
                    spacing: 10

                    Rectangle {
                        implicitWidth: 20; implicitHeight: 20; radius: 10
                        color: sw.pal[modelData]
                        border.width: 1
                        border.color: Qt.rgba(1, 1, 1, 0.15)
                    }
                    Text {
                        Layout.fillWidth: true
                        text: Themes.labels[modelData]
                        color: overridden ? sw.isl.bright : sw.isl.text
                        font { family: sw.isl.sans; pixelSize: 12 }
                    }
                    Field {
                        Layout.preferredWidth: 108
                        Layout.fillWidth: false
                        value: sw.pal[modelData]
                        placeholder: "#000000"
                        onCommitted: function (v) { sw.putColor(modelData, v); }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 8
                Btn {
                    label: "Clear colour overrides"
                    onClicked: sw.put("colors", ({}))
                }
                Item { Layout.fillWidth: true }
            }

            Rule {}

            // ------------------------------------------------------- position
            Heading { text: "Position" }
            Seg {
                options: [{ label: "Bottom edge", value: "bottom" },
                          { label: "Top edge", value: "top" }]
                current: sw.cfg.position
                onPicked: function (v) { sw.put("position", v); }
            }

            Heading { text: "Monitors" }
            Note { text: "The bar is drawn on every screen unless you narrow it here." }

            Choice {
                on: sw.cfg.monitors === "all"
                onChosen: sw.put("monitors", "all")
                RowLayout {
                    anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                    spacing: 6
                    Text {
                        Layout.preferredWidth: 16
                        text: parent.parent.on ? "✓" : ""
                        color: sw.isl.bright
                        font { family: sw.isl.sans; pixelSize: 12; weight: Font.Bold }
                    }
                    Text {
                        Layout.fillWidth: true
                        text: "All monitors"
                        color: parent.parent.on ? sw.isl.bright : sw.isl.text
                        font { family: sw.isl.sans; pixelSize: 13 }
                    }
                }
            }

            Repeater {
                model: Quickshell.screens
                delegate: Choice {
                    required property var modelData
                    readonly property var list: sw.cfg.monitors === "all" ? [] : sw.cfg.monitors
                    on: list.indexOf(modelData.name) >= 0
                    onChosen: {
                        const next = list.slice();
                        const at = next.indexOf(modelData.name);
                        if (at >= 0)
                            next.splice(at, 1);
                        else
                            next.push(modelData.name);
                        sw.put("monitors", next.length ? next : "all");
                    }
                    RowLayout {
                        anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                        spacing: 6
                        Text {
                            Layout.preferredWidth: 16
                            text: parent.parent.on ? "✓" : ""
                            color: sw.isl.bright
                            font { family: sw.isl.sans; pixelSize: 12; weight: Font.Bold }
                        }
                        Text {
                            Layout.fillWidth: true
                            text: modelData.name
                            color: parent.parent.on ? sw.isl.bright : sw.isl.text
                            font { family: sw.isl.sans; pixelSize: 13 }
                        }
                        Text {
                            text: modelData.width + "×" + modelData.height
                            color: sw.isl.muted
                            font { family: sw.isl.sans; pixelSize: 12 }
                        }
                    }
                }
            }

            Rule {}

            // ----------------------------------------------------------- size
            Heading { text: "Size" }

            Slide {
                label: "Lane width"; from: 24; to: 96; suffix: "px"
                value: sw.cfg.laneWidth
                onMoved: function (v) { sw.put("laneWidth", v); }
            }
            Slide {
                label: "Bar height"; from: 6; to: 24; suffix: "px"
                value: sw.cfg.barHeight
                onMoved: function (v) { sw.put("barHeight", v); }
            }
            Slide {
                label: "Panel width"; from: 0; to: 900; suffix: "px"
                zeroLabel: "auto"
                value: sw.cfg.panelWidth
                onMoved: function (v) { sw.put("panelWidth", v < 360 ? 0 : v); }
            }
            Note {
                Layout.topMargin: 2
                text: "Auto takes a share of each screen, so a wide monitor gets a wider panel."
            }

            Heading { text: "Timing" }
            Slide {
                label: "Prompt shows for"; from: 2000; to: 20000; suffix: "ms"
                value: sw.cfg.announceMs
                onMoved: function (v) { sw.put("announceMs", Math.round(v / 500) * 500); }
            }
            Note {
                Layout.topMargin: 2
                text: "How long a new prompt holds the panel open before it folds back to the bar. Hovering cancels the countdown."
            }

            Heading { text: "When you are already there" }
            Seg {
                options: [{ label: "Ask on the island too", value: false },
                          { label: "Leave it to the terminal", value: true }]
                current: sw.cfg.skipWhenFocused === true
                onPicked: function (v) { sw.put("skipWhenFocused", v); }
            }
            Note {
                Layout.topMargin: 2
                text: "A prompt that arrives while you are looking at the session that raised it is already on your screen. The lane still turns warm; the panel stays shut and you answer in the terminal. Only a confident match counts: when the tab cannot be told apart, the island asks."
            }

            Rule {}

            // ---------------------------------------------------------- fonts
            Heading { text: "Fonts" }
            Note { text: "One for what a person meant, one for what the machine is doing." }

            Field {
                value: sw.cfg.fontSans
                placeholder: "Cantarell"
                onCommitted: function (v) { sw.put("fontSans", v.trim()); }
            }
            Field {
                Layout.topMargin: 6
                value: sw.cfg.fontMono
                placeholder: "JetBrainsMono Nerd Font"
                onCommitted: function (v) { sw.put("fontMono", v.trim()); }
            }

            Rule {}

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 12
                Layout.bottomMargin: 20
                spacing: 10
                Text {
                    Layout.fillWidth: true
                    text: sw.isl.cfgPath.replace(Quickshell.env("HOME") || "", "~")
                    color: sw.isl.muted
                    elide: Text.ElideMiddle
                    font { family: sw.isl.sans; pixelSize: 11 }
                }
                Btn {
                    label: "Reset everything"
                    tint: sw.isl.no
                    onClicked: sw.isl.saveCfg({})
                }
                Btn {
                    label: "Close"
                    onClicked: sw.isl.settingsOpen = false
                }
            }
        }
    }
}
