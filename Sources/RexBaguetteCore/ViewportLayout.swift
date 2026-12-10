import Foundation

public struct TerminalGeometry: Equatable {
    public let cols: Int
    public let rows: Int
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(cols: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        // Fallback cell aspect estimate (~9x18 px) when terminal does not report pixel dims.
        self.pixelWidth = pixelWidth > 0 ? pixelWidth : max(1, cols) * 9
        self.pixelHeight = pixelHeight > 0 ? pixelHeight : max(1, rows) * 18
    }

    public var cellPixelWidth: Double {
        Double(pixelWidth) / Double(cols)
    }

    public var cellPixelHeight: Double {
        Double(pixelHeight) / Double(rows)
    }
}

public struct DevicePoint: Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let edge: String?

    public init(x: Double, y: Double, width: Double, height: Double, edge: String? = nil) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.edge = edge
    }
}

public struct ViewportComputeInput: Equatable {
    public let terminal: TerminalGeometry
    public let frameWidth: Int
    public let frameHeight: Int
    public let deviceWidth: Double
    public let deviceHeight: Double
    public let statusBarRows: Int
    public let maxRenderDimension: Int
    public let maxDisplayScale: Double

    public init(
        terminal: TerminalGeometry,
        frameWidth: Int,
        frameHeight: Int,
        deviceWidth: Double,
        deviceHeight: Double,
        statusBarRows: Int = 1,
        maxRenderDimension: Int = 1400,
        maxDisplayScale: Double = 1.5
    ) {
        self.terminal = terminal
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.deviceWidth = deviceWidth
        self.deviceHeight = deviceHeight
        self.statusBarRows = statusBarRows
        self.maxRenderDimension = maxRenderDimension
        self.maxDisplayScale = maxDisplayScale
    }
}

public enum DeviceOrientation: String, CaseIterable {
    case portrait
    case landscapeLeft = "landscape-left"
    case portraitUpsideDown = "portrait-upside-down"
    case landscapeRight = "landscape-right"

    public func nextClockwise() -> Self {
        switch self {
        case .portrait: .landscapeLeft
        case .landscapeLeft: .portraitUpsideDown
        case .portraitUpsideDown: .landscapeRight
        case .landscapeRight: .portrait
        }
    }
}

/// Computes centered aspect-fit placement of the simulator framebuffer inside a terminal pane
/// and maps terminal mouse coordinates (cell or pixel) back to Baguette device points.
public struct ViewportLayout: Equatable {
    public let terminal: TerminalGeometry
    public let statusBarRows: Int

    /// 1-based terminal cell origin of the displayed image.
    public let originCol: Int
    public let originRow: Int
    /// Width and height of the displayed image in terminal cells.
    public let cellCols: Int
    public let cellRows: Int

    /// Exact target pixel dimensions to render the frame at.
    public let renderPixelWidth: Int
    public let renderPixelHeight: Int

    /// Bounding box in 0-based terminal pixels where the image is drawn.
    public let imagePixelX: Double
    public let imagePixelY: Double
    public let imagePixelWidth: Double
    public let imagePixelHeight: Double

    /// Logical simulator dimensions in device points.
    public let deviceWidth: Double
    public let deviceHeight: Double

