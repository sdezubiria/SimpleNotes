import Cocoa
import Carbon
import UniformTypeIdentifiers

// MARK: - Storage (plain .md files, one per note)

final class Store {
    let dir: URL
    private(set) var files: [URL] = []

    init() {
        if let custom = ProcessInfo.processInfo.environment["SIMPLENOTES_DIR"], !custom.isEmpty {
            dir = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SimpleNotes", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NoteImages.dir = dir
        reload()
    }

    func reload() {
        files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func create() -> Int {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let name = f.string(from: Date()) + ".md"
        try? "".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        reload()
        return files.firstIndex { $0.lastPathComponent == name } ?? max(0, files.count - 1)
    }

    func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func write(_ url: URL, _ text: String) { try? text.write(to: url, atomically: true, encoding: .utf8) }

    func remove(_ url: URL, toTrash: Bool) {
        if toTrash { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        else { try? FileManager.default.removeItem(at: url) }
        reload()
    }
}

// MARK: - Images (pasted screenshots are plain files in <notes>/images/, referenced as ![](images/…))

extension NSPasteboard.PasteboardType {
    /// The markdown of a copied selection, so pasting it back into SimpleNotes keeps image references as they are.
    static let simpleNotes = NSPasteboard.PasteboardType("local.simplenotes.markdown")
}

enum NoteImages {
    nonisolated(unsafe) static var dir = URL(fileURLWithPath: NSTemporaryDirectory())   // the notes folder (set by Store)
    static var folder: URL { dir.appendingPathComponent("images", isDirectory: true) }
    /// ![alt](path) anywhere in a line
    static let ref = rx("!\\[([^\\]\\n]*)\\]\\(([^)\\n]+)\\)")
    /// a line holding nothing but an image: drawn as the picture, edited as one block
    private static let line = rx("^[ \\t]*!\\[[^\\]\\n]*\\]\\(([^)\\n]+)\\)[ \\t]*$")
    nonisolated(unsafe) private static var cache: [String: NSImage] = [:]

    /// A local image file for a markdown path (relative to the notes folder, absolute, ~ or file://).
    static func resolve(_ path: String) -> URL? {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("<"), p.hasSuffix(">") { p = String(p.dropFirst().dropLast()) }
        let url: URL
        if p.hasPrefix("file://") {
            guard let u = URL(string: p) else { return nil }
            url = u
        } else {
            let d = p.removingPercentEncoding ?? p
            if d.contains("://") { return nil }                       // remote images aren't fetched
            url = d.hasPrefix("/") || d.hasPrefix("~") ? URL(fileURLWithPath: (d as NSString).expandingTildeInPath)
                                                       : dir.appendingPathComponent(d)
        }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func image(_ url: URL) -> NSImage? {
        if let i = cache[url.path] { return i }
        guard let i = NSImage(contentsOf: url), i.size.width > 0, i.size.height > 0 else { return nil }
        cache[url.path] = i
        return i
    }

    /// The picture for a line that is only an image reference.
    static func lineImage(_ text: String) -> (url: URL, image: NSImage)? {
        guard text.contains("!["),
              let m = line.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              let url = resolve((text as NSString).substring(with: m.range(at: 1))), let img = image(url) else { return nil }
        return (url, img)
    }

    /// On-screen size: never wider than the text, never taller than 480pt.
    static func displaySize(_ img: NSImage, width: CGFloat) -> NSSize {
        let s = img.size
        let k = min(1, max(40, width) / s.width, 480 / s.height)
        return NSSize(width: round(s.width * k), height: round(s.height * k))
    }

    /// Range (without the newline) of the image line around `loc`, if that line shows a picture.
    static func block(in s: NSString, at loc: Int) -> NSRange? {
        guard loc >= 0, loc <= s.length, s.length > 0 else { return nil }
        var lr = s.lineRange(for: NSRange(location: loc, length: 0))
        if lr.length > 0, s.character(at: lr.upperBound - 1) == 10 { lr.length -= 1 }
        guard lr.length > 4, lineImage(s.substring(with: lr)) != nil else { return nil }
        var fenced = false
        s.enumerateSubstrings(in: NSRange(location: 0, length: lr.location), options: .byLines) { l, _, _, _ in
            if l?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true { fenced.toggle() }
        }
        return fenced ? nil : lr
    }

    // MARK: paste / drop in

    /// Takes the pictures on a pasteboard (screenshots, copied images, image files) into images/.
    /// Returns one markdown line per picture, or nothing when the pasteboard is really text.
    static func importImages(from pb: NSPasteboard) -> [String] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true,
                                                          .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        if let files = pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL], !files.isEmpty {
            return files.compactMap { src in
                let ext = src.pathExtension.lowercased()
                let alt = src.deletingPathExtension().lastPathComponent
                if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext) {
                    let dst = newFile(ext == "jpeg" ? "jpg" : ext)
                    return (try? FileManager.default.copyItem(at: src, to: dst)) != nil ? markdown(dst, alt: alt) : nil
                }
                guard let data = try? Data(contentsOf: src), let png = pngFrom(data) else { return nil }   // HEIC, TIFF…
                return save(png, alt: alt)
            }
        }
        // copied text that comes with a picture (a table from Numbers, say) stays text; a lone URL doesn't count
        let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard text.isEmpty || (text.contains("://") && !text.contains(where: \.isWhitespace)) else { return [] }
        var png = pb.data(forType: .png)
        if png == nil, NSImage.canInit(with: pb), let tiff = NSImage(pasteboard: pb)?.tiffRepresentation { png = pngFrom(tiff) }
        guard let png, let md = save(png, alt: "Screenshot") else { return [] }
        return [md]
    }

    private static func pngFrom(_ data: Data) -> Data? {
        NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    private static func save(_ png: Data, alt: String) -> String? {
        let dst = newFile("png")
        return (try? png.write(to: dst)) != nil ? markdown(dst, alt: alt) : nil
    }

    private static func newFile(_ ext: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = f.string(from: Date())
        var url = folder.appendingPathComponent("\(stamp).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stamp)-\(n).\(ext)"); n += 1
        }
        return url
    }

    private static func markdown(_ url: URL, alt: String) -> String {
        let clean = alt.replacingOccurrences(of: "[\\[\\]\\n]", with: " ", options: .regularExpression)
        return "![\(clean)](images/\(url.lastPathComponent))"
    }

    // MARK: copy out

    /// Local pictures referenced in some markdown, in order.
    static func urls(in md: String) -> [URL] {
        var seen = Set<String>(), out: [URL] = []
        for m in ref.matches(in: md, range: NSRange(location: 0, length: (md as NSString).length)) {
            if let u = resolve((md as NSString).substring(with: m.range(at: 2))), image(u) != nil,
               seen.insert(u.path).inserted { out.append(u) }
        }
        return out
    }

    /// The text other apps get: the markdown without its local image references.
    static func plainText(_ md: String) -> String {
        var out: [String] = []
        var afterImage = false
        for l in md.components(separatedBy: "\n") {
            let ns = l as NSString
            var kept = ns
            var hadImage = false
            for m in ref.matches(in: l, range: NSRange(location: 0, length: ns.length)).reversed()
                where resolve(ns.substring(with: m.range(at: 2))) != nil {
                kept = kept.replacingCharacters(in: m.range, with: "") as NSString
                hadImage = true
            }
            let blank = kept.trimmingCharacters(in: .whitespaces).isEmpty
            if hadImage && blank { afterImage = true; continue }
            // don't leave a double gap where a picture was
            if afterImage, blank, out.last.map({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true { continue }
            afterImage = false
            out.append(kept as String)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// Puts a selection that holds pictures on the clipboard so other apps get the pictures too:
    /// a lone picture as image data (like a screenshot), otherwise the picture files (like a Finder copy).
    /// Chat apps such as Claude keep only the files when a paste has both, so the text also goes along
    /// as a .md file, first in line; apps that read plain text still get it as text.
    static func copy(_ md: String, images: [URL], to pb: NSPasteboard) -> Bool {
        let text = plainText(md)
        let first = NSPasteboardItem()
        first.setString(md, forType: .simpleNotes)
        var items = [first]
        if text.isEmpty, images.count == 1, let data = try? Data(contentsOf: images[0]),
           let png = images[0].pathExtension.lowercased() == "png" ? data : pngFrom(data) {
            first.setData(png, forType: .png)
        } else {
            var files = images
            if !text.isEmpty {
                first.setString(text, forType: .string)
                if let note = textFile(text) { files.insert(note, at: 0) }
            }
            for (i, u) in files.enumerated() {
                let item = i == 0 ? first : NSPasteboardItem()
                item.setString(u.absoluteString, forType: .fileURL)
                if i > 0 { items.append(item) }
            }
        }
        pb.clearContents()
        return pb.writeObjects(items)
    }

    /// The copied text as a file named after its first line, in a cache folder that each copy replaces.
    private static func textFile(_ text: String) -> URL? {
        let fm = FileManager.default
        let clip = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SimpleNotes/Clipboard", isDirectory: true)
        try? fm.removeItem(at: clip)
        guard (try? fm.createDirectory(at: clip, withIntermediateDirectories: true)) != nil else { return nil }
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? ""
        var name = firstLine
            .replacingOccurrences(of: "^\\s*(?:#{1,6}\\s+|>\\s*|[-*+]\\s+(?:\\[[ xX]\\]\\s+)?|\\d+[.)]\\s+)", with: "",
                                  options: .regularExpression)
            .replacingOccurrences(of: "[/:\\\\*?\"<>|`]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if name.count > 40 { name = String(name.prefix(40)).trimmingCharacters(in: .whitespaces) }
        let url = clip.appendingPathComponent((name.isEmpty ? "Note" : name) + ".md")
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
    }
}

// MARK: - Live markdown styling

private func rx(_ p: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines])
}

final class Highlighter: NSObject, NSTextStorageDelegate {
    var size: CGFloat = 15
    /// Width available to pictures (the text column), kept up to date by NotePage.
    var imageWidth: CGFloat = 500
    /// Caret position: inline markers (**, `, links) stay visible only while the caret touches them.
    var caret = -1
    private let hiddenAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.01),
                                                               .foregroundColor: NSColor.clear]

    private var body: NSFont { .systemFont(ofSize: size) }
    private var mono: NSFont { .monospacedSystemFont(ofSize: size * 0.9, weight: .regular) }
    private let dim = NSColor.tertiaryLabelColor
    private let soft = NSColor.secondaryLabelColor
    private let accent = NSColor.controlAccentColor

    private let heading = rx("^(#{1,6})\\s+")
    private let quote = rx("^\\s*>+\\s?")
    private let task = rx("^(\\s*[-*+]\\s\\[([ xX])\\])(.*)$")
    private let list = rx("^\\s*(?:[-*+]|\\d+[.)])(?=\\s)")
    private let hr = rx("^\\s*(?:-{3,}|\\*{3,}|_{3,})\\s*$")
    private let code = rx("(`+)([^`\\n]+?)\\1")
    private let bold = rx("(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1")
    private let italic = rx("(?<![*_\\w])([*_])(?![*_\\s])(.+?)(?<![*_\\s])\\1(?![*_\\w])")
    private let strike = rx("(~~)(?=\\S)(.+?)(?<=\\S)~~")
    private let link = rx("\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)")
    private let bareURL = rx("(?<![(<])https?://[^\\s)>]+")

    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                     range: NSRange, changeInLength: Int) {
        if mask.contains(.editedCharacters) { caret = NSMaxRange(range); apply(ts) }
    }

    func restyle(_ ts: NSTextStorage) {
        ts.beginEditing(); apply(ts); ts.endEditing()
    }

    private func apply(_ ts: NSTextStorage) {
        let s = ts.string as NSString
        let full = NSRange(location: 0, length: s.length)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = size * 0.35
        ts.setAttributes([.font: body, .foregroundColor: NSColor.textColor, .paragraphStyle: para], range: full)

        var inFence = false
        s.enumerateSubstrings(in: full, options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            let line = s.substring(with: r)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                ts.addAttributes([.font: self.mono, .foregroundColor: self.dim], range: r)
                inFence.toggle()
                return
            }
            if inFence {
                ts.addAttributes([.font: self.mono, .foregroundColor: self.soft], range: r)
                return
            }
            self.styleLine(ts, line as NSString, at: r.location)
        }
        ts.fixAttributes(in: full)      // font fallback (emoji etc.) for text styled after the system's own fix-up
    }

