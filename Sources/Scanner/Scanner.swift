import Foundation
import ScannerCore

/// One side of a scanned photo, as JPEG from the scanner.
public struct ScannedSide: Sendable {
    /// 0-based photo number within the scan.
    public let sheet: Int
    /// The scanner's own label. It follows the feed side, not which side has the picture.
    public let isBack: Bool
    public let width: Int
    public let height: Int
    public let jpeg: Data
}

public enum ScannerError: Error, Equatable, CustomStringConvertible {
    case notFound, busy, noPaper, jam, doubleFeed, coverOpen, disconnected, cancelled
    case failed(detail: Int)

    init?(_ status: sc_status, detail: Int32) {
        switch status {
        case SC_OK: return nil
        case SC_NOT_FOUND: self = .notFound
        case SC_BUSY: self = .busy
        case SC_NO_PAPER: self = .noPaper
        case SC_JAM: self = .jam
        case SC_DOUBLE_FEED: self = .doubleFeed
        case SC_COVER_OPEN: self = .coverOpen
        case SC_DISCONNECTED: self = .disconnected
        case SC_CANCELLED: self = .cancelled
        default: self = .failed(detail: Int(detail))
        }
    }

    public var description: String {
        switch self {
        case .notFound: String(cString: sc_status_text(SC_NOT_FOUND))
        case .busy: String(cString: sc_status_text(SC_BUSY))
        case .noPaper: String(cString: sc_status_text(SC_NO_PAPER))
        case .jam: String(cString: sc_status_text(SC_JAM))
        case .doubleFeed: String(cString: sc_status_text(SC_DOUBLE_FEED))
        case .coverOpen: String(cString: sc_status_text(SC_COVER_OPEN))
        case .disconnected: String(cString: sc_status_text(SC_DISCONNECTED))
        case .cancelled: String(cString: sc_status_text(SC_CANCELLED))
        case .failed(let d): String(cString: sc_status_text(SC_FAILED)) + " (Epson error \(d))"
        }
    }
}

/// The Epson FastFoto FF-680W on USB. 600 dpi, 24-bit colour, gamma 1.8,
/// and auto crop are fixed; see ScannerCore.h.
public final class FastFotoScanner: @unchecked Sendable {
    private let handle: OpaquePointer

    /// Opens the scanner. Throws `.notFound` or `.busy` if it can't.
    public init() throws {
        guard let res = Bundle.module.resourceURL else { throw ScannerError.failed(detail: -1) }
        sc_set_resource_path(res.path)
        var h: OpaquePointer?
        let status = sc_open(&h)
        if let err = ScannerError(status, detail: 0) { throw err }
        handle = h!
    }

    deinit { sc_close(handle) }

    /// True if a photo is in the feeder, false if empty, nil if the scanner didn't say.
    public var paperLoaded: Bool? {
        switch sc_paper_loaded(handle) {
        case 1: true
        case 0: false
        default: nil
        }
    }

    /// Scans everything in the feeder. Blocks until done.
    /// `onSide` is called on a background thread for each side as it arrives.
    /// `onStart` is called with the photo's number as the scanner starts pulling it in, `onSide` as each side arrives.
    public func scan(jpegQuality: Int = 100, duplex: Bool = true, skewCorrection: Bool = true, highSpeed: Bool = false,
                     onStart: @escaping (Int) -> Void = { _ in }, onSide: @escaping (ScannedSide) -> Void) throws {
        final class Box {
            let start: (Int) -> Void, side: (ScannedSide) -> Void
            init(_ start: @escaping (Int) -> Void, _ side: @escaping (ScannedSide) -> Void) { self.start = start; self.side = side }
        }
        let box = Box(onStart, onSide)
        var settings = sc_settings(jpeg_quality: Int32(jpegQuality), duplex: duplex ? 1 : 0, skew_correction: skewCorrection ? 1 : 0,
                                   high_speed: highSpeed ? 1 : 0)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }
        let status = sc_scan(handle, &settings, { ctx, img in
            guard let ctx, let img = img?.pointee else { return }
            let box = Unmanaged<Box>.fromOpaque(ctx).takeUnretainedValue()
            guard let jpeg = img.jpeg, img.length > 0 else { return box.start(Int(img.sheet)) }
            let side = ScannedSide(sheet: Int(img.sheet), isBack: img.is_back != 0,
                                   width: Int(img.width), height: Int(img.height),
                                   jpeg: Data(bytes: jpeg, count: img.length))
            box.side(side)
        }, ctx)
        if let err = ScannerError(status, detail: sc_last_detail(handle)) { throw err }
    }

    /// Stops a running scan from another thread; `scan` then throws `.cancelled`.
    public func cancel() { sc_cancel(handle) }

    /// The scanner's own check of its glass after a scan: true when it saw dirt, nil when it can't tell.
    public var glassIsDirty: Bool? {
        switch sc_glass_dirty(handle) { case 1: true; case 0: false; default: nil }
    }

    /// 0 off, 1 low, 2 normal; nil if unknown. With "off" the scanner never reports dirt.
    public var glassDirtSensitivity: Int? {
        let v = sc_glass_dirt_sensitivity(handle)
        return v < 0 ? nil : Int(v)
    }
}
