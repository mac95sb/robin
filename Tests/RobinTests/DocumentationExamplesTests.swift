import Testing
@testable import Robin

private struct DocumentationStateLayout<Content: Component>: Component {
    @State(storage: .local("site.darkAppearance")) private var darkAppearance = false
    @State private var isExpanded = false
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some Component {
        Stack {
            Toggle("Dark appearance", isOn: $darkAppearance, controlsColorScheme: true)
            Toggle("Hide details", isOn: $isExpanded)
            content.hidden(when: $isExpanded)
        }
    }
}

@Suite("Documentation examples")
struct DocumentationExamplesTests {
    @Test func stateAndBindingExampleRendersItsDefaultState() {
        let html = DocumentationStateLayout { Paragraph("Example content") }.render()

        #expect(html.contains("Dark appearance"))
        #expect(html.contains("Hide details"))
        #expect(html.contains("data-robin-persist=\"site.darkAppearance\""))
        #expect(html.contains("data-robin-color-scheme"))
        #expect(html.contains("data-robin-hide-when"))
        #expect(html.contains("Example content"))
        #expect(html.contains("data-robin-toggle"))
        #expect(RobinAssets.runtimeScript.contains("node.classList.toggle(node.dataset.robinActiveClass,value)"))
        #expect(RobinAssets.runtimeScript.contains("dialog.showModal()"))
    }
}
