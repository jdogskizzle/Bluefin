//
//  PlatformSupport.swift
//  Bluefin
//

import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

extension PlatformImage {
    static func jpegData(from data: Data, compressionQuality: CGFloat = 0.85) -> Data? {
        #if canImport(UIKit)
        UIImage(data: data)?.jpegData(compressionQuality: compressionQuality)
        #else
        NSBitmapImageRep(data: data)?.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

/// iOS-only modifiers that have no macOS counterpart; no-ops on the Mac so shared views compile there.
extension View {
    func inlineNavigationTitle(_ inline: Bool = true) -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(inline ? .inline : .automatic)
        #else
        self
        #endif
    }

    func navigationBarBackgroundHidden(_ hidden: Bool) -> some View {
        #if os(iOS)
        toolbarBackground(hidden ? .hidden : .automatic, for: .navigationBar)
        #else
        toolbarBackground(hidden ? .hidden : .automatic, for: .windowToolbar)
        #endif
    }

    func hidesNavigationBar() -> some View {
        #if os(iOS)
        navigationBarHidden(true)
        #else
        self
        #endif
    }

    func urlKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.URL)
        #else
        self
        #endif
    }

    func noAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }
}

extension Color {
    static var fieldBackground: Color {
        #if canImport(UIKit)
        Color(.secondarySystemBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
}

extension ToolbarItemPlacement {
    static var trailingBar: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .primaryAction
        #endif
    }

    static var leadingBar: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}
