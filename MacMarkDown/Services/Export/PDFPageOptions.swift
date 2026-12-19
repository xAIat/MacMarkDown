import Foundation

/// Header and footer templates for PDF export and printing.
///
/// Templates support the placeholders `{title}`, `{page}`, `{pages}` and
/// `{date}`. Unknown placeholders are kept verbatim. An empty template
/// suppresses that header or footer.
public struct PDFPageOptions: Sendable, Equatable {
    public var headerTemplate: String
    public var footerTemplate: String

    public init(
        headerTemplate: String = "",
        footerTemplate: String = "{title} — {page}/{pages}"
    ) {
        self.headerTemplate = headerTemplate
        self.footerTemplate = footerTemplate
    }

    /// Whether either header or footer has non-whitespace content.
    public var isEnabled: Bool {
        !headerTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !footerTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Expands `headerTemplate` for one page.
    public func headerText(
        title: String,
        page: Int,
        pageCount: Int,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        PDFPageTemplate.render(
            headerTemplate,
            title: title,
            page: page,
            pageCount: pageCount,
            date: date,
            timeZone: timeZone
        )
    }

    /// Expands `footerTemplate` for one page.
    public func footerText(
        title: String,
        page: Int,
        pageCount: Int,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        PDFPageTemplate.render(
            footerTemplate,
            title: title,
            page: page,
            pageCount: pageCount,
            date: date,
            timeZone: timeZone
        )
    }
}

/// Pure template expansion shared by PDF export and its tests.
public enum PDFPageTemplate {

    public static func render(
        _ template: String,
        title: String,
        page: Int,
        pageCount: Int,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        guard !template.isEmpty else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let dateString = formatter.string(from: date)
        let safePage = max(1, page)
        let safeCount = max(safePage, pageCount)
        return template
            .replacingOccurrences(of: "{title}", with: title)
            .replacingOccurrences(of: "{page}", with: String(safePage))
            .replacingOccurrences(of: "{pages}", with: String(safeCount))
            .replacingOccurrences(of: "{date}", with: dateString)
    }
}
