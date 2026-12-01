import Robin

struct NotesPage: Page {
    static let path = "/notes"

    var body: some Component {
        Main {
            Heading("Write a note")
            Paragraph("POST a JSON note to /api/notes using the typed API example.")
        }
    }
}
