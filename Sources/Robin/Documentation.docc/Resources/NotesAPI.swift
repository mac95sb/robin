import Robin

struct CreateNote: Codable, Sendable {
    let text: String
}

struct NoteResponse: Codable, Sendable {
    let text: String
}

enum NotesAPI {
    static let create = APIRoute(.post, path: "/api/notes") { (input: CreateNote, _: Request) in
        NoteResponse(text: input.text)
    }
}
