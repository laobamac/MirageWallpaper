// Copyright © 2026 王孝慈. All rights reserved.
import QtQuick
import MirageQt

Item {
    id: root
    property string name: ""
    property color color: Theme.text
    implicitWidth: 16
    implicitHeight: 16
    // OpenType glyph IDs verified against SF-Pro.ttf (Version 16.0d18e1).
    readonly property var glyphIds: ({
            search: 7966,     // magnifyingglass
            down: 12617,      // chevron.down
            up: 12601,        // chevron.up
            left: 12525,      // chevron.left
            right: 12557,     // chevron.right
            plus: 12257,      // plus
            minus: 12291,     // minus
            close: 12475,     // xmark
            check: 12491,     // checkmark
            download: 13084,  // arrow.down.to.line
            upload: 13078,    // arrow.up.to.line
            folder: 6082,     // folder
            cloud: 7060,      // cloud
            display: 9673,    // display
            phone: 9739,      // iphone
            refresh: 13087,   // arrow.clockwise
            heart: 8260,      // heart
            star: 8326,       // star
            grid: 7312,       // square.grid.2x2
            list: 11764,      // list.bullet
            filter: 11857,    // line.horizontal.3.decrease
            settings: 9040,   // gearshape
            play: 7453,       // play.fill
            pause: 7477,      // pause.fill
            stop: 7495,       // stop.fill
            volume: 7699,     // speaker.wave.2
            edit: 6022,       // square.and.pencil
            trash: 6064,      // trash
            info: 12157,      // info.circle
            warning: 7432,    // exclamationmark.triangle
            bubble: 8728,     // exclamationmark.bubble
            copy: 6361,       // doc.on.doc
            person: 6736,     // person
            people: 6814,     // person.3
            puzzle: 9403,     // puzzlepiece
            lock: 9466,       // lock
            link: 6718,       // link
            sparkle: 7051,    // sparkles
            sliders: 10801,   // slider.horizontal.3
            gauge: 9208,      // speedometer
            image: 10381,     // photo
            flame: 7207,      // flame
            globe: 6979,      // globe
            clock: 10906      // clock
        })
    GlyphPreview {
        anchors.fill: parent
        fontSource: ":/MirageQt/Resources/Font/SF-Pro.ttf"
        glyphId: root.glyphIds[root.name] !== undefined ? root.glyphIds[root.name] : root.glyphIds.image
        ink: root.color
        padding: 1
    }
}
