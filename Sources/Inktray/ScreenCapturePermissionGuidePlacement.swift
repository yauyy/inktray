import CoreGraphics

enum ScreenCapturePermissionGuidePlacement {
    static func origin(for size: CGSize, below settingsWindow: CGRect, within visibleFrame: CGRect) -> CGPoint {
        let gap: CGFloat = 8
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - size.height)

        func containedOrigin(x: CGFloat, y: CGFloat) -> CGPoint {
            CGPoint(x: min(max(x, visibleFrame.minX), maximumX),
                    y: min(max(y, visibleFrame.minY), maximumY))
        }

        let centeredX = settingsWindow.midX - size.width / 2
        let belowY = settingsWindow.minY - gap - size.height
        if belowY >= visibleFrame.minY {
            return containedOrigin(x: centeredX, y: belowY)
        }

        let leftSpace = settingsWindow.minX - visibleFrame.minX
        let rightSpace = visibleFrame.maxX - settingsWindow.maxX
        if max(leftSpace, rightSpace) >= size.width + gap {
            let sideX = leftSpace > rightSpace ? settingsWindow.minX - gap - size.width : settingsWindow.maxX + gap
            return containedOrigin(x: sideX, y: settingsWindow.minY)
        }

        let aboveY = settingsWindow.maxY + gap
        return containedOrigin(x: centeredX, y: aboveY <= maximumY ? aboveY : visibleFrame.minY)
    }
}
