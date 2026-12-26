// Copyright © 2026 王孝慈. All rights reserved.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes

Item {
    id: card
    required property var wallpaper
    property bool selected: Store.selectedId === wallpaper.id
    property bool showTitle: true
    property bool workshop: false
    signal contextRequested(real x, real y)

    readonly property string normalizedType: String(card.wallpaper.type || "").toLowerCase()
    readonly property string typeText: {
        if (card.wallpaper.typeLabel)
            return card.wallpaper.typeLabel;
        return Theme.t(({
                scene: "场景",
                video: "视频",
                web: "网页",
                preset: "预设"
            })[card.normalizedType] || "应用程序");
    }
    readonly property color kindColor: {
        const label = String(card.wallpaper.typeLabel || "");
        if (card.normalizedType === "scene" || label.indexOf("场景") >= 0)
            return "#af52de";
        if (card.normalizedType === "web" || label.indexOf("网页") >= 0)
            return "#ff9f0a";
        if (card.normalizedType === "video" || label.indexOf("视频") >= 0)
            return "#007aff";
        return "#8e8e93";
    }
    readonly property bool isPreset: Boolean(card.wallpaper.preset) || card.normalizedType === "preset"
    readonly property string normalizedRating: String(card.wallpaper.rating || "").toLowerCase()
    readonly property string downloadStateKey: String(card.wallpaper.downloadState || "")
    readonly property bool showDownloadBadge: card.workshop && (card.downloadStateKey !== "" && !(card.wallpaper.needsDependency && card.downloadStateKey === "completed") || Boolean(card.wallpaper.downloaded))

    implicitHeight: width
    Rectangle {
        width: parent.width
        height: width
        radius: 8
        color: Theme.hover
        clip: true
        Image {
            anchors.fill: parent
            source: card.wallpaper.preview || ""
            fillMode: card.workshop ? Image.PreserveAspectCrop : Image.PreserveAspectFit
            asynchronous: true
            visible: !animation.visible
        }
        AnimatedImage {
            id: animation
            anchors.fill: parent
            source: String(card.wallpaper.preview || "").toLowerCase().endsWith(".gif") ? card.wallpaper.preview : ""
            fillMode: card.workshop ? Image.PreserveAspectCrop : Image.PreserveAspectFit
            visible: source.toString() !== ""
            playing: visible && (hover.hovered || card.selected || Store.preferences.animated === 1)
            asynchronous: true
        }
        Icon {
            anchors.centerIn: parent
            width: 32
            height: 32
            name: card.normalizedType === "video" ? "play" : "image"
            color: Theme.secondary
            visible: !card.wallpaper.preview
        }

        // Top badges (macOS WorkshopItemCard.swift style): preset & age rating on left, download status on right.
        RowLayout {
            visible: card.workshop
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 8
            spacing: 6

            Column {
                spacing: 4
                Rectangle {
                    visible: card.isPreset
                    width: presetRow.implicitWidth + 14
                    height: 18
                    radius: 9
                    color: "#af52de"
                    Row {
                        id: presetRow
                        anchors.centerIn: parent
                        spacing: 3
                        Icon {
                            width: 10
                            height: 10
                            name: "sliders"
                            color: "white"
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: Theme.t("预设")
                            color: "white"
                            font.pixelSize: 10
                            font.bold: true
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
                Rectangle {
                    visible: card.normalizedRating === "questionable" || card.normalizedRating === "mature"
                    width: ratingLabel.implicitWidth + 14
                    height: 18
                    radius: 9
                    color: card.normalizedRating === "mature" ? "#ff453a" : "#ff9f0a"
                    Text {
                        id: ratingLabel
                        anchors.centerIn: parent
                        text: Theme.t(card.normalizedRating === "mature" ? "成人" : "轻度裸露")
                        color: "white"
                        font.pixelSize: 10
                        font.bold: true
                    }
                }
            }

            Item {
                Layout.fillWidth: true
            }

            Rectangle {
                visible: card.showDownloadBadge
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: statusRow.implicitWidth + 14
                Layout.preferredHeight: 18
                radius: 9
                color: {
                    if (card.downloadStateKey === "downloading" || card.downloadStateKey === "resolving" || card.downloadStateKey === "validating")
                        return "#007aff";
                    if (card.downloadStateKey === "queued")
                        return "#ff9f0a";
                    if (card.downloadStateKey === "failed")
                        return "#ff453a";
                    if (card.wallpaper.needsDependency)
                        return "#ff9f0a";
                    return "#34c759";
                }
                Row {
                    id: statusRow
                    anchors.centerIn: parent
                    spacing: 3
                    Icon {
                        width: 10
                        height: 10
                        visible: card.downloadStateKey !== "downloading"
                        name: {
                            if (card.downloadStateKey === "queued")
                                return "clock";
                            if (card.downloadStateKey === "failed" || card.wallpaper.needsDependency)
                                return "warning";
                            return "check";
                        }
                        color: "white"
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        color: "white"
                        font.pixelSize: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: {
                            if (card.downloadStateKey === "downloading") {
                                const pct = Number(card.wallpaper.downloadProgress || 0);
                                return Math.round(Math.max(0, Math.min(100, pct))) + "%";
                            }
                            if (card.downloadStateKey === "queued")
                                return Theme.t("排队中");
                            if (card.downloadStateKey === "resolving" || card.downloadStateKey === "validating")
                                return Theme.t("处理中");
                            if (card.downloadStateKey === "failed")
                                return Theme.t("失败");
                            if (card.wallpaper.needsDependency)
                                return Theme.t("缺少基础壁纸");
                            return Theme.t("已下载");
                        }
                    }
                }
            }
        }

        // Bottom gradient caption strip matching macOS WorkshopItemCard.swift.
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            visible: card.showTitle
            height: card.workshop ? 62 : 38
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#00000000" }
                GradientStop { position: 0.55; color: "#8c000000" }
                GradientStop { position: 1.0; color: "#c7000000" }
            }
            Column {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: 9
                anchors.rightMargin: 9
                anchors.bottomMargin: 8
                spacing: 4
                RowLayout {
                    width: parent.width
                    spacing: 4
                    Text {
                        Layout.fillWidth: true
                        text: card.wallpaper.title || ""
                        color: "white"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        horizontalAlignment: card.workshop ? Text.AlignLeft : Text.AlignHCenter
                        wrapMode: card.workshop ? Text.NoWrap : Text.WordWrap
                        maximumLineCount: card.workshop ? 1 : 2
                        elide: Text.ElideRight
                    }
                    Icon {
                        visible: card.workshop && Store.favorites.includes(card.wallpaper.id)
                        Layout.preferredWidth: 11
                        Layout.preferredHeight: 11
                        name: "heart"
                        color: "#ff4f70"
                    }
                }
                RowLayout {
                    visible: card.workshop
                    width: parent.width
                    spacing: 6
                    Row {
                        visible: Boolean(card.wallpaper.subscriptions)
                        spacing: 3
                        Icon {
                            width: 10
                            height: 10
                            name: "download"
                            color: "#e6ffffff"
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: card.wallpaper.subscriptions || "0"
                            color: "#e6ffffff"
                            font.pixelSize: 10
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                    Row {
                        visible: Boolean(card.wallpaper.views)
                        spacing: 3
                        Icon {
                            width: 10
                            height: 10
                            name: "info"
                            color: "#e6ffffff"
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                            text: card.wallpaper.views || "0"
                            color: "#e6ffffff"
                            font.pixelSize: 10
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                    Rectangle {
                        Layout.preferredWidth: badgeText.implicitWidth + 12
                        Layout.preferredHeight: 16
                        radius: 8
                        color: Qt.rgba(card.kindColor.r, card.kindColor.g, card.kindColor.b, 0.9)
                        Text {
                            id: badgeText
                            anchors.centerIn: parent
                            text: card.typeText
                            color: "white"
                            font.pixelSize: 10
                        }
                    }
                }
            }
        }
        Icon {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 7
            name: "heart"
            color: "#ff4f70"
            visible: !card.workshop && Store.favorites.includes(card.wallpaper.id)
        }
    }
    Repeater {
        model: 4
        Shape {
            required property int index
            width: 8
            height: 8
            x: index === 1 || index === 2 ? card.width - 8 : 0
            y: index >= 2 ? card.width - 8 : 0
            rotation: index * 90
            ShapePath {
                strokeWidth: 0
                fillColor: Theme.window
                PathSvg {
                    path: "M0 0 H8 A8 8 0 0 0 0 8 Z"
                }
            }
        }
    }
    Rectangle {
        width: parent.width
        height: width
        radius: 8
        color: "transparent"
        border.width: card.selected ? 2 : 1
        border.color: card.selected ? Theme.accent : (hover.hovered ? "#52ffffff" : "#10ffffff")
    }
    HoverHandler {
        id: hover
    }
    TapHandler {
        acceptedButtons: Qt.LeftButton
        onTapped: Store.selectedId = card.wallpaper.id
        onDoubleTapped: Store.apply()
    }
    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: (eventPoint, button) => {
            Store.selectedId = card.wallpaper.id;
            card.contextRequested(eventPoint.position.x, eventPoint.position.y);
        }
    }
    ToolTip.visible: hover.hovered
    ToolTip.delay: 900
    ToolTip.text: wallpaper.title
    Accessible.name: wallpaper.title
    Accessible.role: Accessible.ListItem
}
