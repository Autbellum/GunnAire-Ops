import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A minimum sheet size for iPad and Mac only.
///
/// These sheets ask for a minimum width of 420 to 560 points so they open
/// roomy on iPad and Mac. An iPhone is 375 to 440 points wide, so the same
/// minimum lays the sheet out past both edges and cuts off its controls.
/// iPhone sheets use the width the system gives them. iPad and Mac keep the
/// exact minimum they had before.
private struct LargeScreenSheetFrame: ViewModifier {
    let minWidth: CGFloat
    let minHeight: CGFloat

    private var isPhone: Bool {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        if isPhone {
            content
        } else {
            content.frame(minWidth: minWidth, minHeight: minHeight)
        }
    }
}

extension View {
    func largeScreenSheetFrame(minWidth: CGFloat, minHeight: CGFloat) -> some View {
        modifier(LargeScreenSheetFrame(minWidth: minWidth, minHeight: minHeight))
    }
}