    private func styleLine(_ ts: NSTextStorage, _ line: NSString, at base: Int) {
        let lr = NSRange(location: 0, length: line.length)
        func abs(_ r: NSRange) -> NSRange { NSRange(location: r.location + base, length: r.length) }
        func first(_ re: NSRegularExpression) -> NSTextCheckingResult? { re.firstMatch(in: line as String, range: lr) }

        func hide(_ r: NSRange) { if r.length > 0 { ts.addAttributes(hiddenAttrs, range: abs(r)) } }
        func touching(_ r: NSRange) -> Bool { caret >= base + r.location && caret <= base + r.upperBound }

        // An image line: the markdown is hidden and the line is made as tall as the picture NoteTextView draws in it.
        if let (_, img) = NoteImages.lineImage(line as String) {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = size * 0.35
            p.minimumLineHeight = NoteImages.displaySize(img, width: imageWidth).height + NoteTextView.imagePad * 2
            p.maximumLineHeight = p.minimumLineHeight
            ts.addAttributes(hiddenAttrs, range: abs(lr))
            ts.addAttribute(.paragraphStyle, value: p, range: abs(lr))
            return
        }

        // Block markers are always hidden (Notion-style); NoteTextView draws bullets, bars and rules.
        if first(hr) != nil {
            ts.addAttribute(.foregroundColor, value: touching(lr) ? dim : NSColor.clear, range: abs(lr)); return
        }
        if let m = first(heading) {
            let level = m.range(at: 1).length
            let scale: [CGFloat] = [1.6, 1.35, 1.18, 1.08, 1, 1]
            ts.addAttribute(.font, value: NSFont.systemFont(ofSize: size * scale[level - 1], weight: .bold), range: abs(lr))
            hide(m.range)
        } else if let m = first(quote) {
            ts.addAttribute(.foregroundColor, value: soft, range: abs(lr))
            addTrait(ts, abs(lr), .italicFontMask)
            let p = NSMutableParagraphStyle()
            p.lineSpacing = size * 0.35
            p.firstLineHeadIndent = 16; p.headIndent = 16
            ts.addAttribute(.paragraphStyle, value: p, range: abs(lr))
            hide(m.range)
        } else if let m = first(task) {
            ts.addAttribute(.foregroundColor, value: NSColor.clear, range: abs(m.range(at: 1)))
            if line.substring(with: m.range(at: 2)) != " " {
                ts.addAttributes([.foregroundColor: dim, .strikethroughStyle: NSUnderlineStyle.single.rawValue],
                                 range: abs(m.range(at: 3)))
            }
        } else if let m = first(list) {
            let marker = line.substring(with: m.range).trimmingCharacters(in: .whitespaces)
            let isBullet = ["-", "*", "+"].contains(marker)
            ts.addAttribute(.foregroundColor, value: isBullet ? NSColor.clear : soft, range: abs(m.range))
        }

        // Inline spans. Code first so its contents are left alone.
        var codeRanges: [NSRange] = []
        for m in code.matches(in: line as String, range: lr) {
            codeRanges.append(m.range)
            ts.addAttribute(.font, value: mono, range: abs(m.range))
            ts.addAttribute(.foregroundColor, value: soft, range: abs(m.range(at: 2)))
            let tick = m.range(at: 1).length
            let ticks = [NSRange(location: m.range.location, length: tick), NSRange(location: m.range.upperBound - tick, length: tick)]
            for t in ticks { touching(m.range) ? ts.addAttribute(.foregroundColor, value: dim, range: abs(t)) : hide(t) }
        }
        func free(_ r: NSRange) -> Bool { !codeRanges.contains { NSIntersectionRange($0, r).length > 0 } }

        func span(_ re: NSRegularExpression, _ style: (NSRange) -> Void) {
            for m in re.matches(in: line as String, range: lr) where free(m.range) {
                style(abs(m.range))
                let mk = m.range(at: 1).length
                let marks = [NSRange(location: m.range.location, length: mk), NSRange(location: m.range.upperBound - mk, length: mk)]
                for r in marks { touching(m.range) ? ts.addAttribute(.foregroundColor, value: dim, range: abs(r)) : hide(r) }
            }
        }
        span(bold) { addTrait(ts, $0, .boldFontMask) }
        span(italic) { addTrait(ts, $0, .italicFontMask) }
        span(strike) { ts.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: $0) }

