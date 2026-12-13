//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct ExplorerItem: View {
    let wallpaper: WEWallpaper
    // Selection is passed in as a plain value so the cell no longer observes the
    // shared view models. Hovering or selecting one cell then cannot force every
    // other cell in the grid to rebuild.
    let isSelected: Bool
    let isActive: Bool
    let animatedPreviewMode: GSAnimatedPreviewPlayback
    var isMultiSelectMode: Bool = false
    var isMultiSelected: Bool = false

    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .bottom) {
            WorkshopImage(
                wallpaper: wallpaper,
                contentMode: .fit,
                     // Only the hovered cell or the active wallpaper animates its
                     // preview; every other cell stays a cheap static thumbnail.
                isAnimating: isActive && (hovering || isSelected ||
                    animatedPreviewMode == .visible),
                isLoadingEnabled: isActive,
                preloadsWhenInactive: false
            )
            .scaleEffect(hovering ? 1.03 : 1.0)
            .aspectRatio(1.0, contentMode: .fit)
            .clipped()

            VStack(spacing: 0) {
                Text(wallpaper.project.title)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .padding(4)
                    .background(Color(white: 0, opacity: hovering ? 0.4 : 0.2))
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(white: hovering ? 0.9 : 0.7))
            }
        }
        .overlay(alignment: .topLeading) {
            if wallpaper.isPreset {
                VStack(alignment: .leading, spacing: 3) {
                    Label("预设", systemImage: "slider.horizontal.3")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.purple, in: RoundedRectangle(cornerRadius: 4))
                    if let status = wallpaper.presetStatusDescription {
                        Label(status, systemImage: "exclamationmark.triangle.fill")
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.orange, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if isMultiSelectMode {
                MultiSelectCheckBadge(isChecked: isMultiSelected)
                    .padding(7)
                    .allowsHitTesting(false)
            } else if wallpaper.project.mirageBake != nil {
                WallpaperBakeBadge().padding(6).allowsHitTesting(false)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    Color.accentColor,
                    lineWidth: isMultiSelectMode
                        ? (isMultiSelected ? 3 : (hovering ? 1 : 0))
                        : (isSelected ? 3 : (hovering ? 1 : 0))
                )
        )
        .scaleEffect(isMultiSelectMode && isMultiSelected ? 0.97 : 1.0)
        .shadow(color: .black.opacity(hovering ? 0.25 : 0), radius: hovering ? 8 : 0, y: 2)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isMultiSelected)
        .onTapGesture {
            guard !isMultiSelectMode else { return }
            AppDelegate.shared.workshopViewModel.openInstalledWallpaper(wallpaper)
        }
        .onHover { hovering = $0 }
    }
}
