import Robin

struct GuidesPage: Page {
    static let path = "/guides"

    var body: some Component {
        Main {
            Heading("Guides")
            for guide in Guides.documents {
                Article {
                    Heading(guide.fields.title, level: 2)
                    Paragraph(guide.fields.summary)
                    Markdown(guide.content)
                }
            }
        }
    }
}
