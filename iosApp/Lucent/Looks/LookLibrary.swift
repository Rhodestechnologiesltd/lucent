import CoreImage
import Foundation
import Observation
import Shared

/// A look ready for Core Image: the `.cube` table converted to RGBA floats.
struct LookCube: @unchecked Sendable, Equatable {
    let id: String
    let name: String
    let dimension: Int
    let data: Data

    static func == (lhs: LookCube, rhs: LookCube) -> Bool { lhs.id == rhs.id }
}

/// Reads `.cube` files with the shared Kotlin parser, so a LUT that loads here loads the same
/// way on Android.
enum LookLoader {
    static func load(url: URL, id: String) throws -> LookCube {
        // Most .cube files are UTF-8; some older ones are Latin-1.
        let text: String
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            text = utf8
        } else {
            text = try String(contentsOf: url, encoding: .isoLatin1)
        }
        let lut = try CubeParser.shared.parse(text: text)
        let dimension = Int(lut.size)
        let entries = dimension * dimension * dimension
        let values = lut.data
        var rgba = [Float](repeating: 1, count: entries * 4)
        for index in 0..<entries {
            rgba[index * 4] = values.get(index: Int32(index * 3))
            rgba[index * 4 + 1] = values.get(index: Int32(index * 3 + 1))
            rgba[index * 4 + 2] = values.get(index: Int32(index * 3 + 2))
        }
        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        let fileName = url.deletingPathExtension().lastPathComponent
        let title = lut.title?.trimmingCharacters(in: .whitespaces)
        let name = (title?.isEmpty == false ? title : nil) ?? fileName
        return LookCube(id: id, name: name, dimension: dimension, data: data)
    }
}

/// Applies a look to a finished photo, for the optional "save a copy with this look".
/// The original photo is never changed: this makes a new image.
enum LookRenderer {
    static func bake(_ photo: Data, with cube: LookCube) -> Data? {
        guard let image = CIImage(data: photo, options: [.applyOrientationProperty: true]),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let displayP3 = CGColorSpace(name: CGColorSpace.displayP3),
              let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        filter.setValue(cube.dimension, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        filter.setValue(sRGB, forKey: "inputColorSpace")
        filter.setValue(image, forKey: kCIInputImageKey)
        guard let output = filter.outputImage else { return nil }
        return CIContext().heifRepresentation(of: output, format: .RGBA8, colorSpace: displayP3, options: [:])
    }
}

/// The user's imported looks, stored inside the app (Application Support/Looks).
@MainActor
@Observable
final class LookLibrary {

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String      // file name, e.g. "Kodak 2383.cube"
        let name: String
        let url: URL
    }

    private enum Keys {
        static let selected = "lucent.look.selected"
        static let bake = "lucent.look.bakeCopy"
    }

    private(set) var entries: [Entry] = []
    private(set) var selectedID: String?
    /// Also save a separate copy with the look applied. Off unless the user turns it on.
    var saveBakedCopy: Bool {
        didSet { UserDefaults.standard.set(saveBakedCopy, forKey: Keys.bake) }
    }

    @ObservationIgnored private let folder: URL

    init() {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        folder = support.appendingPathComponent("Looks", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        saveBakedCopy = UserDefaults.standard.bool(forKey: Keys.bake)
        selectedID = UserDefaults.standard.string(forKey: Keys.selected)
        reload()
        if let selectedID, !entries.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    var selected: Entry? { entries.first { $0.id == selectedID } }

    func select(_ id: String?) {
        selectedID = id
        UserDefaults.standard.set(id, forKey: Keys.selected)
    }

    /// Copies a `.cube` file into the app after checking that it parses. Returns the new entry.
    func importCube(from source: URL) async throws -> Entry {
        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

        let contents = try Data(contentsOf: source)
        let base = source.deletingPathExtension().lastPathComponent
        var destination = folder.appendingPathComponent(base).appendingPathExtension("cube")
        var counter = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent("\(base) \(counter)").appendingPathExtension("cube")
            counter += 1
        }
        try contents.write(to: destination, options: .atomic)

        let target = destination
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try LookLoader.load(url: target, id: target.lastPathComponent)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        reload()
        return entries.first { $0.id == target.lastPathComponent }
            ?? Entry(id: target.lastPathComponent, name: base, url: target)
    }

    func delete(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.url)
        if selectedID == entry.id { select(nil) }
        reload()
    }

    private func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        entries = files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { Entry(id: $0.lastPathComponent, name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
