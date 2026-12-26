import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Picture {
    static func render(_ image: CGImage, _ mapping: PictureMapping, _ format: PictureFormat) throws -> Data {
        guard let cropped = image.cropping(to: mapping.region.cgRect) else {
            throw ToolError("The picture could not be cut.")
        }
        guard let context = CGContext(
            data: nil, width: mapping.width, height: mapping.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ToolError("There is not enough memory for the picture.") }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: mapping.width, height: mapping.height))

        let data = NSMutableData()
        let type = format == .png ? UTType.png : UTType.jpeg
        guard let drawn = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw ToolError("The picture could not be made.") }
        CGImageDestinationAddImage(
            destination, drawn, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError("The picture could not be made.") }
        return data as Data
    }
}
