import Foundation

#if canImport(AppKit)
import AppKit
public typealias PlatformFont = NSFont
public typealias PlatformColor = NSColor
#else
import UIKit
public typealias PlatformFont = UIFont
public typealias PlatformColor = UIColor
#endif

extension PlatformFont {
    var isBold: Bool {
        #if canImport(AppKit)
        fontDescriptor.symbolicTraits.contains(.bold)
        #else
        fontDescriptor.symbolicTraits.contains(.traitBold)
        #endif
    }

    var isMonospaced: Bool {
        #if canImport(AppKit)
        fontDescriptor.symbolicTraits.contains(.monoSpace)
        #else
        fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        #endif
    }
}
