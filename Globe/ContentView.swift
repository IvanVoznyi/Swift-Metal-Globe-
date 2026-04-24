import SwiftUI

struct ContentView: View {
    @State private var renderLayer: RenderLayer = .landAndWater
    @State private var rotationSpeed: Float = 0.005
    var body: some View {
        VStack {
            GlobeView(
                rotationSpeed: rotationSpeed,
                backgroundColor: Color.clear,
                landColor: .black,
                waterColor: .white,
                borderColor: .black,
                renderLayer: renderLayer
            )
            
            Picker("Mode", selection: $renderLayer) {
                Text("Land&Water").tag(RenderLayer.landAndWater)
                Text("Land Only")
                    .tag(RenderLayer.land)
                Text("Water Only")
                    .tag(RenderLayer.water)
                Text("Border")
                    .tag(RenderLayer.border)
            }
            .pickerStyle(.segmented)
            .padding()
            VStack(alignment: .leading) {
                Text("Rotation Speed")
                MagneticSlider(rotationSpeed: $rotationSpeed)
            }
            .padding(.horizontal, 15)
            
        }
        .background(.gray.opacity(0.4))
    }
}

struct MagneticSlider: View {
    @Binding var rotationSpeed: Float
    
    let minValue: Float = 0.000
    let maxValue: Float = 0.050
    let snapTarget: Float = 0.005
    let snapThreshold: Float = 0.0015
    
    private var magneticBinding: Binding<Float> {
        Binding<Float>(
            get: { rotationSpeed },
            set: { newValue in
                if abs(newValue - snapTarget) < snapThreshold {
                    rotationSpeed = snapTarget
                } else {
                    rotationSpeed = newValue
                }
            }
        )
    }
    
    var body: some View {
        Slider(value: magneticBinding, in: minValue...maxValue)
            .tint(rotationSpeed == snapTarget ? .green : .blue)
    }
}

#Preview {
    ContentView()
}
