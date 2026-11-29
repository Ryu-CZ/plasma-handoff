import QtCore
import QtQuick

Rectangle {
    color: "black"

    // KSplash sets the stage and closes the window at the usual startup stage.
    property int stage

    Image {
        readonly property url userWallpaper: StandardPaths.locate(
            StandardPaths.GenericStateLocation, "plasma-handoff/startup.jpg")
        property bool useBuildWallpaper: userWallpaper.toString() === ""

        anchors.fill: parent
        source: useBuildWallpaper ? "file:///var/lib/plasma-handoff/current/wallpaper.jpg" : userWallpaper
        fillMode: Image.PreserveAspectCrop
        horizontalAlignment: Image.AlignHCenter
        verticalAlignment: Image.AlignVCenter
        asynchronous: false
        cache: false

        onStatusChanged: {
            if (!useBuildWallpaper && (status === Image.Error || status === Image.Null)) {
                useBuildWallpaper = true
            }
        }
    }
}