    public static func compute(input: ViewportComputeInput) -> Self {
        let usableRows = max(1, input.terminal.rows - input.statusBarRows)
        let usableCols = max(1, input.terminal.cols)

        let cellW = input.terminal.cellPixelWidth
        let cellH = input.terminal.cellPixelHeight
        let availPxW = Double(usableCols) * cellW
        let availPxH = Double(usableRows) * cellH

        let aspect = max(1.0, Double(input.frameWidth)) / max(1.0, Double(input.frameHeight))

        let frameIsLandscape = input.frameWidth > input.frameHeight
        let deviceIsLandscape = input.deviceWidth > input.deviceHeight
        let effDevW = frameIsLandscape != deviceIsLandscape ? input.deviceHeight : input.deviceWidth
        let effDevH = frameIsLandscape != deviceIsLandscape ? input.deviceWidth : input.deviceHeight

        let cappedW = input.maxDisplayScale > 0 ? min(availPxW, effDevW * input.maxDisplayScale) : availPxW
        let cappedH = input.maxDisplayScale > 0 ? min(availPxH, effDevH * input.maxDisplayScale) : availPxH

        let fitSize = aspectFit(maxWidth: cappedW, maxHeight: cappedH, aspect: aspect)

        let cellCols = max(1, min(usableCols, Int((fitSize.width / cellW).rounded())))
        let cellRows = max(1, min(usableRows, Int((fitSize.height / cellH).rounded())))
        let originCol = max(1, (usableCols - cellCols) / 2 + 1)
        let originRow = max(1, (usableRows - cellRows) / 2 + 1)

        let boxPxW = Double(cellCols) * cellW
        let boxPxH = Double(cellRows) * cellH
        let boxPxX = Double(originCol - 1) * cellW
        let boxPxY = Double(originRow - 1) * cellH

        let capW = min(Double(input.frameWidth), Double(input.maxRenderDimension))
        let capH = min(Double(input.frameHeight), Double(input.maxRenderDimension))
        let renderSize = aspectFit(maxWidth: min(boxPxW, capW), maxHeight: min(boxPxH, capH), aspect: aspect)

        return Self(
            terminal: input.terminal,
            statusBarRows: input.statusBarRows,
            originCol: originCol,
            originRow: originRow,
            cellCols: cellCols,
            cellRows: cellRows,
            renderPixelWidth: max(2, Int(renderSize.width.rounded())),
            renderPixelHeight: max(2, Int(renderSize.height.rounded())),
            imagePixelX: boxPxX,
            imagePixelY: boxPxY,
            imagePixelWidth: boxPxW,
            imagePixelHeight: boxPxH,
            deviceWidth: max(1.0, effDevW),
            deviceHeight: max(1.0, effDevH)
        )
    }

    private static func aspectFit(
        maxWidth: Double,
        maxHeight: Double,
        aspect: Double
    ) -> (width: Double, height: Double) {
        var fitW = maxWidth
        var fitH = fitW / aspect
        if fitH > maxHeight {
            fitH = maxHeight
            fitW = fitH * aspect
        }
        return (fitW, fitH)
    }

    /// Maps a 1-based terminal cell coordinate (SGR 1006) to simulator device points.
    public func mapCell(col: Int, row: Int, clampToImage: Bool = false) -> DevicePoint? {
        let relCol = Double(col - originCol) + 0.5
        let relRow = Double(row - originRow) + 0.5
        return mapNormalized(u: relCol / Double(cellCols), v: relRow / Double(cellRows), clamp: clampToImage)
    }

    /// Maps a 1-based terminal pixel coordinate (SGR-Pixels 1016) to simulator device points.
    public func mapPixel(x: Int, y: Int, clampToImage: Bool = false) -> DevicePoint? {
        let pixelX = Double(x - 1)
        let pixelY = Double(y - 1)
        let u = (pixelX - imagePixelX) / max(1.0, imagePixelWidth)
        let v = (pixelY - imagePixelY) / max(1.0, imagePixelHeight)
        return mapNormalized(u: u, v: v, clamp: clampToImage)
    }

    /// Returns true if a 1-based cell row hits the bottom status bar.
    public func isStatusBarCellRow(row: Int) -> Bool {
        row > terminal.rows - statusBarRows
    }

    /// Converts a 1-based pixel coordinate to a 1-based cell coordinate (for status bar clicks in pixel mode).
    public func cell(pixelX: Int, pixelY: Int) -> (col: Int, row: Int) {
        let col = max(1, min(terminal.cols, Int(Double(pixelX - 1) / terminal.cellPixelWidth) + 1))
        let row = max(1, min(terminal.rows, Int(Double(pixelY - 1) / terminal.cellPixelHeight) + 1))
        return (col, row)
    }

    private func mapNormalized(u: Double, v: Double, clamp: Bool) -> DevicePoint? {
        if !clamp, u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0 {
            return nil
        }
        let clampedU = min(1.0, max(0.0, u))
        let clampedV = min(1.0, max(0.0, v))

        let x = (clampedU * deviceWidth).rounded()
        let y = (clampedV * deviceHeight).rounded()

        let edgeThreshold = 24.0
        let edge: String? = if y >= deviceHeight - edgeThreshold {
            "bottom"
        } else if y <= edgeThreshold {
            "top"
        } else {
            nil
        }

        return DevicePoint(x: x, y: y, width: deviceWidth, height: deviceHeight, edge: edge)
    }
}
