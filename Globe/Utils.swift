import Foundation
import simd

private struct Vertex {
    var position: SIMD2<Float>
}

private struct BorderVertex {
    var position: SIMD2<Float>
    var normal: SIMD2<Float>
}

private struct MapData: Codable {
    let width: Float
    let height: Float
    let shapes: [Shape]
}

private struct Shape: Codable {
    let type: String?
    let mesh: MeshData?
    let lines: [[Float]]?
}

private struct MeshData: Codable {
    let vertices: [Float]
    let indices: [UInt32]
}

private func processBorders(_ mapData: MapData) -> (vertices: [BorderVertex], indices: [UInt32]) {
    let imageWidth = mapData.width
    let imageHeight = mapData.height
    
    let topBoundary: Float = 1
    let bottomBoundary: Float = -1
    let totalHeightRange = topBoundary - bottomBoundary
    
    var allVertices: [BorderVertex] = []
    var allIndices: [UInt32] = []
    var indexOffset: UInt32 = 0
    
    for shape in mapData.shapes {
        guard let lines = shape.lines else { continue }
        
        for lineCoordinates in lines {
            let pointCount = lineCoordinates.count / 2
            guard pointCount > 1 else { continue }
            
            var segmentVertices: [BorderVertex] = []
            var segmentIndices: [UInt32] = []
            
            // Map coordinates to normalized space (-1 to 1)
            var mappedPoints: [SIMD2<Float>] = []
            for i in stride(from: 0, to: lineCoordinates.count, by: 2) {
                let x = lineCoordinates[i]
                let y = lineCoordinates[i + 1]
                let finalX = ((x / imageWidth) * 2.0) - 1.0
                let yRatio = y / imageHeight
                let finalY = topBoundary - (yRatio * totalHeightRange)
                mappedPoints.append(SIMD2<Float>(finalX, finalY))
            }
            
            // Generate Mesh Strips with Normals
            for i in 0..<mappedPoints.count {
                let current = mappedPoints[i]
                var dir = SIMD2<Float>(0, 0)
                
                if i < mappedPoints.count - 1 {
                    dir = normalize(mappedPoints[i + 1] - current)
                } else if i > 0 {
                    dir = normalize(current - mappedPoints[i - 1])
                }
                
                let normal = SIMD2<Float>(-dir.y, dir.x)
                
                // Add left and right vertices for the thick line
                segmentVertices.append(BorderVertex(position: current, normal: normal))
                segmentIndices.append(UInt32(segmentVertices.count - 1))
                
                segmentVertices.append(BorderVertex(position: current, normal: -normal))
                segmentIndices.append(UInt32(segmentVertices.count - 1))
            }

            if !allIndices.isEmpty {
                let lastVertexX = allVertices.last!.position.x
                let nextVertexX = segmentVertices.first!.position.x
                
                // In normalized space (-1.0 to 1.0), the total world width is 2.0.
                // If the jump from the end of one line to the start of the next is huge (> 1.0),
                // it means the continent wrapped around the back of the sphere.
                let xJump = abs(lastVertexX - nextVertexX)
                
                if xJump < 1.0 {
                    // CLOSE JUMP: Add a simple bridge
                    allIndices.append(allIndices.last!)
                    allIndices.append(segmentIndices.first! + indexOffset)
                } else {
                    // WORLD-WRAP JUMP: Add a 4-point degenerate reset to teleport the GPU
                    // without drawing a visible line across the globe.
                    let lastIdx = allIndices.last!
                    let firstIdx = segmentIndices.first! + indexOffset
                    allIndices.append(contentsOf: [lastIdx, lastIdx, firstIdx, firstIdx])
                }
            }
            
            allVertices.append(contentsOf: segmentVertices)
            allIndices.append(contentsOf: segmentIndices.map { $0 + indexOffset })
            indexOffset = UInt32(allVertices.count)
        }
    }
    return (allVertices, allIndices)
}

