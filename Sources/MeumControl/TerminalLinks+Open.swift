// What a click on a file or folder may open it with: an allow-list. Text, source, images, PDF and audio or video
// open; everything else (apps, installers, disk images, archives, location files, profiles, packages, files of no
// known kind) is only shown in Finder. Pure: callers pass in the content type and the file's flags.
import Foundation
import UniformTypeIdentifiers

extension TerminalLinks {
    /// How a click may open a file.
    public enum FileOpen: Equatable, Sendable {
        /// Plain text, source, Markdown, JSON, YAML, HTML, CSV: the chosen editor, else the file's default app.
        case text
        /// Text that runs or acts in its own app (a script, an executable, a property list or a profile, which is
        /// XML): only in a text editor, never in the file's default app.
        case textInEditor
        /// An image, a PDF, audio or video: the file's default app.
        case view
        /// Anything else: shown in Finder, never opened.
        case finder
    }

    /// Text kinds whose default app shows them (an editor, a Markdown reader, a browser for HTML).
    static let viewableText: [UTType] = [.plainText, .sourceCode, .json, .yaml, .html, .commaSeparatedText,
                                         .tabSeparatedText]
    /// Other kinds a default app only shows.
    static let viewable: [UTType] = [.image, .pdf, .audiovisualContent]

    /// The allow-list. `type` nil means macOS knows no type for the file, which is read as text.
    public static func fileOpen(type: UTType?, isExecutable: Bool, isPackage: Bool) -> FileOpen {
        if isPackage { return .finder }
        guard let type else { return isExecutable ? .textInEditor : .text }
        let isText = type.conforms(to: .text) || type.conforms(to: .sourceCode)
        if isText {
            if isExecutable || type.conforms(to: .script) { return .textInEditor }
            return viewableText.contains { type.conforms(to: $0) } ? .text : .textInEditor
        }
        if isExecutable { return .finder }
        return viewable.contains { type.conforms(to: $0) } ? .view : .finder
    }

    /// Whether opening the folder at `path` would launch or act rather than show its contents: a package, or a
    /// folder whose suffix names a bundle or package kind (`X.app`, `Try.playground`). Such a folder is shown in
    /// Finder. A folder with no suffix, or one macOS knows no kind for (`v1.2`), opens.
    public static func folderActsWhenOpened(_ path: String, isPackage: Bool) -> Bool {
        if isPackage { return true }
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, let t = UTType(filenameExtension: ext), t.isDeclared else { return false }
        return t.conforms(to: .package) || t.conforms(to: .bundle) || t.conforms(to: .application)
    }
}
