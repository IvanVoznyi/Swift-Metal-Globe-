import Foundation
import MetalKit
import simd
import SwiftUI

private struct BorderVertex {
    var position: SIMD2<Float>
    var normal: SIMD2<Float>
}

struct Uniforms {
    var modelViewProjectionmatrix: matrix_float4x4
    var sphereRadius: Float
    var color: SIMD4<Float>
}

struct RenderMesh {
    var layerMask: RenderLayer
    var indexCount: Int
    var vertexBuffer: MTLBuffer
    var indexBuffer: MTLBuffer
    var color: SIMD4<Float>
}

struct RenderLayer: OptionSet, Hashable {
    let rawValue: UInt32
    
    static let land  = RenderLayer(rawValue: 1 << 0)
    static let water = RenderLayer(rawValue: 1 << 1)
    static let border = RenderLayer(rawValue: 1 << 2)
    
    static let landAndWater: RenderLayer = [.land, .water]
}

struct GlobeView: UIViewRepresentable {
    var rotationSpeed: Float = 0.005
    var backgroundColor: Color = .black
    var landColor: Color = .black
    var waterColor: Color = .white
    
    var borderColor: Color = .black
    var borderThickness: Float = 0.0010
    
    var renderLayer: RenderLayer = .landAndWater
    
    func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.device = MTLCreateSystemDefaultDevice()
        mtkView.delegate = context.coordinator
        
        mtkView.depthStencilPixelFormat = .depth32Float
        
        mtkView.isOpaque = false
        
        let bg = backgroundColor.rgba
        mtkView.clearColor = MTLClearColor(
            red: Double(bg.red),
            green: Double(bg.green),
            blue: Double(bg.blue),
            alpha: Double(bg.alpha)
        )
        
        let drag = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(context.coordinator.handlePan(_:))
        )
        
        drag.delegate = context.coordinator
        mtkView.addGestureRecognizer(drag)
        
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(context.coordinator.handleTap(_:))
        )
        
        tap.delegate = context.coordinator
        mtkView.addGestureRecognizer(tap)
        
        return mtkView
    }
    
    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.landColor = landColor.simd
        context.coordinator.waterColor = waterColor.simd
        context.coordinator.renderLayer = renderLayer
        
        context.coordinator.borderColor = borderColor.simd
        context.coordinator.borderThickness = borderThickness
        context.coordinator.rotationSpeed = rotationSpeed
        
        let bg = backgroundColor.rgba
        uiView.clearColor = MTLClearColor(
            red: Double(bg.red),
            green: Double(bg.green),
            blue: Double(bg.blue),
            alpha: Double(bg.alpha)
        )
    }
    
    func makeCoordinator() -> Renderer {        
        Renderer(
            landColor: landColor.simd,
            waterColor: waterColor.simd,
            borderColor: borderColor.simd,
            borderThickness: borderThickness,
            rotationSpeed: rotationSpeed,
            renderLayer: renderLayer
        )
    }
}