private func processMesh(_ mapData: MapData) -> (vertices: [Vertex], indices: [UInt32]) {
    let imageWidth = mapData.width
    let imageHeight = mapData.height
    let topBoundary: Float = 1
    let bottomBoundary: Float = -1
    let totalHeightRange = topBoundary - bottomBoundary
    let seamLimit = imageWidth * 0.45 // 45% of width is the threshold for a wrap
    
    var processedVertices: [Vertex] = []
    var processedIndices: [UInt32] = []
    var indexOffset: UInt32 = 0
    
    for shape in mapData.shapes {
        guard let mesh = shape.mesh else { continue }
        let vertexCount = mesh.vertices.count / 2
        var shapeVertices: [Vertex] = []
        
        for i in stride(from: 0, to: mesh.vertices.count, by: 2) {
            let x = mesh.vertices[i]
            let y = mesh.vertices[i + 1]
            let finalX = ((x / imageWidth) * 2.0) - 1.0
            let finalY = topBoundary - ((y / imageHeight) * totalHeightRange)
            shapeVertices.append(Vertex(position: SIMD2<Float>(finalX, finalY)))
        }
        
        let rawIndices = mesh.indices
        for i in stride(from: 0, to: rawIndices.count - 2, by: 3) {
            let r0 = Int(rawIndices[i]), r1 = Int(rawIndices[i + 1]), r2 = Int(rawIndices[i + 2])
            
            let x0 = mesh.vertices[r0 * 2], x1 = mesh.vertices[r1 * 2], x2 = mesh.vertices[r2 * 2]
            
            // SEAM CULLING: If any triangle spans more than 45% of the image, it's a wrap ghost.
            let jump = max(x0, max(x1, x2)) - min(x0, min(x1, x2))
            if jump > seamLimit { continue }
            
            processedIndices.append(UInt32(r0) + indexOffset)
            processedIndices.append(UInt32(r1) + indexOffset)
            processedIndices.append(UInt32(r2) + indexOffset)
        }
        
        processedVertices.append(contentsOf: shapeVertices)
        indexOffset += UInt32(vertexCount)
    }
    return (processedVertices, processedIndices)
}

func combineAllDataToBin() {
    let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    
    guard let landURL = Bundle.main.url(forResource: "land", withExtension: "json"),
          let waterURL = Bundle.main.url(forResource: "water", withExtension: "json"),
          let borderURL = Bundle.main.url(forResource: "border", withExtension: "json") else {
        print("❌ JSON files not found.")
        return
    }
    
    do {
        let decoder = JSONDecoder()
        let landMap = try decoder.decode(MapData.self, from: Data(contentsOf: landURL))
        let waterMap = try decoder.decode(MapData.self, from: Data(contentsOf: waterURL))
        let borderMap = try decoder.decode(MapData.self, from: Data(contentsOf: borderURL))
        
        let landData = processMesh(landMap)
        let waterData = processMesh(waterMap)
        let borderData = processBorders(borderMap)
        
        let header = [
            UInt32(landData.vertices.count), UInt32(landData.indices.count),
            UInt32(waterData.vertices.count), UInt32(waterData.indices.count),
            UInt32(borderData.vertices.count), UInt32(borderData.indices.count)
        ]
        
        var binaryData = Data()
        header.withUnsafeBufferPointer { binaryData.append($0) }
        
        landData.vertices.withUnsafeBufferPointer { binaryData.append($0) }
        landData.indices.withUnsafeBufferPointer { binaryData.append($0) }
        
        waterData.vertices.withUnsafeBufferPointer { binaryData.append($0) }
        waterData.indices.withUnsafeBufferPointer { binaryData.append($0) }
        
        borderData.vertices.withUnsafeBufferPointer { binaryData.append($0) }
        borderData.indices.withUnsafeBufferPointer { binaryData.append($0) }
        
        let outputURL = documentsURL.appendingPathComponent("CombinedNormalizedMap.bin")
        try binaryData.write(to: outputURL)
        print("✅ SUCCESS: Binary saved to \(outputURL.path)")
    } catch {
        print("❌ Error: \(error)")
    }
}
