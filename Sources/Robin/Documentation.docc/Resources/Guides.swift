import Robin

struct GuideFields: FrontMatter {
    let title: String
    let summary: String
    let slug: String
}

typealias Guide = MarkdownDocument<GuideFields>

enum Guides {
    static let collection = MarkdownCollection<GuideFields>(
        "Content/Guides", id: \.slug, bundle: .module
    )
    static var documents: [Guide] { collection.documents }
}
