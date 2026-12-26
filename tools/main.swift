// Run by the cloud build: makes sure the GPU code in Shaders.swift compiles.
import Foundation
import Metal

guard let device = MTLCreateSystemDefaultDevice() else {
    print("No GPU on this machine, so the shader check was skipped.")
    exit(0)
}
do {
    let library = try device.makeLibrary(source: shaderSource, options: nil)
    print("Shaders compile: \(library.functionNames.joined(separator: ", "))")
} catch {
    print("Shader error: \(error)")
    exit(1)
}
