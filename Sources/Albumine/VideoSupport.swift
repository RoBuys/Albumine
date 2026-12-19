import AVFoundation
import CoreGraphics
import Foundation
import QuickLookThumbnailing

/// Videos: metadata (date, location) and preview frame, via AVFoundation.
/// Formats macOS cannot read (AVI, WMV…) stay listed, with an icon.
enum VideoSupport {
    /// Synchronous read: called only from background threads.
    static func metadata(of url: URL) -> ExifReader.Quick {
        let asset = AVURLAsset(url: url)
        var quick = ExifReader.Quick()
        quick.date = asset.creationDate?.dateValue
        for item in asset.commonMetadata {
            if item.commonKey == .commonKeyModel, quick.camera == nil { quick.camera = item.stringValue }
            if item.commonKey == .commonKeyLocation, let iso = item.stringValue, let (lat, lon) = parseISO6709(iso) {
                quick.latitude = lat
                quick.longitude = lon
            }
        }
        return quick
    }

    /// Preview frame. AVFoundation first; if it fails (some MP4 files: unusual codec,
    /// edit list, first frame missing), the Quick Look thumbnail Finder itself shows.
    static func frame(of url: URL, maxPixel: Int) -> CGImage? {
        if let image = avFrame(of: url, maxPixel: maxPixel) { return image }
        if let image = quickLookFrame(of: url, maxPixel: maxPixel) { return image }
        Debug.log("vidéo : aucune image extraite de \(url.path)")
        return nil
    }

    private static func avFrame(of url: URL, maxPixel: Int) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        // 1 s avoids the black first frame; short clips or files whose timeline starts late
        // need other times (a time past the end makes the generator fail).
        let duration = asset.duration.seconds
        var times: [Double] = [1.0, 0.0]
        if duration.isFinite, duration > 0 {
            times = [min(1.0, duration / 2), duration * 0.1, 0.0]
        }
        for seconds in times {
            do {
                return try generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil)
            } catch {
                Debug.log("vidéo : image à \(seconds) s impossible pour \(url.lastPathComponent) : \(error)")
            }
        }
        return nil
    }

    /// Quick Look thumbnail (synchronous wait: called only from background threads).
    private static func quickLookFrame(of url: URL, maxPixel: Int) -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: maxPixel, height: maxPixel), scale: 1,
            representationTypes: .thumbnail)
        let done = DispatchSemaphore(value: 0)
        let box = ImageBox()
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
            if let representation { box.image = representation.cgImage }
            if let error { Debug.log("vidéo : Quick Look a échoué pour \(url.lastPathComponent) : \(error)") }
            done.signal()
        }
        // The caller's watchdog also limits the time; this avoids blocking a thread for good.
        guard done.wait(timeout: .now() + 20) == .success else {
            QLThumbnailGenerator.shared.cancel(request)
            return nil
        }
        return box.image
    }

    private final class ImageBox: @unchecked Sendable {
        var image: CGImage?
    }

    /// "+48.8566+002.3522+035.000/" → (48.8566, 2.3522)
    static func parseISO6709(_ text: String) -> (Double, Double)? {
        var numbers: [Double] = []
        var current = ""
        for ch in text {
            if ch == "+" || ch == "-" || ch == "/" {
                if let v = Double(current) { numbers.append(v) }
                current = ch == "/" ? "" : String(ch)
            } else {
                current.append(ch)
            }
        }
        if let v = Double(current) { numbers.append(v) }
        guard numbers.count >= 2, abs(numbers[0]) <= 90, abs(numbers[1]) <= 180,
              abs(numbers[0]) > 0.0001 || abs(numbers[1]) > 0.0001 else { return nil }
        return (numbers[0], numbers[1])
    }

    static func isPlayable(_ url: URL) async -> Bool {
        (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
    }
}
