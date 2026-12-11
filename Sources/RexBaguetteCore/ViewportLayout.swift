import Foundation

public struct TerminalGeometry: Equatable {
    public let cols: Int
    public let rows: Int
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(cols: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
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
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

/// Computes centered aspect-fit placement of the simulator framebuffer inside a terminal pane
/// and maps terminal mouse coordinates (cell or pixel) back to Baguette device points.
public struct ViewportLayout: Equatable {
    public let terminal: TerminalGeometry
    public let statusBarRows: Int
    public let originCol: Int
    public let originRow: Int
    public let cellCols: Int
    public let cellRows: Int
    public let renderPixelWidth: Int
    public let renderPixelHeight: Int
    public let imagePixelX: Double
    public let imagePixelY: Double
    public let imagePixelWidth: Double
    public let imagePixelHeight: Double
    public let deviceWidth: Double
    public let deviceHeight: Double

    public static func compute(input: ViewportComputeInput, resolution: Double = 1) -> Self {
        let usableRows = max(1, input.terminal.rows - input.statusBarRows)
        let usableCols = max(1, input.terminal.cols)
        let cellW = input.terminal.cellPixelWidth
        let cellH = input.terminal.cellPixelHeight
        let availW = Double(usableCols) * cellW
        let availH = Double(usableRows) * cellH
        let aspect = max(1.0, Double(input.frameWidth)) / max(1.0, Double(input.frameHeight))

        let flipped = (input.frameWidth > input.frameHeight) != (input.deviceWidth > input.deviceHeight)
        let effDevW = flipped ? input.deviceHeight : input.deviceWidth
        let effDevH = flipped ? input.deviceWidth : input.deviceHeight
        let capScale = input.maxDisplayScale
        let fit = aspectFit(
            maxWidth: capScale > 0 ? min(availW, effDevW * capScale) : availW,
            maxHeight: capScale > 0 ? min(availH, effDevH * capScale) : availH,
            aspect: aspect
        )

        let cellCols = max(1, min(usableCols, Int((fit.width / cellW).rounded())))
        let cellRows = max(1, min(usableRows, Int((fit.height / cellH).rounded())))
        let originCol = max(1, (usableCols - cellCols) / 2 + 1)
        let originRow = max(1, (usableRows - cellRows) / 2 + 1)
        let boxW = Double(cellCols) * cellW
        let boxH = Double(cellRows) * cellH
        let maxDim = Double(input.maxRenderDimension)
        let render = aspectFit(
            maxWidth: min(boxW, min(Double(input.frameWidth), maxDim)),
            maxHeight: min(boxH, min(Double(input.frameHeight), maxDim)),
            aspect: aspect
        )

        return Self(
            terminal: input.terminal, statusBarRows: input.statusBarRows,
            originCol: originCol, originRow: originRow, cellCols: cellCols, cellRows: cellRows,
            renderPixelWidth: max(2, Int((render.width * min(1, max(0, resolution))).rounded())),
            renderPixelHeight: max(2, Int((render.height * min(1, max(0, resolution))).rounded())),
            imagePixelX: Double(originCol - 1) * cellW, imagePixelY: Double(originRow - 1) * cellH,
            imagePixelWidth: boxW, imagePixelHeight: boxH,
            deviceWidth: max(1.0, effDevW), deviceHeight: max(1.0, effDevH)
        )
    }

    public func mapCell(col: Int, row: Int, clampToImage: Bool = false) -> DevicePoint? {
        mapNormalized(
            u: (Double(col - originCol) + 0.5) / Double(cellCols),
            v: (Double(row - originRow) + 0.5) / Double(cellRows),
            clamp: clampToImage
        )
    }

    public func mapPixel(x: Int, y: Int, clampToImage: Bool = false) -> DevicePoint? {
        mapNormalized(
            u: (Double(x - 1) - imagePixelX) / max(1.0, imagePixelWidth),
            v: (Double(y - 1) - imagePixelY) / max(1.0, imagePixelHeight),
            clamp: clampToImage
        )
    }

    public func cell(pixelX: Int, pixelY: Int) -> (col: Int, row: Int) {
        let col = max(1, min(terminal.cols, Int(Double(pixelX - 1) / terminal.cellPixelWidth) + 1))
        let row = max(1, min(terminal.rows, Int(Double(pixelY - 1) / terminal.cellPixelHeight) + 1))
        return (col, row)
    }

    private static func aspectFit(
        maxWidth: Double,
        maxHeight: Double,
        aspect: Double
    ) -> (width: Double, height: Double) {
        let fitH = maxWidth / aspect
        return fitH > maxHeight ? (maxHeight * aspect, maxHeight) : (maxWidth, fitH)
    }

    private func mapNormalized(u: Double, v: Double, clamp: Bool) -> DevicePoint? {
        if !clamp, u < 0 || u > 1 || v < 0 || v > 1 {
            return nil
        }
        let x = (min(1.0, max(0.0, u)) * deviceWidth).rounded()
        let y = (min(1.0, max(0.0, v)) * deviceHeight).rounded()
        let edge: String? = y >= deviceHeight - 24 ? "bottom" : (y <= 24 ? "top" : nil)
        return DevicePoint(x: x, y: y, width: deviceWidth, height: deviceHeight, edge: edge)
    }
}
