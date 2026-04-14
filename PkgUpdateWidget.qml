import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    // ── State ────────────────────────────────────────────────────────────────
    property var aptUpdates: []
    property var flatpakUpdates: []
    property bool aptChecking: true
    property bool flatpakChecking: true
    property bool aptListComplete: false
    property bool flatpakListComplete: false

    // ── Settings (from plugin data) ───────────────────────────────────────────
    property string terminalApp: pluginData.terminalApp || "alacritty"
    property int refreshMins: pluginData.refreshMins || 60
    property bool showFlatpak: pluginData.showFlatpak !== undefined ? pluginData.showFlatpak : true

    property int totalUpdates: aptUpdates.length + (showFlatpak ? flatpakUpdates.length : 0)

    popoutWidth: 480

    // ── Debounce timer for height animations ─────────────────────────────────
    property int pendingAptHeight: 0
    property int pendingFlatpakHeight: 0

    Timer {
        id: aptHeightDebounce
        interval: 150
        onTriggered: {
            if (root.aptChecking) {
                aptContainer.height = 52
                } else if (root.aptUpdates.length === 0) {
                aptContainer.height = 46
                } else {
                    aptContainer.height = Math.min(root.aptUpdates.length * 38 + 8, 180)
            }
        }
    }

    Timer {
        id: flatpakHeightDebounce
        interval: 150
        onTriggered: {
            if (root.flatpakChecking) {
                flatpakContainer.height = 52
            } else if (root.flatpakUpdates.length === 0) {
                flatpakContainer.height = 46
            } else {
                flatpakContainer.height = Math.min(root.flatpakUpdates.length * 38 + 8, 180)
            }
        }
    }

    // ── Periodic refresh ──────────────────────────────────────────────────────
    Timer {
        interval: root.refreshMins * 60000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.checkUpdates()
    }

    // ── Update check functions ───────────────────────────────────────────────
    function checkUpdates() {
        root.aptChecking = true
        root.aptListComplete = false
        root.aptUpdates = []
        // Prefer PackageKit's `pkcon` for checking updates; fallback to apt if nothing returned
        Proc.runCommand("pkgUpdate.pkcon", ["sh", "-c", "LC_ALL=C pkcon get-updates 2>/dev/null"], (stdout, exitCode) => {
            const pkconList = parsePkconPackages(stdout)
            if (!pkconList || pkconList.length === 0) {
                Proc.runCommand("pkgUpdate.apt", ["sh", "-c", "LC_ALL=C apt list --upgradable 2>/dev/null"], (aptOut, aptCode) => {
                    root.aptUpdates = parseAptPackages(aptOut)
                    root.aptChecking = false
                    root.aptListComplete = true
                    aptHeightDebounce.restart()
                }, 5000)
            } else {
                root.aptUpdates = pkconList
                root.aptChecking = false
                root.aptListComplete = true
                aptHeightDebounce.restart()
            }
        }, 5000)

        if (root.showFlatpak) {
            root.flatpakChecking = true
            root.flatpakListComplete = false
            root.flatpakUpdates = []
            Proc.runCommand("pkgUpdate.flatpakInstalled", ["sh", "-c", "flatpak list --columns=application,version 2>/dev/null"], (installedOut, installedCode) => {
                const installed = {}
                if (installedOut && installedOut.trim()) {
                    installedOut.trim().split('\n').forEach(line => {
                        const parts = line.trim().split('\t')
                        if (parts.length >= 2) {
                            const key = parts[0]
                            const val = parts[1]
                            const lkey = key.toLowerCase()
                            // Skip header-like lines in various locales (Application, Nome, Listando...)
                            if (lkey.indexOf('application') === -1 && lkey.indexOf('aplicaci') === -1 && lkey.indexOf('nome') === -1 && lkey.indexOf('list') === -1) {
                                installed[key] = val
                            }
                        }
                    })
                }
                Proc.runCommand("pkgUpdate.flatpakUpdates", ["sh", "-c", "flatpak remote-ls --updates 2>/dev/null"], (updatesOut, updatesCode) => {
                    const rawUpdates = parseFlatpakApps(updatesOut)
                    root.flatpakUpdates = rawUpdates.filter(app => {
                        if (!app.name || app.name.length === 0)
                            return false
                        // Try exact match first
                        var installedVersion = installed[app.name]
                        // Try approximate matches (some outputs use different IDs/names)
                        if ((!installedVersion || installedVersion.length === 0) && Object.keys(installed).length > 0) {
                            const found = Object.keys(installed).find(k => k === app.name || k.indexOf(app.name) !== -1 || app.name.indexOf(k) !== -1)
                            if (found) installedVersion = installed[found]
                        }
                        if (!installedVersion || installedVersion.length === 0)
                            return false
                        return true
                    })
                    root.flatpakChecking = false
                    root.flatpakListComplete = true
                    flatpakHeightDebounce.restart()
                }, 100)
            }, 100)
        } else {
            root.flatpakChecking = false
            root.flatpakListComplete = true
        }
    }

    function parseAptPackages(stdout) {
        // Parse `apt list --upgradable` output (robust to localized headers)
        if (!stdout || stdout.trim().length === 0)
            return []
        return stdout.trim().split('\n').map(l => l.trim()).filter(line => {
            if (!line || line.length === 0)
                return false
            const low = line.toLowerCase()
            // Skip common header/localized lines
            if (low.indexOf('listing') === 0 || low.indexOf('listando') === 0 || low.indexOf('lista') === 0 || low.indexOf('lista de') === 0)
                return false
            // Expect package entries to have name/version as the first token
            const first = line.split(/\s+/)[0] || ''
            return first.indexOf('/') !== -1
        }).map(line => {
            // Expected format: name/version [arch] [upgradable from: old]
            const parts = line.split(/\s+/)
            const nameAndVersion = parts[0] || ''
            const nvParts = nameAndVersion.split('/')
            return {
                name: nvParts[0] || '',
                version: nvParts[1] || parts[1] || '',
                repo: parts[1] || ''
            }
        }).filter(p => p.name.length > 0)
    }

    function parsePkconPackages(stdout) {
        // Robust parse for `pkcon get-updates` output.
        // Ignore progress / status lines and accept only entries that look like packages.
        if (!stdout || stdout.trim().length === 0)
            return []
        const lines = stdout.trim().split('\n').map(l => l.trim()).filter(l => l.length > 0)
        const results = []
        lines.forEach(line => {
            const low = line.toLowerCase()
            // Skip known noise / progress lines
            if (low.indexOf('getting updates') !== -1 || low.indexOf('loading cache') !== -1 || low.indexOf('finished') === 0 || low.indexOf('there are no updates') === 0 || low.indexOf('no updates') === 0 || low.indexOf('nenhuma') === 0 || low.indexOf('nenhum') === 0 || line.indexOf('[') !== -1 || low.indexOf('transaction') !== -1 || low.indexOf('transa') !== -1 || low.indexOf('percent') !== -1 || low.indexOf('porcent') !== -1 || line.indexOf('%') !== -1)
                return

            const parts = line.split(/\s+/)
            // Accept only lines that look like package entries:
            // - first token contains a '/' (name/version)
            // - or second token contains a digit (likely a version)
            const first = parts[0] || ''
            const second = parts[1] || ''
            if (first.indexOf('/') !== -1) {
                const nv = first.split('/')
                if (nv[0] && nv[0].length > 0) {
                    results.push({ name: nv[0], version: nv[1] || '', repo: second || '' })
                }
                return
            }

            if (second && /\d/.test(second)) {
                results.push({ name: first, version: second, repo: '' })
                return
            }

            // Otherwise ignore the line as it's likely not a package entry
        })
        return results
    }

    function parseFlatpakApps(stdout) {
        if (!stdout || stdout.trim().length === 0)
            return []
        return stdout.trim().split('\n').filter(line => line.trim().length > 0).map(line => {
            const parts = line.trim().split(/\t|\s{2,}/)
            return {
                name: parts[0] || '',
                branch: parts[1] || '',
                origin: parts[2] || ''
            }
        }).filter(a => a.name.length > 0)
    }

    // ── Terminal launch ───────────────────────────────────────────────────────
    function runAptUpdate() {
        root.closePopout()
        const cmd = "pkcon update -y; echo; echo '=== Done. Press Enter to close. ==='; read"
        Quickshell.execDetached(["sh", "-c", root.terminalApp + " -e sh -c '" + cmd + "'"])
    }

    function runFlatpakUpdate() {
        root.closePopout()
        const cmd = "flatpak update -y; echo; echo '=== Done. Press Enter to close. ==='; read"
        Quickshell.execDetached(["sh", "-c", root.terminalApp + " -e sh -c '" + cmd + "'"])
    }

    // ── Bar pills ─────────────────────────────────────────────────────────────
    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS

            DankIcon {
                name: root.totalUpdates > 0 ? "system_update" : "check_circle"
                color: root.totalUpdates > 0 ? Theme.primary : Theme.secondary
                size: root.iconSize
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                text: (root.aptChecking || (root.showFlatpak && root.flatpakChecking)) ? "…" : root.totalUpdates.toString()
                color: root.totalUpdates > 0 ? Theme.primary : Theme.secondary
                font.pixelSize: Theme.fontSizeMedium
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: 2
            anchors.horizontalCenter: parent.horizontalCenter

            DankIcon {
                name: root.totalUpdates > 0 ? "system_update" : "check_circle"
                color: root.totalUpdates > 0 ? Theme.primary : Theme.secondary
                size: root.iconSize
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                text: (root.aptChecking || (root.showFlatpak && root.flatpakChecking)) ? "…" : root.totalUpdates.toString()
                color: root.totalUpdates > 0 ? Theme.primary : Theme.secondary
                font.pixelSize: Theme.fontSizeSmall
            }
        }
    }

    // ── Popout ────────────────────────────────────────────────────────────────
    popoutContent: Component {
        Column {
            width: parent.width
            spacing: Theme.spacingM
            topPadding: Theme.spacingM
            bottomPadding: Theme.spacingM

            // Header card
            Item {
                width: parent.width
                height: 68

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.cornerRadius * 1.5
                    gradient: Gradient {
                        GradientStop {
                            position: 0.0
                            color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.15)
                        }
                        GradientStop {
                            position: 1.0
                            color: Qt.rgba(Theme.secondary.r, Theme.secondary.g, Theme.secondary.b, 0.08)
                        }
                    }
                    border.width: 1
                    border.color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.25)
                }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingM

                    Item {
                        width: 40
                        height: 40
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.fill: parent
                            radius: 20
                            color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.2)
                        }

                        DankIcon {
                            name: "system_update"
                            size: 22
                            color: Theme.primary
                            anchors.centerIn: parent
                        }
                    }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2

                        StyledText {
                            text: "Package Updates"
                            font.bold: true
                            font.pixelSize: Theme.fontSizeLarge
                            color: Theme.surfaceText
                        }

                        StyledText {
                            text: root.totalUpdates > 0 ? root.totalUpdates + " update" + (root.totalUpdates !== 1 ? "s" : "") + " available" : "System is up to date"
                            font.pixelSize: Theme.fontSizeSmall
                            color: root.totalUpdates > 0 ? Theme.primary : Theme.secondary
                        }
                    }
                }

                // Refresh button
                Item {
                    width: 32
                    height: 32
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter

                    Rectangle {
                        anchors.fill: parent
                        radius: 16
                        color: refreshArea.containsMouse ? Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.2) : "transparent"
                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                            }
                        }
                    }

                    DankIcon {
                        name: "refresh"
                        size: 20
                        color: Theme.primary
                        anchors.centerIn: parent
                    }

                    MouseArea {
                        id: refreshArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.checkUpdates()
                    }
                }
            }

            // ── APT section header ───────────────────────────────────────────
            Item {
                width: parent.width
                height: 36

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingS

                    Rectangle {
                        width: 4
                        height: 22
                        radius: 2
                        color: Theme.primary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    DankIcon {
                        name: "archive"
                        size: 20
                        color: Theme.primary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "APT"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: Theme.surfaceText
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Rectangle {
                        width: aptCountLabel.width + 14
                        height: 20
                        radius: 10
                        color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.15)
                        anchors.verticalCenter: parent.verticalCenter

                        StyledText {
                            id: aptCountLabel
                            text: root.aptChecking ? "…" : root.aptUpdates.length.toString()
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Font.Bold
                            color: Theme.primary
                            anchors.centerIn: parent
                        }
                    }
                }

                // Update APT button
                Item {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: aptBtnRow.width + Theme.spacingM * 2
                    height: 30
                    visible: !root.aptChecking && root.aptUpdates.length > 0

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.cornerRadius
                        color: aptBtnArea.containsMouse ? Theme.primary : Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.15)
                        border.width: 1
                        border.color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.4)
                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                            }
                        }
                    }

                    Row {
                        id: aptBtnRow
                        anchors.centerIn: parent
                        spacing: Theme.spacingXS

                        DankIcon {
                            name: "download"
                            size: 14
                            color: aptBtnArea.containsMouse ? "white" : Theme.primary
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        StyledText {
                            text: "Update APT"
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Font.Medium
                            color: aptBtnArea.containsMouse ? "white" : Theme.primary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        id: aptBtnArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.runAptUpdate()
                    }
                }
            }

            // ── APT update list ──────────────────────────────────────────────
            StyledRect {
                id: aptContainer
                width: parent.width
                height: 52
                radius: Theme.cornerRadius * 1.5
                color: Qt.rgba(Theme.surfaceContainer.r, Theme.surfaceContainer.g, Theme.surfaceContainer.b, 0.5)
                border.width: 1
                border.color: Qt.rgba(Theme.primary.r, Theme.primary.g, Theme.primary.b, 0.1)
                clip: true

                Behavior on height {
                    NumberAnimation {
                        duration: 250
                        easing.type: Easing.OutCubic
                    }
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Theme.spacingS
                    visible: root.aptChecking

                    DankIcon {
                        name: "sync"
                        size: 16
                        color: Theme.primary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "Checking for updates…"
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Theme.spacingS
                    visible: !root.aptChecking && root.aptUpdates.length === 0

                    DankIcon {
                        name: "check_circle"
                        size: 16
                        color: Theme.secondary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "No updates available"
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                ListView {
                    anchors.fill: parent
                    anchors.margins: 4
                    clip: true
                    model: root.aptUpdates
                    spacing: 2
                    visible: !root.aptChecking && root.aptUpdates.length > 0

                    delegate: Item {
                        width: ListView.view.width
                        height: 36

                        property string pkgName: modelData.name
                        property string pkgVersion: modelData.version

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingM
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingS

                            DankIcon {
                                name: "upgrade"
                                size: 14
                                color: Theme.primary
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            StyledText {
                                text: pkgName
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceText
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: parent.width - pkgVersionText.implicitWidth - 14 - Theme.spacingS * 2
                            }

                            StyledText {
                                id: pkgVersionText
                                text: pkgVersion
                                font.pixelSize: Theme.fontSizeSmall - 1
                                color: Theme.surfaceVariantText
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }
            }

            // ── Flatpak section header ────────────────────────────────────────
            Item {
                width: parent.width
                height: 36
                visible: root.showFlatpak

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Theme.spacingS

                    Rectangle {
                        width: 4
                        height: 22
                        radius: 2
                        color: Theme.secondary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    DankIcon {
                        name: "apps"
                        size: 20
                        color: Theme.secondary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "Flatpak"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: Theme.surfaceText
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Rectangle {
                        width: flatpakCountLabel.width + 14
                        height: 20
                        radius: 10
                        color: Qt.rgba(Theme.secondary.r, Theme.secondary.g, Theme.secondary.b, 0.15)
                        anchors.verticalCenter: parent.verticalCenter

                        StyledText {
                            id: flatpakCountLabel
                            text: root.flatpakChecking ? "…" : root.flatpakUpdates.length.toString()
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Font.Bold
                            color: Theme.secondary
                            anchors.centerIn: parent
                        }
                    }
                }

                // Update Flatpak button
                Item {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: flatpakBtnRow.width + Theme.spacingM * 2
                    height: 30
                    visible: !root.flatpakChecking && root.flatpakUpdates.length > 0

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.cornerRadius
                        color: flatpakBtnArea.containsMouse ? Theme.secondary : Qt.rgba(Theme.secondary.r, Theme.secondary.g, Theme.secondary.b, 0.15)
                        border.width: 1
                        border.color: Qt.rgba(Theme.secondary.r, Theme.secondary.g, Theme.secondary.b, 0.4)
                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                            }
                        }
                    }

                    Row {
                        id: flatpakBtnRow
                        anchors.centerIn: parent
                        spacing: Theme.spacingXS

                        DankIcon {
                            name: "download"
                            size: 14
                            color: flatpakBtnArea.containsMouse ? "white" : Theme.secondary
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        StyledText {
                            text: "Update Flatpak"
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Font.Medium
                            color: flatpakBtnArea.containsMouse ? "white" : Theme.secondary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        id: flatpakBtnArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.runFlatpakUpdate()
                    }
                }
            }

            // ── Flatpak update list ──────────────────────────────────────────
            StyledRect {
                id: flatpakContainer
                width: parent.width
                height: 52
                radius: Theme.cornerRadius * 1.5
                color: Qt.rgba(Theme.surfaceContainer.r, Theme.surfaceContainer.g, Theme.surfaceContainer.b, 0.5)
                border.width: 1
                border.color: Qt.rgba(Theme.secondary.r, Theme.secondary.g, Theme.secondary.b, 0.1)
                clip: true
                visible: root.showFlatpak

                Behavior on height {
                    NumberAnimation {
                        duration: 250
                        easing.type: Easing.OutCubic
                    }
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Theme.spacingS
                    visible: root.flatpakChecking

                    DankIcon {
                        name: "sync"
                        size: 16
                        color: Theme.secondary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "Checking for updates…"
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Row {
                    anchors.centerIn: parent
                    spacing: Theme.spacingS
                    visible: !root.flatpakChecking && root.flatpakUpdates.length === 0

                    DankIcon {
                        name: "check_circle"
                        size: 16
                        color: Theme.secondary
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    StyledText {
                        text: "No updates available"
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeSmall
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                ListView {
                    anchors.fill: parent
                    anchors.margins: 4
                    clip: true
                    model: root.flatpakUpdates
                    spacing: 2
                    visible: !root.flatpakChecking && root.flatpakUpdates.length > 0

                    delegate: Item {
                        width: ListView.view.width
                        height: 36

                        property string appId: modelData.name
                        property string appOrigin: modelData.origin

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingM
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingS

                            DankIcon {
                                name: "extension"
                                size: 14
                                color: Theme.secondary
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            StyledText {
                                text: appId
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceText
                                anchors.verticalCenter: parent.verticalCenter
                                elide: Text.ElideRight
                                width: parent.width - appOriginText.implicitWidth - 14 - Theme.spacingS * 2
                            }

                            StyledText {
                                id: appOriginText
                                text: appOrigin
                                font.pixelSize: Theme.fontSizeSmall - 1
                                color: Theme.surfaceVariantText
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }
            }
        }
    }
}