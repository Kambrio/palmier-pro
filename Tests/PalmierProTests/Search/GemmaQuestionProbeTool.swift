import Foundation
import Testing
@testable import PalmierPro
#if BUNDLED_SPEECH
import MLX
#endif

/// Offline probe tool (PALMIER_GEMMA_QUESTIONS=1): embeds a fixed set of question/answer anchor
/// statements and writes their vectors to /tmp/q-vecs.json for offline scoring against clip vectors.
@Suite("Gemma question probe (opt-in tool)")
struct GemmaQuestionProbeTool {
    static let probes: [String: [String: String]] = [
        "timeOfDay": [
            "day": "Footage shot in bright daylight under the sun",
            "goldenHour": "Footage at sunset with warm golden light",
            "night": "Footage shot at night lit by streetlights and neon signs",
            "dusk": "Footage at dusk in fading twilight",
        ],
        "place": [
            "indoor": "Inside a building or interior space",
            "outdoorCity": "Outdoors in a dense city street among buildings",
            "nature": "Open natural landscape with no buildings",
            "transit": "Inside a moving train, bus, ferry or metro carriage",
        ],
        "subject": [
            "people": "A crowd of many people walking",
            "onePerson": "One single person on camera",
            "noPeople": "An empty scene with no people at all",
            "selfie": "First person view filmed by the walker",
        ],
        "activity": [
            "eating": "Eating food at a restaurant or food stall",
            "paperwork": "Official paperwork, counters, forms and queues at an office",
            "shopping": "Shopping street with shops and market stalls",
            "walking": "Simply walking through the city",
        ],
        "weather": [
            "clear": "Clear dry weather",
            "rain": "Rain with wet streets and umbrellas",
            "fog": "Foggy or hazy view",
        ],
        "content": [
            "skyline": "A wide city skyline view across the harbour",
            "neon": "Bright neon signs and night city lights",
            "screen": "A phone or computer screen close up",
            "document": "Passport, documents and stamps close up",
            "food": "Plates of food and drinks on a table",
        ],
        "composition": [
            "thirds": "Subject placed off-center on the rule-of-thirds line with balanced negative space",
            "centered": "Subject centered symmetrically in the middle of the frame",
            "leadingLines": "Strong leading lines of the street or architecture pulling the eye deep into the frame",
            "symmetry": "Perfectly symmetrical composition with mirrored halves",
            "wideEstablishing": "A wide establishing shot showing the whole scene small in the frame",
            "closeDetail": "A tight close-up detail filling the whole frame",
            "layered": "Layered composition with a dark foreground occluding part of the background",
            "lowAngle": "Camera looking up at the subject from a low angle",
            "highVantage": "High vantage point looking down over the city",
            "overShoulderPOV": "Point-of-view shot with a hand or shoulder entering the frame",
        ],
    ]

    @Test func embedProbes() async throws {
        guard ProcessInfo.processInfo.environment["PALMIER_GEMMA_QUESTIONS"] == "1" else { return }
#if BUNDLED_SPEECH
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for config in ["debug", "release"] {
            let url = repoRoot.appendingPathComponent(".build/\(config)/mlx.metallib")
            if FileManager.default.fileExists(atPath: url.path) { GPU.metallib = url; break }
        }
        let embedder = try await LiveGemmaEmbedderFactory.load { _ in }
        var out: [String: [Float]] = [:]
        for (group, options) in Self.probes {
            for (label, text) in options {
                out["\(group)::\(label)"] = try await embedder.embedText(text, task: .document)
            }
        }
        try JSONEncoder().encode(out).write(to: URL(fileURLWithPath: "/tmp/q-vecs.json"))
        #expect(out.count == 34)
#else
        #expect(Bool(true))
#endif
    }
}