        for m in link.matches(in: line as String, range: lr) where free(m.range) {
            let text = m.range(at: 1)
            if touching(m.range) {
                ts.addAttribute(.foregroundColor, value: dim, range: abs(m.range))
            } else {
                hide(NSRange(location: m.range.location, length: 1))
                hide(NSRange(location: text.upperBound, length: m.range.upperBound - text.upperBound))
            }
            let target = line.substring(with: m.range(at: 2))
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: accent]
            if let url = URL(string: target) { attrs[.link] = url }
            ts.addAttributes(attrs, range: abs(text))
        }
        for m in bareURL.matches(in: line as String, range: lr) where free(m.range) {
            if let url = URL(string: line.substring(with: m.range)) {
                ts.addAttributes([.link: url, .foregroundColor: accent], range: abs(m.range))
            }
        }
    }

    private func addTrait(_ ts: NSTextStorage, _ r: NSRange, _ t: NSFontTraitMask) {
        ts.enumerateAttribute(.font, in: r) { v, sub, _ in
            if let f = v as? NSFont {
                ts.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: t), range: sub)
            }
        }
    }
}

// MARK: - Text view that draws checkboxes for "- [ ]" / "- [x]"

final class NoteTextView: NSTextView {
    static let imagePad: CGFloat = 6
    var fontSize: CGFloat = 15 { didSet { needsDisplay = true } }
    private let task = rx("^\\s*[-*+] \\[([ xX])\\]")
    private var boxes: [(rect: NSRect, mark: Int)] = []
    private var pictures: [(rect: NSRect, url: URL)] = []
    var onWidthChange: (() -> Void)?
    private var lastWidth: CGFloat = 0

    /// Width a picture may use: the text column.
    var imageWidth: CGFloat {
        let pad = textContainer?.lineFragmentPadding ?? 5
        return frame.width - textContainerInset.width * 2 - pad * 2
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        if abs(s.width - lastWidth) > 0.5 { lastWidth = s.width; onWidthChange?() }
    }

    // selecting a picture tints it, so redraw it when the selection moves
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !pictures.isEmpty { needsDisplay = true }
    }

    // MARK: pictures in and out

    override func paste(_ sender: Any?) {
        if pasteSpecial(NSPasteboard.general, into: rangeForUserTextChange) { return }
        super.paste(sender)
    }

    /// Pastes markdown copied from SimpleNotes as is, and pictures as image lines. False: let NSTextView paste text.
    private func pasteSpecial(_ pb: NSPasteboard, into range: NSRange) -> Bool {
        guard range.location != NSNotFound else { return false }
        if let md = pb.string(forType: .simpleNotes) {
            let lines = md.components(separatedBy: "\n")
            insertBlock(md, at: range, imageFirst: NoteImages.lineImage(lines.first ?? "") != nil,
                        imageLast: NoteImages.lineImage(lines.last ?? "") != nil)
            return true
        }
        let images = NoteImages.importImages(from: pb)
        guard !images.isEmpty else { return false }
        insertBlock(images.joined(separator: "\n"), at: range, imageFirst: true, imageLast: true)
        return true
    }

    /// Inserts text, keeping image lines on lines of their own; a picture ends with the caret on a fresh line below it.
    private func insertBlock(_ md: String, at range: NSRange, imageFirst: Bool, imageLast: Bool) {
        let s = string as NSString
        var text = md
        if imageFirst, range.location > 0, s.character(at: range.location - 1) != 10 { text = "\n" + text }
        if imageLast { text += "\n" }
        insertText(text, replacementRange: range)
    }

    override func writeSelection(to pb: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let s = string as NSString
        let md = selectedRanges.map { s.substring(with: $0.rangeValue) }.joined(separator: "\n")
        let images = NoteImages.urls(in: md)
        if images.isEmpty { return super.writeSelection(to: pb, types: types) }
        return NoteImages.copy(md, images: images, to: pb)
    }

    // drags inside the note carry the markdown, so moving text keeps its pictures;
    // the image types keep Paste enabled when the clipboard holds only a screenshot
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.simpleNotes] + super.readablePasteboardTypes + [.fileURL, .png, .tiff]
    }

    override func preferredPasteboardType(from available: [NSPasteboard.PasteboardType],
                                          restrictedToTypesFrom allowed: [NSPasteboard.PasteboardType]?) -> NSPasteboard.PasteboardType? {
        if available.contains(.simpleNotes) { return .simpleNotes }
        return super.preferredPasteboardType(from: available, restrictedToTypesFrom: allowed)
    }

    override func readSelection(from pb: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .simpleNotes, let md = pb.string(forType: type) {
            insertText(md, replacementRange: rangeForUserTextChange)
            return true
        }
        if [.fileURL, .png, .tiff].contains(type), pasteSpecial(pb, into: rangeForUserTextChange) { return true }
        return super.readSelection(from: pb, type: type)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.simpleNotes, .fileURL, .png, .tiff]
    }

    override func dragOperation(for info: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        if [.fileURL, .png, .tiff].contains(type), (info.draggingSource as AnyObject?) !== self { return .copy }
        return super.dragOperation(for: info, type: type)
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        if (info.draggingSource as AnyObject?) !== self {
            let at = characterIndexForInsertion(at: convert(info.draggingLocation, from: nil))
            if pasteSpecial(info.draggingPasteboard, into: NSRange(location: at, length: 0)) {
                window?.makeFirstResponder(self)
                return true
            }
        }
        return super.performDragOperation(info)
    }

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        drawBoxes()
    }

    private let bullet = rx("^(\\s*)[-*+](?= )")
    private let quoteLine = rx("^\\s*>")
    private let rule = rx("^\\s*(?:-{3,}|\\*{3,}|_{3,})\\s*$")

    /// Draws what replaces the hidden markdown: checkboxes, bullet dots, quote bars, divider rules.
    private func drawBoxes() {
        boxes.removeAll()
        pictures.removeAll()
        guard let lm = layoutManager, let tc = textContainer else { return }
        let s = string as NSString
        let origin = textContainerOrigin
        let font = NSFont.systemFont(ofSize: fontSize)
        let size = round(fontSize * 0.95)
        let caret = selectedRange().location
        var inFence = false
        s.enumerateSubstrings(in: NSRange(location: 0, length: s.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            let line = s.substring(with: r)
            let full = NSRange(location: 0, length: (line as NSString).length)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); return }
            guard !inFence, r.length > 0 else { return }
            let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }

            if let (url, img) = NoteImages.lineImage(line) {
                let frag = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let size = NoteImages.displaySize(img, width: self.imageWidth)
                let rect = NSRect(x: origin.x + frag.minX + tc.lineFragmentPadding, y: origin.y + frag.minY + Self.imagePad,
                                  width: size.width, height: size.height)
                let selected = self.selectedRanges.contains { NSIntersectionRange($0.rangeValue, r).length > 0 }
                self.drawPicture(img, in: rect, selected: selected)
                self.pictures.append((rect, url))
                return
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.utf16.count
            let firstGlyph = lm.glyphIndexForCharacter(at: r.location + indent)
            let start = lm.boundingRect(forGlyphRange: NSRange(location: firstGlyph, length: 1), in: tc)
            let frag = lm.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
            let baseline = frag.minY + lm.location(forGlyphAt: firstGlyph).y + origin.y
            let midY = baseline - font.capHeight / 2

            if let m = self.task.firstMatch(in: line, range: full) {
                let box = NSRect(x: start.minX + origin.x + 1, y: midY - size / 2, width: size, height: size)
                self.drawBox(box, checked: (line as NSString).substring(with: m.range(at: 1)) != " ")
                self.boxes.append((box, r.location + m.range(at: 1).location))
            } else if self.bullet.firstMatch(in: line, range: full) != nil {
                let d = max(4, round(self.fontSize * 0.3))
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: start.midX + origin.x - d / 2, y: midY - d / 2, width: d, height: d)).fill()
            } else if self.quoteLine.firstMatch(in: line, range: full) != nil {
                let all = lm.boundingRect(forGlyphRange: glyphs, in: tc)
                NSColor.labelColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: NSRect(x: frag.minX + origin.x + 4, y: all.minY + origin.y + 2, width: 3, height: all.height - 4 - self.fontSize * 0.35),
                             xRadius: 1.5, yRadius: 1.5).fill()
            } else if self.rule.firstMatch(in: line, range: full) != nil,
                      !(caret >= r.location && caret <= r.upperBound) {
                NSColor.separatorColor.setFill()
                NSRect(x: origin.x + 5, y: round(midY), width: tc.size.width - 10, height: 1).fill()
            }
        }
    }

    private func drawPicture(_ img: NSImage, in r: NSRect, selected: Bool) {
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                 hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        if selected {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            shape.fill()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: -2, dy: -2), xRadius: 8, yRadius: 8)
            ring.lineWidth = 3
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
    }

    private func drawBox(_ r: NSRect, checked: Bool) {
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: r.width * 0.26, yRadius: r.width * 0.26)
        if checked {
            NSColor.labelColor.setFill(); path.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: r.minX + r.width * 0.26, y: r.minY + r.height * 0.52))
            tick.line(to: NSPoint(x: r.minX + r.width * 0.43, y: r.minY + r.height * 0.69))
            tick.line(to: NSPoint(x: r.minX + r.width * 0.75, y: r.minY + r.height * 0.32))
            tick.lineWidth = max(1.6, r.width * 0.12)
            tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NSColor.textBackgroundColor.setStroke(); tick.stroke()
        } else {
            path.lineWidth = 1.4
            NSColor.secondaryLabelColor.setStroke(); path.stroke()
        }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let hit = boxes.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(p) }) {
            let r = NSRange(location: hit.mark, length: 1)
            let new = (string as NSString).substring(with: r) == " " ? "x" : " "
            if shouldChangeText(in: r, replacementString: new) {
                textStorage?.replaceCharacters(in: r, with: new)
                didChangeText()
            }
            return
        }
        if e.clickCount == 2, let pic = pictures.first(where: { $0.rect.contains(p) }) {   // double-click opens the picture
            NSWorkspace.shared.open(pic.url)
            return
        }
        super.mouseDown(with: e)
    }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if boxes.contains(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(p) }) { NSCursor.pointingHand.set() }
        else if pictures.contains(where: { $0.rect.contains(p) }) { NSCursor.arrow.set() }
        else { super.mouseMoved(with: e) }
    }
}

