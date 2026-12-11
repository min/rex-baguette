import Foundation
import RexBaguetteCore

extension StreamApp {
    /// Redraws invalidate in-flight encodes, but never replace a newer waiting stream frame.
    func renderJPEG(jpeg: Data, forceClear: Bool) {
        redrawVersion += 1
        displayedJPEG = nil
        needsClear = needsClear || forceClear
        enqueueFrame(jpeg: jpeg, generation: bridgeGeneration, redraw: true)
    }

    func enqueueFrame(jpeg: Data, generation: Int, redraw: Bool = false) {
        let schedule = frameLock.withLock {
            guard generation >= pendingGeneration else { return false }
            if !redraw || pendingJPEG == nil || pendingGeneration != generation {
                pendingJPEG = jpeg
                pendingGeneration = generation
            }
            guard !isRenderingFrame else { return false }
            isRenderingFrame = true
            return true
        }
        if schedule { scheduleNextFrame() }
    }

    private func scheduleNextFrame() {
        renderQueue.async { [weak self] in self?.renderPendingFrame() }
    }

    private func renderPendingFrame() {
        let item: (Data, Int)? = frameLock.withLock {
            guard let jpeg = pendingJPEG else { isRenderingFrame = false; return nil }
            pendingJPEG = nil
            return (jpeg, pendingGeneration)
        }
        guard let (jpeg, generation) = item else { return }
        guard bridgeGeneration == generation else { scheduleNextFrame(); return }
        lastRenderedJPEG = jpeg
        guard !devicePicker.isOpen, displayedJPEG != jpeg else { scheduleNextFrame(); return }

        let version = redrawVersion
        let known = hasQueriedDeviceDims || hasFallbackDeviceDims ? deviceDims : nil
        let scale = currentStreamScale
        let zoom = currentDisplayScale
        let terminal = terminalGeom
        let resolution = pacing.resolution
        let previous = displayedJPEG == nil || needsClear ? nil : currentLayout
        let start = ProcessInfo.processInfo.systemUptime
        encodeQueue.async { [self] in
            let limit = (zoom <= 0 || zoom > 1.5) ? max(config.maxDim, 2000) : config.maxDim
            let bound = min(limit, max(terminal.pixelWidth, terminal.pixelHeight))
            guard let decoded = encoder.decodeJPEG(data: jpeg, pixelLimit: Int(ceil(Double(bound) * resolution))) else {
                scheduleNextFrame(); return
            }
            let dims = known ?? SimulatorDimensions.estimated(
                frameWidth: decoded.width, frameHeight: decoded.height, streamScale: scale
            )
            let layout = ViewportLayout.compute(input: ViewportComputeInput(
                terminal: terminal, frameWidth: decoded.width, frameHeight: decoded.height,
                deviceWidth: dims.width, deviceHeight: dims.height,
                maxRenderDimension: limit, maxDisplayScale: zoom
            ), resolution: resolution)
            let payload = encoder.encodeFrame(
                image: decoded.image, layout: layout, codec: config.codec, quantize: config.quantize,
                bands: config.bands, reuse: previous == layout
            )
            renderQueue.async { [self] in
                guard generation == bridgeGeneration, version == redrawVersion, !devicePicker.isOpen,
                      let payload else { scheduleNextFrame(); return }
                if !hasQueriedDeviceDims {
                    deviceDims = dims
                    hasFallbackDeviceDims = true
                }
                displayedJPEG = jpeg
                guard !payload.isEmpty else { scheduleNextFrame(); return }
                present(payload: payload, layout: layout, start: start, generation: generation)
            }
        }
    }

    private func present(payload: Data, layout: ViewportLayout, start: Double, generation: Int) {
        let clear = needsClear || currentLayout != layout
        currentLayout = layout
        needsClear = false
        let now = recordFrameTimestamp()
        var out = clear ? Data("\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[2J".utf8) + payload : payload
        if clear || now - lastStatusBarUpdate >= 0.25 {
            lastStatusBarUpdate = now
            out.append(statusBar.render(state: currentStatusBarState()))
        }
        output.submit(data: out) { [self] in
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            renderQueue.async { [self] in
                if generation == bridgeGeneration, config.adaptive,
                   pacing.observe(seconds: elapsed, target: currentFPS) {
                    bridge.setFPS(fps: pacing.fps(target: currentFPS))
                }
                renderPendingFrame()
            }
        }
    }
}
