// Compile only. Never issue GPU commands or construct the scene's bindings.
import Foundation
import Metal

guard let device = MTLCreateSystemDefaultDevice() else { fatalError("Metal unavailable") }
for path in CommandLine.arguments.dropFirst() {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let library = try device.makeLibrary(source: source, options: nil)
    guard library.makeFunction(name: "vs_main")?.functionType == .vertex,
          library.makeFunction(name: "fs_main")?.functionType == .fragment else {
        fatalError("Missing Ball Agent entry points in \(path)")
    }
    print("\(path) compiled on \(device.name)")
}
