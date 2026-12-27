import CoreGraphics
import Foundation

/// A `WorkoutFilePreview` as one HTML page for Quick Look.
///
/// HTML keeps the name and the numbers as text, so VoiceOver reads them and
/// the system's light and dark colours apply without a second picture. The
/// route is a Core Graphics picture that the page shows by its `cid:` name.
/// The page loads nothing else: its policy allows only that picture and its
/// own styles, and every text from the file is escaped.
public struct WorkoutFilePreviewPage: Sendable, Equatable {
    /// The page, UTF-8 text.
    public let html: String
    /// The route picture as PNG data; `nil` when the preview has no route.
    public let routePNG: Data?

    /// The name by which the page refers to the route picture.
    public static let routeImageName = "route.png"
    /// The size Quick Look opens the preview at, in points.
    public static let contentSize = CGSize(width: 800, height: 600)

    public init(_ preview: WorkoutFilePreview, locale: Locale? = nil) {
        routePNG = preview.route?.pngData()
        var body = "<h1>\(Self.escaped(preview.title))</h1>\n"
        if let subtitle = preview.subtitle {
            body += "<p class=\"date\">\(Self.escaped(subtitle))</p>\n"
        }
        if !preview.facts.isEmpty {
            let facts = preview.facts
                .map { "<div><dt>\(Self.escaped($0.label))</dt><dd>\(Self.escaped($0.value))</dd></div>" }
                .joined()
            body += "<dl>\(facts)</dl>\n"
        }
        if let message = preview.message {
            body += "<p class=\"message\">\(Self.escaped(message))</p>\n"
        }
        if routePNG != nil {
            let label = Self.escaped(coreLocalized("Route of this run", locale: locale))
            body += "<div class=\"route\"><img src=\"cid:\(Self.routeImageName)\" alt=\"\(label)\"></div>\n"
        }
        let language = Self.escaped((locale ?? .current).language.maximalIdentifier)
        html = """
            <!DOCTYPE html>
            <html lang="\(language)">
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" \
            content="default-src 'none'; img-src cid:; style-src 'unsafe-inline'">
            <meta name="color-scheme" content="light dark">
            <style>
            \(Self.style)
            </style>
            </head>
            <body>
            \(body)</body>
            </html>

            """
    }

    /// `text` with the five characters that HTML reads as markup replaced.
    ///
    /// It goes by scalar, as an HTML parser does: "<" and a combining mark
    /// after it are one `Character`, which is not equal to "<".
    static func escaped(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static let style = """
        :root { color-scheme: light dark; }
        html, body { height: 100%; }
        body {
          margin: 0; padding: 28px 32px; box-sizing: border-box;
          display: flex; flex-direction: column;
          font-family: -apple-system, system-ui, sans-serif;
          background: Canvas; color: CanvasText;
        }
        h1 { margin: 0; font-size: 26px; font-weight: 700; overflow-wrap: anywhere; }
        .date { margin: 4px 0 0; font-size: 15px; opacity: 0.7; }
        dl { display: flex; flex-wrap: wrap; gap: 8px 44px; margin: 22px 0 0; }
        dt { font-size: 13px; opacity: 0.7; }
        dd { margin: 2px 0 0; font-size: 26px; font-weight: 600; font-variant-numeric: tabular-nums; }
        .message { margin: 18px 0 0; max-width: 34em; font-size: 17px; line-height: 1.4; }
        .route {
          flex: 1; min-height: 0; margin-top: 22px; padding: 12px;
          border-radius: 12px; background: rgba(127, 127, 127, 0.14);
        }
        .route img { display: block; width: 100%; height: 100%; object-fit: contain; }
        """
}