// MARK: - Emoji ( :shortcode )

/// Every emoji the system knows, named by its Unicode name ("grinning face" -> grinning_face),
/// plus the common short names people type in Slack / GitHub / Notion.
enum Emoji {
    struct Entry { let char: String; let name: String; let words: [String] }

    static let aliases: [(String, String)] = [
        ("smile", "😄"), ("grin", "😁"), ("joy", "😂"), ("laughing", "😆"), ("wink", "😉"), ("blush", "😊"),
        ("heart_eyes", "😍"), ("kiss", "😘"), ("thinking", "🤔"), ("neutral", "😐"), ("sweat_smile", "😅"),
        ("cry", "😢"), ("sob", "😭"), ("angry", "😠"), ("rage", "😡"), ("scream", "😱"), ("sunglasses", "😎"),
        ("upside_down", "🙃"), ("eyes", "👀"), ("wave", "👋"), ("clap", "👏"), ("pray", "🙏"), ("muscle", "💪"),
        ("thumbsup", "👍"), ("+1", "👍"), ("thumbsdown", "👎"), ("-1", "👎"), ("ok_hand", "👌"), ("point_right", "👉"),
        ("raised_hands", "🙌"), ("heart", "❤️"), ("broken_heart", "💔"), ("sparkles", "✨"), ("star", "⭐"),
        ("fire", "🔥"), ("tada", "🎉"), ("party", "🥳"), ("rocket", "🚀"), ("100", "💯"), ("check", "✅"),
        ("white_check_mark", "✅"), ("x", "❌"), ("warning", "⚠️"), ("question", "❓"), ("exclamation", "❗"),
        ("bulb", "💡"), ("idea", "💡"), ("memo", "📝"), ("pencil", "✏️"), ("book", "📖"), ("bookmark", "🔖"),
        ("pin", "📌"), ("calendar", "📅"), ("clock", "🕒"), ("hourglass", "⏳"), ("bell", "🔔"), ("lock", "🔒"),
        ("key", "🔑"), ("link", "🔗"), ("email", "📧"), ("phone", "📱"), ("computer", "💻"), ("bug", "🐛"),
        ("gear", "⚙️"), ("hammer", "🔨"), ("wrench", "🔧"), ("chart", "📈"), ("money", "💰"), ("gift", "🎁"),
        ("trophy", "🏆"), ("medal", "🏅"), ("coffee", "☕"), ("beer", "🍺"), ("wine", "🍷"), ("pizza", "🍕"),
        ("cake", "🍰"), ("apple", "🍎"), ("sun", "☀️"), ("moon", "🌙"), ("cloud", "☁️"), ("rain", "🌧️"),
        ("snow", "❄️"), ("zap", "⚡"), ("rainbow", "🌈"), ("tree", "🌳"), ("flower", "🌸"), ("dog", "🐶"),
        ("cat", "🐱"), ("unicorn", "🦄"), ("house", "🏠"), ("car", "🚗"), ("airplane", "✈️"), ("plane", "✈️"),
        ("globe", "🌍"), ("music", "🎵"), ("camera", "📷"), ("art", "🎨"), ("brain", "🧠"), ("skull", "💀"),
        ("ghost", "👻"), ("poop", "💩"), ("shrug", "🤷"), ("facepalm", "🤦"), ("see_no_evil", "🙈"),
        ("arrow_right", "➡️"), ("arrow_left", "⬅️"), ("arrow_up", "⬆️"), ("arrow_down", "⬇️"),
        ("red_circle", "🔴"), ("green_circle", "🟢"), ("yellow_circle", "🟡"), ("blue_circle", "🔵"),
    ]

    static let all: [Entry] = {
        var out = aliases.map { Entry(char: $0.1, name: $0.0, words: $0.0.split(separator: "_").map(String.init)) }
        var seen = Set(aliases.map(\.0))
        let ranges: [ClosedRange<UInt32>] = [0x2190...0x2BFF, 0x1F000...0x1FAFF]
        for r in ranges {
            for v in r {
                guard let sc = Unicode.Scalar(v), sc.properties.isEmoji, sc.properties.isEmojiPresentation
                        || (0x2190...0x2BFF).contains(v), let n = sc.properties.name else { continue }
                let name = n.lowercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
                guard !seen.contains(name) else { continue }
                seen.insert(name)
                let ch = sc.properties.isEmojiPresentation ? String(sc) : String(sc) + "\u{FE0F}"
                out.append(Entry(char: ch, name: name, words: name.split(separator: "_").map(String.init)))
            }
        }
        return out
    }()

    /// Best matches for what was typed after ":" (short names first, then names that start with it, then any word).
    static func search(_ q: String, limit: Int = 8) -> [Entry] {
        let q = q.lowercased().replacingOccurrences(of: " ", with: "_")
        guard !q.isEmpty else { return [] }
        var exact: [Entry] = [], starts: [Entry] = [], word: [Entry] = []
        for e in all {
            if e.name == q { exact.append(e) }
            else if e.name.hasPrefix(q) { starts.append(e) }
            else if e.words.contains(where: { $0.hasPrefix(q) }) { word.append(e) }
        }
        starts.sort { $0.name.count < $1.name.count }
        word.sort { $0.name.count < $1.name.count }
        var out: [Entry] = [], chars = Set<String>()
        for e in exact + starts + word where !chars.contains(e.char) {
            chars.insert(e.char); out.append(e)
            if out.count == limit { break }
        }
        return out
    }

    static func exact(_ q: String) -> Entry? { all.first { $0.name == q.lowercased() } }
}

// MARK: - Slash menu ( / commands)

struct SlashCommand {
    let title: String
    let hint: String
    let keys: [String]
    let apply: (NSTextView, NSRange) -> Void   // range = the "/query" text
}

