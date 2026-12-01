import Robin

@main
struct Example: Website {
    let metadata = Metadata(siteName: "Example", title: "Example")

    var apiRoutes: [APIRoute] { [NotesAPI.create] }

    var pages: some Routes {
        HomePage()
        GuidesPage()
        NotesPage()
    }
}
