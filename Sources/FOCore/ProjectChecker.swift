import Foundation

public enum ProjectCheck: Sendable, Equatable {
    case ok
    case empty
    case corrupt(String)
}

/// Integrity check for Premiere `.prproj` files: full gzip inflate with CRC-32 + length check,
/// then an XML well-formedness parse.
public enum ProjectChecker {
    public static func check(url: URL) -> ProjectCheck {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .corrupt("تعذّرت القراءة") }
        if data.isEmpty { return .empty }
        return checkGzip(data)
    }

    static func checkGzip(_ d: Data) -> ProjectCheck {
        do {
            let xml = try Gzip.decompress(d)
            if xml.isEmpty { return .empty }
            let p = XMLParser(data: xml)
            return p.parse() ? .ok : .corrupt("XML غير سليم")
        } catch let e as GzipError {
            return .corrupt(e.errorDescription ?? "تالف")
        } catch { return .corrupt(error.localizedDescription) }
    }
}
