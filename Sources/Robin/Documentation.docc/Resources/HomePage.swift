import Robin

struct HomePage: Page {
    static let path = "/"

    var body: some Component {
        Main {
            Heading("Hello, Robin")
        }
    }
}
