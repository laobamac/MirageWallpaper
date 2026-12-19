//
//  MirageSearchField.swift
//  Mirage Wallpaper
//
//  Created on 2026/12/19.
//  Copyright © 2026 王孝慈. All rights reserved.
//

import SwiftUI

struct MirageSearchField: View {
    let placeholder: LocalizedStringKey
    @Binding var text: String
    var onSubmit: (() -> Void)?
    var onClear: (() -> Void)?

    @FocusState private var isFocused: Bool

    init(
        _ placeholder: LocalizedStringKey,
        text: Binding<String>,
        onSubmit: (() -> Void)? = nil,
        onClear: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self._text = text
        self.onSubmit = onSubmit
        self.onClear = onClear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit {
                    onSubmit?()
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(
            shape.strokeBorder(
                isFocused ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.28),
                lineWidth: 1
            )
            .allowsHitTesting(false)
        )
        .overlay(
            shape.stroke(
                Color.accentColor.opacity(isFocused ? 0.22 : 0),
                lineWidth: 3
            )
            .allowsHitTesting(false)
        )
        .contentShape(shape)
        .onTapGesture {
            isFocused = true
        }
    }
}
