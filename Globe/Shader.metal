#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position;
};

struct Uniforms {
    float4x4 modelViewProjectionMatrix;
    float sphereRadius;
    float4 color;
};

struct VertexOut {
    float4 position [[position]];
    float4 color;
};

struct BorderVertexIn {
    float2 position;
    float2 normal;
};

vertex VertexOut borderVertex(uint vertexID [[vertex_id]],
                                   constant BorderVertexIn *vertices [[buffer(0)]],
                                   constant float &thickness [[buffer(2)]],
                                   constant Uniforms &uniforms [[buffer(3)]]) {
    
    float2 basePos = vertices[vertexID].position;
    float2 normal = vertices[vertexID].normal;
    
    float2 expandedPos = basePos + normal * (thickness / 2.0);
    
    float theta = -expandedPos.x * M_PI_F;
    float phi = expandedPos.y * (M_PI_F / 2.0);
    
    float r = uniforms.sphereRadius + 0.001;
    
    float3 spherePosition;
    spherePosition.x = r * cos(phi) * cos(theta);
    spherePosition.y = r * sin(phi);
    spherePosition.z = r * cos(phi) * sin(theta);
    
    VertexOut out;
    out.position = uniforms.modelViewProjectionMatrix * float4(spherePosition, 1.0);
    out.color = uniforms.color;
    
    return out;
}
vertex VertexOut vertexShader(uint vertexID [[vertex_id]],
                              constant VertexIn *vertices [[buffer(0)]],
                              constant Uniforms &uniforms [[buffer(1)]]) {
    VertexOut out;
    float2 pos2D = vertices[vertexID].position;
    
    float theta = -pos2D.x * M_PI_F;
    float phi = pos2D.y * (M_PI_F / 2.0);
    float r = uniforms.sphereRadius;
    
    float3 spherePosition;
    
    spherePosition.x = r * cos(phi) * cos(theta);
    spherePosition.y = r * sin(phi);
    spherePosition.z = r * cos(phi) * sin(theta);
    
    out.position = uniforms.modelViewProjectionMatrix * float4(spherePosition, 1.0);
    out.color = uniforms.color;
    
    return out;
}

fragment float4 fragmentShader(VertexOut in [[stage_in]],
                               bool isFrontFacing [[front_facing]]) {
    
    float4 finalColor = in.color;
    
    if (!isFrontFacing) {
        float luminance = dot(finalColor.rgb, float3(0.299, 0.587, 0.114));
        
        if (luminance > 0.5) {
            finalColor.rgb *= 0.4;
        } else {
            finalColor.rgb = mix(finalColor.rgb, float3(1.0, 1.0, 1.0), 0.4);
        }
        
        finalColor.a *= 0.6;
    }
    
    return finalColor;
}
