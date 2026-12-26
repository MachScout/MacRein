import rootshellVNC

/// The text that Finder puts on the clipboard for "Copy as Pathname": paths
/// with a space between them, quoted as for a shell where they need it.
enum RemotePaths {
    /// PATH_MAX of macOS, with its zero at the end.
    static let maxLength = 1023

    /// With `intoFolder` the files go to a folder of the caller's choice. There
    /// a name with a dot in front can have a meaning, such as that of a shell's
    /// startup file, and this text is the other Mac's word, not the caller's.
    static func parse(_ text: String, intoFolder: Bool) throws -> [String] {
        var paths: [String] = []
        var current: String?
        var quote: Character?
        var escaped = false
        for character in text {
            if escaped {
                current = (current ?? "") + String(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if let open = quote {
                if character == open { quote = nil } else { current = (current ?? "") + String(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                current = current ?? ""
            } else if character.isWhitespace {
                if let path = current { paths.append(path) }
                current = nil
            } else {
                current = (current ?? "") + String(character)
            }
        }
        if let current { paths.append(current) }
        guard quote == nil, !escaped, (1...Command.maxFiles).contains(paths.count),
              paths.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= maxLength && !$0.utf8.contains(0) }) else {
            throw ToolError("""
                The remote clipboard holds no paths of files. Select up to \(Command.maxFiles) files in Finder and press \
                option+cmd+c (Copy as Pathname), not cmd+c, whose files macOS does not give to viewers. Or give paths.
                """)
        }
        for path in paths { try checkName(path) }
        if intoFolder, let hidden = paths.first(where: isHidden) {
            throw ToolError("""
                Nothing was copied: the remote clipboard names \(hidden), a hidden file. Files whose names begin with a \
                dot go into a folder of this Mac only if you name them in paths. Do that only if you want this file there.
                """)
        }
        return paths
    }

    /// What comes is compared with the name that was asked for, so there has to be one.
    static func checkName(_ path: String) throws {
        guard VNCFileTransferController.requestedName(ofPath: path) != nil else {
            throw ToolError("\(path) has no name of a file or folder at its end. Give the path of one, without \"..\" at the end.")
        }
    }

    /// Looks at scalars, because a dot with a combining mark is another
    /// character, and past those without a look, which HFS+ leaves out of names.
    private static func isHidden(_ path: String) -> Bool {
        VNCFileTransferController.requestedName(ofPath: path)?.unicodeScalars
            .first { !$0.properties.isDefaultIgnorableCodePoint } == "."
    }
}