final class SlashMenuView: NSView {
    static let rowH: CGFloat = 26, pad: CGFloat = 5, width: CGFloat = 230
    var items: [SlashCommand] = [] { didSet { selected = 0; needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var onPick: ((Int) -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func draw(_ dirty: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.textBackgroundColor.setFill(); bg.fill()
        NSColor.separatorColor.setStroke(); bg.lineWidth = 1; bg.stroke()
        let font = NSFont.systemFont(ofSize: 13)
        let hintFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for (i, it) in items.enumerated() {
            let row = NSRect(x: Self.pad, y: Self.pad + CGFloat(i) * Self.rowH,
                             width: bounds.width - Self.pad * 2, height: Self.rowH)
            if i == selected {
                NSColor.labelColor.withAlphaComponent(0.08).setFill()
                NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill()
            }
            let t = it.title as NSString
            let ta: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            t.draw(at: NSPoint(x: row.minX + 8, y: row.midY - t.size(withAttributes: ta).height / 2), withAttributes: ta)
            let h = it.hint as NSString
            let ha: [NSAttributedString.Key: Any] = [.font: hintFont, .foregroundColor: NSColor.tertiaryLabelColor]
            let hs = h.size(withAttributes: ha)
            h.draw(at: NSPoint(x: row.maxX - 8 - hs.width, y: row.midY - hs.height / 2), withAttributes: ha)
        }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let i = Int((p.y - Self.pad) / Self.rowH)
        if i >= 0, i < items.count { onPick?(i) }
    }
}

// MARK: - Editor behaviour (list continuation, indent, checkboxes, slash menu)

final class Editor: NSObject, NSTextViewDelegate {
    var onChange: (() -> Void)?
    weak var textView: NSTextView?

    // groups: 1 indent, 2 bullet, 3 checkbox, 4 number, 5 delimiter
    private let prefix = rx("^(\\s*)(?:([-*+])( \\[[ xX]\\])?|(\\d+)([.)])) ")
    private let blockMarker = rx("^(?:#{1,6} |[-*+] \\[[ xX]\\] |[-*+] |\\d+[.)] |> )")

    private var slashStart: Int?
    private var trigger: unichar = 47          // "/" for commands, ":" for emoji
    private var menuWindow: NSWindow?
    private let menuView = SlashMenuView()

    private lazy var commands: [SlashCommand] = {
        func stamp(_ d: DateFormatter.Style, _ t: DateFormatter.Style) -> String {
            DateFormatter.localizedString(from: Date(), dateStyle: d, timeStyle: t)
        }
        return [
            SlashCommand(title: "Heading 1", hint: "#", keys: ["h1", "heading", "title"], apply: block("# ")),
            SlashCommand(title: "Heading 2", hint: "##", keys: ["h2", "heading", "subtitle"], apply: block("## ")),
            SlashCommand(title: "Heading 3", hint: "###", keys: ["h3", "heading"], apply: block("### ")),
            SlashCommand(title: "To-do", hint: "[ ]", keys: ["todo", "task", "check", "checkbox"], apply: block("- [ ] ")),
            SlashCommand(title: "Bullet list", hint: "-", keys: ["bullet", "list", "ul"], apply: block("- ")),
            SlashCommand(title: "Numbered list", hint: "1.", keys: ["numbered", "ol", "list"], apply: block("1. ")),
            SlashCommand(title: "Quote", hint: ">", keys: ["quote", "blockquote"], apply: block("> ")),
            SlashCommand(title: "Code block", hint: "```", keys: ["code", "codeblock", "pre"], apply: insert("```\n\n```", back: 4)),
            SlashCommand(title: "Divider", hint: "---", keys: ["divider", "hr", "line", "separator"], apply: insert("---\n")),
            SlashCommand(title: "Bold", hint: "**", keys: ["bold", "b", "strong"], apply: insert("****", back: 2)),
            SlashCommand(title: "Italic", hint: "*", keys: ["italic", "i", "em"], apply: insert("**", back: 1)),
            SlashCommand(title: "Strikethrough", hint: "~~", keys: ["strike", "s"], apply: insert("~~~~", back: 2)),
            SlashCommand(title: "Inline code", hint: "`", keys: ["inline", "code"], apply: insert("``", back: 1)),
            SlashCommand(title: "Link", hint: "[]()", keys: ["link", "url"], apply: insert("[]()", back: 3)),
            SlashCommand(title: "Emoji", hint: ":", keys: ["emoji", "emoticon", "smiley"], apply: { [unowned self] tv, r in
                self.insert("")(tv, r)
                NSApp.orderFrontCharacterPalette(nil) }),
            SlashCommand(title: "Date", hint: "today", keys: ["date", "today"], apply: { [unowned self] tv, r in
                self.insert(stamp(.medium, .none))(tv, r) }),
            SlashCommand(title: "Time", hint: "now", keys: ["time", "now"], apply: { [unowned self] tv, r in
                self.insert(stamp(.none, .short))(tv, r) }),
        ]
    }()

    override init() {
        super.init()
        menuView.onPick = { [weak self] i in
            guard let self, let tv = self.textView else { return }
            self.pick(i, tv)
        }
    }

    func textDidChange(_ n: Notification) {
        onChange?()
        if let tv = n.object as? NSTextView { updateSlash(tv) }
    }

    var onSelectionChange: ((Int) -> Void)?

    func textViewDidChangeSelection(_ n: Notification) {
        if let tv = n.object as? NSTextView { onSelectionChange?(tv.selectedRange().location) }
        guard let start = slashStart, let tv = n.object as? NSTextView else { return }
        let sel = tv.selectedRange()
        let s = tv.string as NSString
        if sel.length > 0 || sel.location <= start || sel.location > s.length ||
            s.substring(with: NSRange(location: start, length: sel.location - start)).contains(where: \.isWhitespace) {
            hideMenu()
        }
    }

    // MARK: slash menu

    private var menuOpen: Bool { slashStart != nil && !menuView.items.isEmpty && (menuWindow?.isVisible ?? false) }

    private func updateSlash(_ tv: NSTextView) {
        let s = tv.string as NSString
        let sel = tv.selectedRange()
        let caret = sel.location
        if let start = slashStart {
            guard start < s.length, s.character(at: start) == trigger, caret > start, sel.length == 0 else { hideMenu(); return }
            let q = s.substring(with: NSRange(location: start + 1, length: caret - start - 1))
            if q.contains(where: \.isWhitespace) || q.count > 32 { hideMenu(); return }
            if trigger == 58, q.hasSuffix(":") {             // ":name:" typed in full -> swap it for the emoji
                let name = String(q.dropLast())
                if let e = Emoji.exact(name) {
                    hideMenu()
                    replace(tv, NSRange(location: start, length: caret - start), with: e.char,
                            caret: start + e.char.utf16.count)
                } else { hideMenu() }
                return
            }
            showMenu(q, tv)
        } else if sel.length == 0, caret > 0, caret <= s.length,
                  s.character(at: caret - 1) == 47 || s.character(at: caret - 1) == 58 {
            let before: unichar = caret >= 2 ? s.character(at: caret - 2) : 32
            if before == 32 || before == 10 || before == 9 {
                slashStart = caret - 1
                trigger = s.character(at: caret - 1)
                showMenu("", tv)
            }
        }
    }

    private func showMenu(_ query: String, _ tv: NSTextView) {
        guard let start = slashStart else { return }
        let q = query.lowercased()
        let found: [SlashCommand]
        if trigger == 58 {                               // emoji: needs at least one letter after ":"
            found = Emoji.search(q).map { e in
                let label = e.name.replacingOccurrences(of: "_", with: " ")
                return SlashCommand(title: e.char + "   " + (label.count > 24 ? String(label.prefix(23)) + "…" : label),
                                    hint: "", keys: [], apply: insert(e.char))
            }
        } else {
            found = q.isEmpty ? commands : commands.filter {
                $0.title.lowercased().contains(q) || $0.keys.contains { $0.hasPrefix(q) }
            }
        }
        menuView.items = Array(found.prefix(10))
        guard !found.isEmpty else { menuWindow?.orderOut(nil); return }   // keep listening, just hide

        let h = SlashMenuView.pad * 2 + SlashMenuView.rowH * CGFloat(menuView.items.count)
        let caretRect = tv.firstRect(forCharacterRange: NSRange(location: start, length: 1), actualRange: nil)
        var origin = NSPoint(x: caretRect.minX - 6, y: caretRect.minY - h - 4)
        if let screen = tv.window?.screen, origin.y < screen.visibleFrame.minY { origin.y = caretRect.maxY + 4 }

        let w: NSWindow
        if let existing = menuWindow { w = existing } else {
            w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.contentView = menuView
            menuWindow = w
        }
        w.setFrame(NSRect(x: origin.x, y: origin.y, width: SlashMenuView.width, height: h), display: true)
        if w.parent == nil { tv.window?.addChildWindow(w, ordered: .above) }
        w.orderFront(nil)
    }

    func hideMenu() {
        slashStart = nil
        menuView.items = []
        if let w = menuWindow { w.parent?.removeChildWindow(w); w.orderOut(nil) }
    }

    private func pick(_ i: Int, _ tv: NSTextView) {
        guard let start = slashStart, i < menuView.items.count else { return }
        let cmd = menuView.items[i]
        let range = NSRange(location: start, length: max(0, tv.selectedRange().location - start))
        hideMenu()
        cmd.apply(tv, range)
    }

    /// Turns the current line into a block (heading, list, quote…), replacing any existing marker.
    private func block(_ marker: String) -> (NSTextView, NSRange) -> Void {
        return { [unowned self] tv, slash in
            let s = tv.string as NSString
            var lr = s.lineRange(for: NSRange(location: slash.location, length: 0))
            if lr.length > 0, s.character(at: lr.upperBound - 1) == 10 { lr.length -= 1 }
            let line = s.substring(with: lr) as NSString
            let slashAt = slash.location - lr.location
            let without = line.replacingCharacters(in: NSRange(location: slashAt, length: slash.length), with: "") as NSString
            let indentLen = (without as String).prefix { $0 == " " || $0 == "\t" }.utf16.count
            var rest = without.substring(from: indentLen) as NSString
            var stripped = 0
            if let m = self.blockMarker.firstMatch(in: rest as String, range: NSRange(location: 0, length: rest.length)) {
                stripped = m.range.length
                rest = rest.substring(from: stripped) as NSString
            }
            let newLine = without.substring(to: indentLen) + marker + (rest as String)
            let caretInRest = max(0, slashAt - indentLen - stripped)
            self.replace(tv, lr, with: newLine,
                         caret: lr.location + indentLen + marker.utf16.count + caretInRest)
        }
    }

    /// Replaces "/query" with text, leaving the caret `back` characters from its end.
    private func insert(_ text: String, back: Int = 0) -> (NSTextView, NSRange) -> Void {
        return { [unowned self] tv, slash in
            self.replace(tv, slash, with: text, caret: slash.location + text.utf16.count - back)
        }
    }

    func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
        if menuOpen {
            let n = menuView.items.count
            switch sel {
            case #selector(NSResponder.moveUp(_:)): menuView.selected = (menuView.selected - 1 + n) % n; return true
            case #selector(NSResponder.moveDown(_:)): menuView.selected = (menuView.selected + 1) % n; return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                pick(menuView.selected, tv); return true
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                hideMenu(); return true
            default: break
            }
        }
        if imageCommand(tv, sel) { return true }
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): return continueList(tv)
        case #selector(NSResponder.deleteBackward(_:)): return deleteMarker(tv)
        case #selector(NSResponder.insertTab(_:)): return indent(tv, by: 1)
        case #selector(NSResponder.insertBacktab(_:)): return indent(tv, by: -1)
        default: return false
        }
    }

