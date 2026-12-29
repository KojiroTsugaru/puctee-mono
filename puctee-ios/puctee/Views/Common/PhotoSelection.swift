import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A canceled picker keeps the previous choice. An unreadable replacement
/// requires an explicit remove or a new choice before anything is uploaded.
@MainActor @Observable
final class PhotoSelection {
  var item: PhotosPickerItem?
  private(set) var data: Data?
  private(set) var loading = false
  private(set) var failed = false
  private var revision = UUID()

  func clear() {
    revision = UUID()
    item = nil
    data = nil
    loading = false
    failed = false
  }

  func loadSelection() async {
    guard let selected = item else { return }
    await load { try await selected.loadTransferable(type: Data.self) }
    if item == selected { item = nil }
  }

  func load(_ read: () async throws -> Data?) async {
    let token = UUID()
    revision = token
    loading = true
    failed = false
    defer { if token == revision { loading = false } }
    do {
      guard let input = try await read() else { throw AuthError.invalidResponse }
      try Task.checkCancellation()
      let jpeg = try await Self.thumbnail(input)
      guard !Task.isCancelled, token == revision else { return }
      data = jpeg
    } catch {
      guard !Task.isCancelled, token == revision else { return }
      failed = true
    }
  }

  // Downsample while decoding, apply orientation and omit source metadata.
  private nonisolated static func thumbnail(_ input: Data) async throws -> Data {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1600
    ]
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(input as CFData, nil),
          let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw AuthError.invalidResponse }
    CGImageDestinationAddImage(destination, bitmap,
                               [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination), output.length <= 10_500_000 else {
      throw AuthError.invalidResponse
    }
    return output as Data
  }
}
