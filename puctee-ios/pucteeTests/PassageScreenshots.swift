import SwiftUI
import Testing

/// Capture SwiftUI forms that contain UIKit-backed controls or a ScrollView.
/// Use only synthetic, local view models here. Never attach real account data.
@MainActor
func recordScreen<Content: View>(_ content: Content, named name: String,
                                 scheme: ColorScheme, size: CGSize = CGSize(width: 393, height: 852)) throws {
  let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
  let window = UIWindow(windowScene: scene)
  window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
  let host = UIHostingController(rootView: content.environment(\.colorScheme, scheme))
  window.frame = CGRect(origin: .zero, size: size)
  window.rootViewController = host
  // UIKit-backed controls need a scene, but presenting a second window
  // for a single layout pass interrupts appearance transitions in the test host.
  defer { window.rootViewController = nil }
  let view = try #require(host.view)
  view.frame = window.bounds
  window.layoutIfNeeded()
  view.layoutIfNeeded()
  let format = UIGraphicsImageRendererFormat()
  format.scale = 2
  let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
    view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
  }
  #expect(image.size == size)
  // A successful render of just the background is not usable visual evidence.
  let bitmap = try #require(image.cgImage)
  var values = [UInt8](repeating: 0, count: 128 * 256)
  try values.withUnsafeMutableBytes { bytes in
    let sample = try #require(CGContext(data: bytes.baseAddress, width: 128, height: 256,
                                        bitsPerComponent: 8, bytesPerRow: 128,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    sample.draw(bitmap, in: CGRect(x: 0, y: 0, width: 128, height: 256))
  }
  #expect(Int(values.max() ?? 0) - Int(values.min() ?? 0) > 80)
  #if compiler(>=6.2)
  Attachment.record(try #require(image.pngData()), named: name + ".png")
  #endif
}
