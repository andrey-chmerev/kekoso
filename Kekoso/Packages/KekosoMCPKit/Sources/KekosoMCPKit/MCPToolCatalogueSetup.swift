import Foundation

extension MCPToolCatalogue {
    public static let setupTools: [MCPTool] = {
        guard let save = profileTools.first(where: { $0.name == "profile_save" }),
              let configure = profileTools.first(where: { $0.name == "profiles_configure" }) else {
            preconditionFailure("Отсутствуют схемы профилей")
        }
        let settings = MCPSchema.object(properties: [
            "window": stringEnum(["classic", "mini", "promo", "none"], description: "Dictation overlay."),
            "sounds": stringEnum(["simple", "classic", "off"], description: "Dictation sounds."),
            "volume": MCPSchema(.object(["type": "number", "minimum": .int(0), "maximum": .int(1)])),
            "separate_speakers": .primitive("boolean", description: "Calls and files. First use may download a model.")
        ])
        let confirmed = MCPSchema.primitive("boolean", description: "True only after explicit user approval.")
        func tool(_ name: String, _ detail: String, _ fields: [String: MCPSchema] = [:],
                  required: [String] = [], writes: Bool = false) -> MCPTool {
            MCPTool(name: name, description: detail, inputSchema: .object(properties: fields, required: required),
                    annotations: .init(readOnlyHint: !writes, destructiveHint: false,
                                       idempotentHint: !writes && name != "setup_preview", openWorldHint: false),
                    requiresUserInteraction: writes)
        }
        return [
            tool("kekoso_guide", "Read the bundled English guide. Omit topic for an overview. No private data.",
                 ["topic": .primitive("string", description: "Topic ID from the overview, tools, or all.")]),
            tool("capabilities_get", "List this build’s tools and permission flags. No private content."),
            tool("settings_get", "Read overlay, sound and speaker separation settings. Requires setup access."),
            tool("setup_diagnose",
                 "Check local speech readiness without recording or contacting providers. Requires setup access."),
            tool("settings_update",
                 "Patch only the listed preferences after approval. Requires setup access. Returns rollback_id.",
                 ["settings": settings, "confirmed": confirmed], required: ["settings", "confirmed"], writes: true),
            tool("setup_preview", """
                 Validate a proposed setup in memory. Requires setup access and, for profiles, profile access.
                 profiles are profile_save patches, applied in order. selection runs last. Show the user the changes,
                 including where text goes. A plan expires after 10 minutes or on edits. No changes until setup_apply.
                 """, [
                    "settings": settings,
                    "profiles": arraySchema(of: save.inputSchema),
                    "selection": configure.inputSchema
                 ]),
            tool("setup_apply",
                 "Apply an approved preview once. Returns rollback_id. Verify with settings_get and profiles_list.",
                 ["plan_id": .primitive("string"), "confirmed": confirmed],
                 required: ["plan_id", "confirmed"], writes: true),
            tool("setup_rollback", "Undo the last approved setup for this client during this app session if unchanged.",
                 ["rollback_id": .primitive("string"), "confirmed": confirmed],
                 required: ["rollback_id", "confirmed"], writes: true)
        ]
    }()
}
