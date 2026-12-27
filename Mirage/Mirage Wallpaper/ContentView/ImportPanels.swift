//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import Cocoa
import UniformTypeIdentifiers

extension AppDelegate {
    @objc func openImportFromFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder, .movie, .mpeg4Movie, .quickTimeMovie] + WallpaperLibrary.pictureTypes + [UTType(filenameExtension: "apng") ?? .png]
        panel.prompt = L("导入")
        panel.message = L("选择壁纸文件夹（含 project.json）、图片或视频文件")
        let folder = navigationModel.selection == .installed ? contentViewModel.activeFolder : nil
        let folderID = folder?.id
        if let folder { panel.title = L("导入到“%@”", folder.name) }
        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            self.contentViewModel.importWallpapers(urls: panel.urls, into: folderID)
        }
    }

    @objc func openImportFromFoldersPanel() {
        openImportFromFolderPanel()
    }
}