    private func currentLine(_ tv: NSTextView) -> (range: NSRange, text: NSString) {
        let s = tv.string as NSString
        var r = s.lineRange(for: NSRange(location: tv.selectedRange().location, length: 0))
        if r.length > 0, s.character(at: r.upperBound - 1) == 10 { r.length -= 1 }
        return (r, s.substring(with: r) as NSString)
    }

    private func replace(_ tv: NSTextView, _ r: NSRange, with str: String, caret: Int? = nil) {
        guard tv.shouldChangeText(in: r, replacementString: str) else { return }
        tv.textStorage?.replaceCharacters(in: r, with: str)
        tv.didChangeText()
        if let c = caret { tv.setSelectedRange(NSRange(location: c, length: 0)) }
    }

    /// Keys on a selected picture, and Delete next to one, treat the picture as a single block.
    private func imageCommand(_ tv: NSTextView, _ sel: Selector) -> Bool {
        let s = tv.string as NSString
        let cur = tv.selectedRange()
        if cur.length == 0 {
            // Delete at the edge of a line next to a picture selects the picture instead of gluing text onto it
            let (lr, line) = currentLine(tv)
            guard line.length > 0 else { return false }       // an empty line just goes away
            if sel == #selector(NSResponder.deleteBackward(_:)), cur.location == lr.location, lr.location > 0,
               let b = NoteImages.block(in: s, at: lr.location - 1) {
                tv.setSelectedRange(b); return true
            }
            if sel == #selector(NSResponder.deleteForward(_:)), cur.location == lr.upperBound, lr.upperBound < s.length,
               let b = NoteImages.block(in: s, at: lr.upperBound + 1) {
                tv.setSelectedRange(b); return true
            }
            return false
        }
        guard let b = NoteImages.block(in: s, at: cur.location), b == cur else { return false }
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            replace(tv, NSRange(location: b.upperBound, length: 0), with: "\n", caret: b.upperBound + 1)
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)):
            var r = b                                          // remove the whole line, not just its text
            if r.upperBound < s.length { r.length += 1 } else if r.location > 0 { r.location -= 1; r.length += 1 }
            replace(tv, r, with: "", caret: r.location)
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveBackward(_:)):
            if b.location > 0 { tv.setSelectedRange(NSRange(location: b.location - 1, length: 0)) }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveForward(_:)):
            if b.upperBound < s.length { tv.setSelectedRange(NSRange(location: b.upperBound + 1, length: 0)) }
            else { replace(tv, NSRange(location: b.upperBound, length: 0), with: "\n", caret: b.upperBound + 1) }
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            break
        default:
            return false
        }
        tv.scrollRangeToVisible(tv.selectedRange())
        return true
    }

    // keep the caret out of the hidden "- [ ] " text behind a checkbox
    private let taskPrefix = rx("^(\\s*)(?:[-*+] \\[[ xX]\\] ?|[-*+] |#{1,6} +|> ?)")
    func textView(_ tv: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                  toCharacterRange new: NSRange) -> NSRange {
        let s = tv.string as NSString
        // a picture is one block: the caret can't sit inside it (it selects it) and a selection takes it whole
        if new.length == 0, let b = NoteImages.block(in: s, at: new.location) { return b }
        if new.length > 0 {
            var r = new
            if let b = NoteImages.block(in: s, at: r.location), r.location > b.location, r.location < b.upperBound {
                r = NSUnionRange(r, b)
            }
            if let b = NoteImages.block(in: s, at: r.upperBound), r.upperBound > b.location, r.upperBound < b.upperBound {
                r = NSUnionRange(r, b)
            }
            return r
        }
        guard new.location <= s.length else { return new }
        let lr = s.lineRange(for: NSRange(location: new.location, length: 0))
        let line = s.substring(with: lr)
        guard let m = taskPrefix.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return new }
        let end = lr.location + m.range.upperBound
        guard new.location < end else { return new }
        if old.length == 0, old.location == end, new.location < old.location, lr.location > 0 {
            return NSRange(location: lr.location - 1, length: 0)   // arrow-left past the box -> previous line
        }
        return NSRange(location: end, length: 0)
    }

    private func deleteMarker(_ tv: NSTextView) -> Bool {
        let sel = tv.selectedRange()
        guard sel.length == 0 else { return false }
        let (lr, line) = currentLine(tv)
        guard let m = taskPrefix.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)),
              sel.location == lr.location + m.range.upperBound else { return false }
        let indent = m.range(at: 1).length
        replace(tv, NSRange(location: lr.location + indent, length: m.range.length - indent), with: "", caret: lr.location + indent)
        return true
    }

    private func continueList(_ tv: NSTextView) -> Bool {
        let sel = tv.selectedRange()
        guard sel.length == 0 else { return false }
        let (lr, line) = currentLine(tv)
        guard let m = prefix.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)),
              sel.location - lr.location >= m.range.length else { return false }

        let rest = line.substring(from: m.range.length).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty { // empty item ends the list
            replace(tv, NSRange(location: lr.location, length: line.length), with: "", caret: lr.location)
            return true
        }
        func g(_ i: Int) -> String? {
            let r = m.range(at: i); return r.location == NSNotFound ? nil : line.substring(with: r)
        }
        var next = g(1) ?? ""
        if let bullet = g(2) {
            next += bullet + (g(3) != nil ? " [ ]" : "") + " "
        } else if let n = Int(g(4) ?? "") {
            next += "\(n + 1)\(g(5) ?? ".") "
        }
        tv.insertText("\n" + next, replacementRange: sel)
        return true
    }

    private func indent(_ tv: NSTextView, by dir: Int) -> Bool {
        let (lr, line) = currentLine(tv)
        guard prefix.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) != nil else { return false }
        let caret = tv.selectedRange().location
        if dir > 0 {
            replace(tv, NSRange(location: lr.location, length: 0), with: "  ", caret: caret + 2)
        } else {
            let n = min(2, (line as String).prefix { $0 == " " }.count)
            if n > 0 { replace(tv, NSRange(location: lr.location, length: n), with: "", caret: max(lr.location, caret - n)) }
        }
        return true
    }

    func toggleCheckbox(_ tv: NSTextView) {
        let (lr, line) = currentLine(tv)
        let full = NSRange(location: 0, length: line.length)
        let caret = tv.selectedRange().location
        if let m = rx("^\\s*[-*+] \\[([ xX])\\]").firstMatch(in: line as String, range: full) {
            let r = m.range(at: 1)
            let on = line.substring(with: r) != " "
            replace(tv, NSRange(location: lr.location + r.location, length: 1), with: on ? " " : "x", caret: caret)
        } else if let m = rx("^\\s*[-*+] ").firstMatch(in: line as String, range: full) {
            replace(tv, NSRange(location: lr.location + m.range.length, length: 0), with: "[ ] ", caret: caret + 4)
        } else {
            let indent = (line as String).prefix { $0 == " " || $0 == "\t" }.utf16.count
            replace(tv, NSRange(location: lr.location + indent, length: 0), with: "- [ ] ", caret: caret + 6)
        }
    }
}