class Renderer: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
    var device: MTLDevice
    var commandQueue: MTLCommandQueue
    
    var standardPipelineState: MTLRenderPipelineState!
    var borderPipelineState: MTLRenderPipelineState!
    var depthState: MTLDepthStencilState!
    
    var mapBuffer: MTLBuffer?
    var renderMeshes: [RenderMesh] = []
    
    var rotationSpeed:Float = 0.005
    var landColor: SIMD4 = Color.black.simd
    var waterColor: SIMD4 = Color.white.simd
    var borderColor: SIMD4 = Color.black.simd
    var renderLayer: RenderLayer = .landAndWater
    var borderThickness: Float = 0.005
    
    private var dragOffset = SIMD2<Float>(0,0) {
        didSet {
            let rotationX = matrix_float4x4.rotation(radians: -dragOffset.x, axis: [1, 0, 0])
            let rotationY = matrix_float4x4.rotation(radians:  dragOffset.y, axis: [0, 1, 0])
            userRotationMatrix = rotationX * rotationY
        }
    }
    private var autoSpinAngle: Float = 0.0
    private var rotationDirection: Float = 1.0
    private var lastDragOffset = SIMD2<Float>(0,0)
    private var isDragging = false
    private var projectionMatrix: matrix_float4x4 = matrix_identity_float4x4
    private var viewMatrix: matrix_float4x4 = matrix_identity_float4x4
    private var userRotationMatrix: matrix_float4x4 = matrix_identity_float4x4
    
    init(
        landColor: SIMD4<Float>,
        waterColor: SIMD4<Float>,
        borderColor: SIMD4<Float>,
        borderThickness: Float,
        rotationSpeed: Float,
        renderLayer: RenderLayer
    ) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            // Provide dummy values so init doesn't crash in Preview
            self.device = MTLCreateSystemDefaultDevice()!
            self.commandQueue = self.device.makeCommandQueue()!
            super.init()
            return
        }
        
        self.landColor = landColor
        self.waterColor = waterColor
        self.borderColor = borderColor
        self.borderThickness = borderThickness
        self.rotationSpeed = rotationSpeed
        self.renderLayer = renderLayer
        
        self.device = device
        self.commandQueue = commandQueue
        super.init()
        setupPipelineStates()
        loadBinaryData()
    }
    
    private func setupPipelineStates() {
        guard let library = device.makeDefaultLibrary() else {
            fatalError("Could not load default library from main bundle")
        }
        
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        self.depthState = device.makeDepthStencilState(descriptor: depthDescriptor)
        
        let standardDescriptor = MTLRenderPipelineDescriptor()
        standardDescriptor.vertexFunction = library.makeFunction(name: "vertexShader")
        standardDescriptor.fragmentFunction = library.makeFunction(name: "fragmentShader")
        standardDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        standardDescriptor.depthAttachmentPixelFormat = .depth32Float
        
        if let attachment = standardDescriptor.colorAttachments[0] {
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        }
        
        let borderDescriptor = MTLRenderPipelineDescriptor()
        borderDescriptor.vertexFunction = library.makeFunction(name: "borderVertex")
        borderDescriptor.fragmentFunction = library.makeFunction(name: "fragmentShader")
        borderDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        borderDescriptor.depthAttachmentPixelFormat = .depth32Float
        
        if let attachment = borderDescriptor.colorAttachments[0] {
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        }
        
        do {
            self.standardPipelineState = try device.makeRenderPipelineState(descriptor: standardDescriptor)
            self.borderPipelineState = try device.makeRenderPipelineState(descriptor: borderDescriptor)
        } catch {
            fatalError("Failed to create pipeline states: \(error.localizedDescription)")
        }
    }
    
    private func loadBinaryData() {
        guard let url = Bundle.main.url(forResource: "map", withExtension: "bin"),
              let data = try? NSData(contentsOf: url, options: .mappedRead) else { return }
        
        let header = data.bytes.load(as: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32).self)
        let counts = [Int(header.0), Int(header.1), Int(header.2),
                      Int(header.3), Int(header.4), Int(header.5)]
        
        let strides = [
            MemoryLayout<SIMD2<Float>>.stride,
            MemoryLayout<UInt32>.stride,
            MemoryLayout<SIMD2<Float>>.stride,
            MemoryLayout<UInt32>.stride,
            MemoryLayout<BorderVertex>.stride,
            MemoryLayout<UInt32>.stride,
        ]
        
        let rawBase = data.bytes
        var offset = 24
        var staging = [MTLBuffer]()
        staging.reserveCapacity(6)
        
        for i in 0..<6 {
            let length = counts[i] * strides[i]
            guard length > 0,
                  let buf = device.makeBuffer(
                    bytes: rawBase.advanced(by: offset),
                    length: length,
                    options: .storageModeShared
                  ) else { return }
            staging.append(buf)
            offset += length
        }
        
        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let blit = cmdBuf.makeBlitCommandEncoder() else { return }
        
        var privateBufs = [MTLBuffer]()
        privateBufs.reserveCapacity(6)
        
        for buf in staging {
            guard let priv = device.makeBuffer(length: buf.length, options: .storageModePrivate) else { return }
            blit.copy(from: buf, sourceOffset: 0, to: priv, destinationOffset: 0, size: buf.length)
            privateBufs.append(priv)
        }
        
        blit.endEncoding()
        cmdBuf.commit()
        
        renderMeshes = zip([RenderLayer.land, .water, .border], stride(from: 0, to: 6, by: 2)).map { layer, i in
            RenderMesh(layerMask: layer, indexCount: counts[i + 1],
                       vertexBuffer: privateBufs[i], indexBuffer: privateBufs[i + 1],
                       color: [landColor, waterColor, borderColor][i / 2])
        }
    }
    
    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        if gesture.state == .ended {
            rotationDirection *= -1
        }
    }
    
    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: gesture.view)
        let sensitivity: Float = 0.005
        
        switch gesture.state {
        case .began:
            isDragging = true
        case .changed:
            dragOffset.x = lastDragOffset.x + Float(translation.y) * sensitivity
            dragOffset.y = lastDragOffset.y + Float(translation.x) * sensitivity
        case .ended, .cancelled:
            lastDragOffset = dragOffset
            isDragging = false
        default: break
        }
    }
    
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = gestureRecognizer.view else { return false }
        
        let point = touch.location(in: view)
        let center = SIMD2<Float>(Float(view.bounds.width / 2), Float(view.bounds.height / 2))
        let tap = SIMD2<Float>(Float(point.x), Float(point.y))
        
        let hitRadius = min(Float(view.bounds.width), Float(view.bounds.height)) * 0.38
        
        return length(tap - center) <= hitRadius
    }
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        let aspect = Float(size.width / size.height)
        
        self.viewMatrix = matrix_float4x4.lookAt(eye:[0,0,12.0], center: [0, 0, 0], up: [0, 1, 0])
        self.projectionMatrix = matrix_float4x4.perspective(fovyDegrees: 32, aspect: aspect, near: 0.1, far: 100)
    }
    
    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0 && view.drawableSize.height > 0 else { return }
        
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }
        
        if !isDragging {
            autoSpinAngle += rotationSpeed * rotationDirection
        }

        let autoSpinMatrix = matrix_float4x4.rotation(radians: autoSpinAngle, axis: [0, 1, 0])
        let mvp = projectionMatrix * viewMatrix * userRotationMatrix * autoSpinMatrix
        
        renderEncoder.setDepthStencilState(depthState)

        
        for mesh in renderMeshes {
            if renderLayer.isDisjoint(with: mesh.layerMask) { continue }
            
            var uniforms = Uniforms(modelViewProjectionmatrix: mvp, sphereRadius: 1.7, color: mesh.color)
            
            renderEncoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            renderEncoder.setFrontFacing(.counterClockwise)
            
            let primitiveType: MTLPrimitiveType
            
            if mesh.layerMask.contains(.border) {
                renderEncoder.setRenderPipelineState(borderPipelineState)
                renderEncoder.setVertexBytes(&self.borderThickness, length: MemoryLayout<Float>.stride, index: 2)
                renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 3)
                primitiveType = .triangleStrip
            } else {
                renderEncoder.setRenderPipelineState(standardPipelineState)
                renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                primitiveType = .triangle
            }
            
            renderEncoder.drawIndexedPrimitives(
                type: primitiveType,
                indexCount: mesh.indexCount,
                indexType: .uint32,
                indexBuffer: mesh.indexBuffer,
                indexBufferOffset: 0
            )
        }
        
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

