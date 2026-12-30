import Foundation

/// Files of this Mac that go to the other one or come from it.
public enum LocalFiles {
    static func checkFolder(_ folder: URL) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw ToolError("There is no folder \(folder.path) on this Mac.")
        }
    }

    public static func checkSource(_ file: URL) throws {
        guard let type = try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType else {
            throw ToolError("There is no file or folder \(file.path) on this Mac, or it cannot be read.")
        }
        // It would be copied as a link, which leads nowhere on the other Mac.
        guard type != .typeSymbolicLink else {
            throw ToolError("\(file.path) is a symbolic link. Give the path of what it points to.")
        }
        guard type == .typeRegular || type == .typeDirectory else {
            throw ToolError("\(file.path) is neither a file nor a folder.")
        }
        guard FileManager.default.isReadableFile(atPath: file.path) else {
            throw ToolError("\(file.path) cannot be read.")
        }
    }

    /// Replaces nothing: a name that is taken gets a number, as in Finder.
    public static func move(_ file: URL, into folder: URL) throws -> URL {
        let name = file.lastPathComponent as NSString
        var target = folder.appendingPathComponent(file.lastPathComponent)
        var number = 2
        while true {
            do {
                try FileManager.default.moveItem(at: file, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                let ending = name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"
                target = folder.appendingPathComponent("\(name.deletingPathExtension) \(number)\(ending)")
                number += 1
            }
        }
    }
}