// MARK: - App

// MARK: - One page = one note (NSPageController swaps these as you swipe)

final class NotePage: NSViewController {
    let highlighter = Highlighter()
    private(set) var textView: NoteTextView!
    var url: URL?

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 600))
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none      // hand sideways gestures up to the page controller

        let tv = NoteTextView(usingTextLayoutManager: false)
        tv.frame = NSRect(origin: .zero, size: scroll.contentSize)
        tv.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        tv.textStorage?.delegate = highlighter
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 28, height: 8)
        tv.insertionPointColor = .controlAccentColor
        tv.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        tv.updateDragTypeRegistration()
        highlighter.imageWidth = tv.imageWidth
        tv.onWidthChange = { [weak self] in       // pictures follow the window width
            guard let self, let tv = self.textView, abs(tv.imageWidth - self.highlighter.imageWidth) > 0.5 else { return }
            self.highlighter.imageWidth = tv.imageWidth
            guard tv.string.contains("![") else { return }
            DispatchQueue.main.async { if let ts = tv.textStorage { self.highlighter.restyle(ts) } }
        }
        scroll.documentView = tv
        textView = tv
        view = scroll
    }

    func setSize(_ size: CGFloat) {
        _ = view
        highlighter.size = size
        textView.fontSize = size
        if let ts = textView.textStorage { highlighter.restyle(ts) }
    }

    func load(_ url: URL?, text: String) {
        _ = view
        if self.url == url, textView.string == text { return }
        self.url = url
        highlighter.caret = -1
        textView.string = text
        textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        textView.scrollToBeginningOfDocument(nil)
    }
}