extension matrix_float4x4 {
    static func translation(_ t: SIMD3<Float>) -> matrix_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1.0)
        return matrix
    }
    
    static func perspective(fovyDegrees: Float, aspect: Float, near: Float, far: Float) -> matrix_float4x4 {
        let fovRadians = radians(from: fovyDegrees)
        let yScale = 1 / tan(fovRadians / 2)
        let xScale = yScale / aspect
        
        let zRange = near - far
        let zScale = (far + near) / zRange
        let zTranslation = (2 * far * near) / zRange
        
        return matrix_float4x4(columns:(
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, zTranslation, 0)
        ))
    }
    
    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> matrix_float4x4 {
        let cameraZ = normalize(eye - center)
        let cameraRight = normalize(cross(up, cameraZ))
        let cameraUp = cross(cameraZ, cameraRight)
        
        return matrix_float4x4(columns: (
            SIMD4<Float>(cameraRight.x, cameraUp.x, cameraZ.x, 0),
            SIMD4<Float>(cameraRight.y, cameraUp.y, cameraZ.y, 0),
            SIMD4<Float>(cameraRight.z, cameraUp.z, cameraZ.z, 0),
            SIMD4<Float>(-dot(cameraRight, eye), -dot(cameraUp, eye), -dot(cameraZ, eye), 1)
        ))
    }
    
    static func rotation(radians: Float, axis: SIMD3<Float>) -> matrix_float4x4 {
        let cosAngle = cos(radians)
        let sinAngle = sin(radians)
        let oneMinusCos = 1 - cosAngle
        
        let normalizedAxis = normalize(axis)
        let x = normalizedAxis.x
        let y = normalizedAxis.y
        let z = normalizedAxis.z
        
        return matrix_float4x4(columns: (
            SIMD4<Float>(
                oneMinusCos * x * x + cosAngle,
                oneMinusCos * x * y + z * sinAngle,
                oneMinusCos * x * z - y * sinAngle, 0
            ),
            SIMD4<Float>(
                oneMinusCos * x * y - z * sinAngle,
                oneMinusCos * y * y + cosAngle,
                oneMinusCos * y * z + x * sinAngle, 0
            ),
            SIMD4<Float>(
                oneMinusCos * x * z + y * sinAngle,
                oneMinusCos * y * z - x * sinAngle,
                oneMinusCos * z * z + cosAngle, 0
            ),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }
    
    static func radians(from degrees: Float) -> Float {
        return degrees * .pi / 180
    }
}

extension Color {
    var simd: SIMD4<Float> {
        let vals = self.rgba
        return SIMD4<Float>(vals.red, vals.green, vals.blue, vals.alpha)
    }
    
    var rgba: (red: Float, green: Float, blue: Float, alpha: Float) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        
        return (Float(r), Float(g), Float(b), Float(a))
    }
}

#Preview {
    ContentView()
}
