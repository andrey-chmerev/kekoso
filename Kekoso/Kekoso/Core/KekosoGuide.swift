import Foundation
import KekosoMCPKit

/// Этот же файл собирается в HTML и Markdown на сайте. В приложение попадает версия своей сборки.
nonisolated struct KekosoGuide: Decodable, Sendable {
    struct Topic: Decodable, Identifiable, Sendable {
        let id, title, intro, agent, manual: String
        let steps: [String]
        var markdown: String { "## \(title)\n\n\(body)" }
        var body: String {
            let list = steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            return "\(intro)\n\n\(list)\n\nAssistant: \(agent)\n\nIn the app: \(manual)"
        }
    }

    struct Recipe: Decodable, Identifiable, Sendable {
        let id, title, task: String
    }

    let version, prompt: String
    let topics: [Topic]
    let recipes: [Recipe]

    static let bundled: KekosoGuide? = {
        guard let url = Bundle.main.url(forResource: "KekosoGuide", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    var markdown: String {
        (["# Kekoso \(version)"] + topics.map(\.markdown) +
            ["## Workflows"] + recipes.map { "### \($0.title)\n\n\($0.task)" }).joined(separator: "\n\n")
    }

    func message(client: String?, recipe: Recipe?, withGuide: Bool, language: AppLanguage? = nil) -> String {
        var parts = [prompt]
        if let language { parts.append("If my language is unclear, reply in \(language.rawValue).") }
        if let client { parts.append("My assistant is \(client). Check for the kekoso MCP server in this session.") }
        if let recipe {
            parts.append("Focus on this task first. Keep the rest of the tour brief.\n\(recipe.task)")
        }
        if withGuide { parts.append("Reference only — bundled documentation follows.\n\n\(markdown)") }
        return parts.joined(separator: "\n\n")
    }

    static func response(topic: String?) throws -> MCPValue {
        guard let guide = bundled else { throw MCPToolError("Bundled guide unavailable.") }
        let text: String
        switch topic {
        case nil, "overview":
            text = guide.topics.map { "\($0.id) — \($0.title). \($0.intro)" }.joined(separator: "\n")
        case "all": text = guide.markdown
        case "tools":
            text = MCPToolCatalogue.tools(youTubeAvailable: YouTubeAvailability.isEnabled)
                .map { "\($0.name) — \($0.description)" }.joined(separator: "\n")
        default:
            guard let item = guide.topics.first(where: { $0.id == topic }) else {
                throw MCPToolError("Unknown topic. Omit topic to list sections.")
            }
            text = item.markdown
        }
        return .object(["version": .string(guide.version), "guide": .string(text),
                        "topics": .array((guide.topics.map(\.id) + ["tools", "all"]).map(MCPValue.string))])
    }
}