nonisolated(unsafe) var hotKeyHandler: (() -> Void)?

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPageControllerDelegate {
    let store = Store()
    let editor = Editor()
    let defaults = UserDefaults.standard
    let pager = NSPageController()
    let newMarker = NSString(string: "+new")      // last page: swiping onto it makes a new note
    var pages: [NotePage] = []
    var fontSize: CGFloat = 15

    var window: NSWindow!
    var textView: NSTextView!
    var page: NotePage? { pager.selectedViewController as? NotePage }
    var counter: NSTextField!
    var index = 0
    /// The page being edited. Its url and text always travel together, so a save can't land in the wrong file.
    weak var attached: NotePage?
    var currentURL: URL? { attached?.url }
    var pendingSave: DispatchWorkItem?
    var hotKeyRef: EventHotKeyRef?
    var keyboardBusy = false
    var notice: NSVisualEffectView!
    var noticeLabel: NSTextField!
    var noticeHide: DispatchWorkItem?

    func showNotice(_ text: String) {
        noticeLabel.stringValue = text
        noticeLabel.sizeToFit()
        let w = noticeLabel.frame.width + 28, h: CGFloat = 26
        let b = window.contentView!.bounds
        notice.frame = NSRect(x: (b.width - w) / 2, y: 18, width: w, height: h).integral
        noticeLabel.frame.origin = NSPoint(x: 14, y: (h - noticeLabel.frame.height) / 2)
        notice.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; notice.animator().alphaValue = 1 }
        noticeHide?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.4; self.notice.animator().alphaValue = 0 }
        }
        noticeHide = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: item)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let saved = defaults.double(forKey: "fontSize")
        fontSize = saved > 0 ? CGFloat(saved) : 15
        buildMenu()
        buildWindow()
        if store.files.isEmpty { _ = store.create() }
        index = min(max(0, defaults.integer(forKey: "index")), store.files.count - 1)
        reloadPages()
        registerHotKey()
        installKeys()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil); return true
    }

    func applicationWillTerminate(_ n: Notification) { saveNow() }
    func applicationWillResignActive(_ n: Notification) { saveNow() }

    // MARK: window

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .textBackgroundColor
        window.delegate = self
        window.minSize = NSSize(width: 280, height: 200)
        window.acceptsMouseMovedEvents = true
        for b: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(b)?.isHidden = true
        }
        window.center()
        window.setFrameAutosaveName("SimpleNotesMain")
        if defaults.bool(forKey: "floating") { window.level = .floating }

        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content

        let pagerView = NSView(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - 24))
        pagerView.autoresizingMask = [.width, .height]
        content.addSubview(pagerView)
        pager.view = pagerView
        pager.transitionStyle = .horizontalStrip
        pager.delegate = self

        editor.onChange = { [weak self] in self?.scheduleSave() }
        editor.onSelectionChange = { [weak self] loc in
            guard let self, let p = self.page, p.highlighter.caret != loc else { return }
            DispatchQueue.main.async {
                p.highlighter.caret = p.textView.selectedRange().location
                if let ts = p.textView.textStorage { p.highlighter.restyle(ts) }
                p.textView.needsDisplay = true
            }
        }

        counter = NSTextField(labelWithString: "")
        counter.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        counter.textColor = .tertiaryLabelColor
        counter.alignment = .right
        counter.frame = NSRect(x: content.bounds.width - 92, y: 8, width: 80, height: 14)
        counter.autoresizingMask = [.minXMargin, .maxYMargin]
        content.addSubview(counter)

        // small pill at the bottom that says what just happened (e.g. "New note")
        notice = NSVisualEffectView()
        notice.material = .hudWindow
        notice.blendingMode = .withinWindow
        notice.state = .active
        notice.wantsLayer = true
        notice.layer?.cornerRadius = 13
        notice.alphaValue = 0
        noticeLabel = NSTextField(labelWithString: "")
        noticeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        noticeLabel.textColor = .secondaryLabelColor
        notice.addSubview(noticeLabel)
        content.addSubview(notice)

        window.makeKeyAndOrderFront(nil)
    }

    // MARK: page controller

    func pageController(_ pc: NSPageController, identifierFor object: Any) -> NSPageController.ObjectIdentifier { "note" }

    func pageController(_ pc: NSPageController, viewControllerForIdentifier id: NSPageController.ObjectIdentifier) -> NSViewController {
        let p = NotePage()
        p.setSize(fontSize)
        pages.append(p)
        return p
    }

    func pageController(_ pc: NSPageController, prepare vc: NSViewController, with object: Any?) {
        guard let p = vc as? NotePage else { return }
        if let url = object as? URL { p.load(url, text: store.read(url)) } else { p.load(nil, text: "") }
    }

    func pageControllerWillStartLiveTransition(_ pc: NSPageController) {
        saveNow()
        editor.hideMenu()
    }

    func pageControllerDidEndLiveTransition(_ pc: NSPageController) {
        pc.completeTransition()
        landed(on: pc.selectedIndex)
    }

    /// Rebuilds the strip of pages from the files on disk (+ the "new note" page at the end).
    func reloadPages() {
        store.reload()
        if store.files.isEmpty { _ = store.create(); store.reload() }
        index = min(max(0, index), store.files.count - 1)
        pager.arrangedObjects = store.files + [newMarker]
        pager.selectedIndex = index
        attach()
    }

    /// Called after a swipe or a keyboard move finished on `i`.
    func landed(on i: Int) {
        let objects = pager.arrangedObjects
        guard objects.indices.contains(i) else { return }
        let old = currentURL
        var target: URL
        var changed = false
        if let url = objects[i] as? URL {
            target = url
        } else {                                            // swiped onto the "new note" page
            if let old, isEmpty(old), store.files.count > 0 { target = old }
            else { let i = store.create(); target = store.files[i]; changed = true; showNotice("New note") }   // create first, then read the list
        }
        if let old, old != target, isEmpty(old), store.files.count > 1 {   // drop empty notes you leave
            store.remove(old, toTrash: false)
            changed = true
        }
        index = store.files.firstIndex { $0.lastPathComponent == target.lastPathComponent } ?? 0
        if changed || !(objects[i] is URL) { reloadPages() } else { attach() }
    }

    func isEmpty(_ url: URL) -> Bool {
        store.read(url).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Hooks the editor up to the page now on screen.
    func attach() {
        guard let p = page else { return }
        // make sure the page on screen holds the selected note (the controller can hand back a stale one)
        saveNow()
        let objects = pager.arrangedObjects
        if objects.indices.contains(pager.selectedIndex), let url = objects[pager.selectedIndex] as? URL,
           p.url != url {
            p.load(url, text: store.read(url))
        }
        editor.hideMenu()
        let tv = p.textView!
        textView = tv
        tv.delegate = editor
        editor.textView = tv
        attached = p
        tv.undoManager?.removeAllActions()
        window.makeFirstResponder(tv)
        counter.stringValue = "\(index + 1)/\(store.files.count)"
        defaults.set(index, forKey: "index")
        updateTitle()
    }

    func updateTitle() {
        let first = textView.string.split(separator: "\n").first.map(String.init) ?? ""
        let t = first.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
        window.title = t.isEmpty ? "SimpleNotes" : t
    }

    func scheduleSave() {
        pendingSave?.cancel()
        guard let p = attached, let url = p.url else { return }
        let item = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p, p.url == url else { return }
            self.store.write(url, p.textView.string)
            self.updateTitle()
        }
        pendingSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func saveNow() {
        pendingSave?.cancel(); pendingSave = nil
        if let p = attached, let url = p.url { store.write(url, p.textView.string) }
    }

    var currentIsEmpty: Bool { textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: keyboard navigation (same animation as a swipe)

    func go(_ d: Int) {
        let t = pager.selectedIndex + d
        if d > 0 && t == pager.arrangedObjects.count - 1 && currentIsEmpty {
            showNotice("This is the last note — start typing"); return
        }
        guard pager.arrangedObjects.indices.contains(t) else {
            if d < 0 { showNotice("This is the first note") }
            NSSound.beep(); return
        }
        saveNow()
        if keyboardBusy {                                   // rapid presses: jump straight there
            pager.selectedIndex = t
            landed(on: t)
            return
        }
        keyboardBusy = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pager.animator().selectedIndex = t
        }, completionHandler: {
            self.keyboardBusy = false
            self.pager.completeTransition()
            self.landed(on: self.pager.selectedIndex)
        })
    }

    @objc func prevNote(_ s: Any?) { go(-1) }
    @objc func nextNote(_ s: Any?) { go(1) }

    @objc func newNote(_ s: Any?) {
        window.makeKeyAndOrderFront(nil)
        if currentIsEmpty { return }
        saveNow()
        index = store.create()
        reloadPages()
    }

    func windowDidResignKey(_ n: Notification) { editor.hideMenu() }

    func installKeys() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .swipe, .scrollWheel]) { [weak self] e in
            guard let self, e.window === self.window else { return e }
            if e.type == .scrollWheel { return self.swipeTrigger(e) ? nil : e }
            if e.type == .swipe {                            // discrete "swipe between pages" (Magic Mouse)
                guard e.deltaX != 0 else { return e }
                self.go(e.deltaX > 0 ? -1 : 1)
                return nil
            }
            // ⌘← / ⌘→ switch notes (as well as ⌘[ / ⌘])
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            guard mods == .command, e.keyCode == 123 || e.keyCode == 124 else { return e }
            self.go(e.keyCode == 123 ? -1 : 1)
            return nil
        }
    }

    // MARK: swipe = trigger (the gesture starts a fast slide; it doesn't drag the page)

    var gestureDX: CGFloat = 0, gestureDY: CGFloat = 0
    var gestureState = 0        // 0 undecided, 1 fired (rest of gesture ignored), 2 vertical scroll

    /// Returns true when the event is consumed.
    func swipeTrigger(_ e: NSEvent) -> Bool {
        if !e.momentumPhase.isEmpty { return gestureState == 1 }   // inertia after a swipe
        if e.phase.isEmpty { return false }                          // plain mouse wheel
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
            gestureDX = 0; gestureDY = 0; gestureState = 0
        }
        if gestureState == 2 { return false }
        if gestureState == 1 { return true }
        let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1  // follow the fingers
        gestureDX += e.scrollingDeltaX * sign
        gestureDY += e.scrollingDeltaY
        if abs(gestureDX) >= 14, abs(gestureDX) > abs(gestureDY) * 1.3 {
            gestureState = 1
            go(gestureDX < 0 ? 1 : -1)                               // fingers left -> next note
            return true
        }
        if abs(gestureDY) >= 24, abs(gestureDY) > abs(gestureDX) {
            gestureState = 2                                         // a normal vertical scroll
            return false
        }
        // undecided: let mostly-vertical movement scroll the text, hold sideways movement back
        return abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY)
    }

    @objc func deleteNote(_ s: Any?) {
        pendingSave?.cancel(); pendingSave = nil
        guard let url = currentURL else { return }
        store.remove(url, toTrash: !currentIsEmpty)
        attached = nil
        reloadPages()
    }

    @objc func revealNotes(_ s: Any?) {
        saveNow()
        if let url = currentURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc func toggleCheckbox(_ s: Any?) { editor.toggleCheckbox(textView) }

    func setFontSize(_ v: CGFloat) {
        fontSize = min(max(v, 10), 36)
        defaults.set(Double(fontSize), forKey: "fontSize")
        pages.forEach { $0.setSize(fontSize) }
    }
    @objc func bigger(_ s: Any?) { setFontSize(fontSize + 1) }
    @objc func smaller(_ s: Any?) { setFontSize(fontSize - 1) }
    @objc func resetSize(_ s: Any?) { setFontSize(15) }

    @objc func toggleFloat(_ s: Any?) {
        let on = window.level != .floating
        window.level = on ? .floating : .normal
        defaults.set(on, forKey: "floating")
    }

    @objc func closeWindow(_ s: Any?) { saveNow(); window.orderOut(nil) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFloat(_:)) { item.state = window.level == .floating ? .on : .off }
        return true
    }

    // MARK: global hotkey ⌃⌥Space

    func registerHotKey() {
        hotKeyHandler = { [weak self] in
            guard let self else { return }
            if NSApp.isActive && self.window.isKeyWindow {
                self.saveNow(); NSApp.hide(nil)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                self.window.makeKeyAndOrderFront(nil)
                self.window.makeFirstResponder(self.textView)
            }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { hotKeyHandler?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x534E5445), id: 1)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    // MARK: menu

    func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(); let m = NSMenu(title: title)
            items.forEach(m.addItem); holder.submenu = m; main.addItem(holder)
        }
        func item(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        let backspace = String(UnicodeScalar(8))

        sub("SimpleNotes", [
            item("Hide SimpleNotes", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit SimpleNotes", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("File", [
            item("New Note", #selector(newNote(_:)), "n", target: self),
            item("Previous Note", #selector(prevNote(_:)), "[", target: self),
            item("Next Note", #selector(nextNote(_:)), "]", target: self),
            .separator(),
            item("Move Note to Trash", #selector(deleteNote(_:)), backspace, [.command, .shift], target: self),
            item("Show in Finder", #selector(revealNotes(_:)), "o", [.command, .shift], target: self),
            .separator(),
            item("Close", #selector(closeWindow(_:)), "w", target: self),
        ])
        let find = item("Find…", #selector(NSTextView.performFindPanelAction(_:)), "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        sub("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            find,
            .separator(),
            item("Emoji & Symbols", #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.control, .command]),
        ])
        sub("Format", [
            item("Toggle Checkbox", #selector(toggleCheckbox(_:)), "\r", target: self),
            .separator(),
            item("Bigger", #selector(bigger(_:)), "=", target: self),
            item("Smaller", #selector(smaller(_:)), "-", target: self),
            item("Actual Size", #selector(resetSize(_:)), "0", target: self),
        ])
        sub("Window", [
            item("Float on Top", #selector(toggleFloat(_:)), "t", [.command, .shift], target: self),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
