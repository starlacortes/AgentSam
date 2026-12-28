import Foundation
@testable import AgentSamiOS

/// Fictional cards in the shape the server sends them, for tests and screenshots.
enum CardSamples {
    static let choiceID = UUID(uuidString: "c0c0c0c0-0000-4000-8000-000000000001")!

    static func message(_ json: [String: Any]) -> ConversationMessage {
        var base: [String: Any] = [
            "id": UUID().uuidString, "role": "assistant", "text": "", "createdAt": "2026-12-27T18:00:00Z", "status": "complete",
        ]
        base.merge(json) { _, new in new }
        let data = try! JSONSerialization.data(withJSONObject: base)
        return try! JSONDecoder.iso8601.decode(ConversationMessage.self, from: data)
    }

    static func points(_ list: [(String, Double)]) -> [[String: Any]] {
        list.map { ["label": $0.0, "number": $0.1] }
    }

    static let stats: [String: Any] = [
        "id": UUID().uuidString, "template": "stats", "title": "December so far",
        "items": [
            ["label": "Revenue", "value": "$4,210", "detail": "+12% vs Nov", "tone": "good"],
            ["label": "Orders", "value": "86", "detail": "+9", "tone": "good"],
            ["label": "Refunds", "value": "3", "detail": "-2", "tone": "good"],
            ["label": "Avg. reply", "value": "2.4 h", "detail": "+0.6 h", "tone": "bad"],
        ],
        "note": "From the shop dashboard, Dec 1–27",
    ]

    static let lineChart: [String: Any] = [
        "id": UUID().uuidString, "template": "chart", "chart": "line", "title": "Weekly visits", "unit": "visits",
        "items": points([("W1", 820), ("W2", 940), ("W3", 910), ("W4", 1120), ("W5", 1260), ("W6", 1190), ("W7", 1410)]),
    ]

    static let barChart: [String: Any] = [
        "id": UUID().uuidString, "template": "chart", "chart": "bar", "title": "Hours by project", "unit": "h",
        "items": points([("Site", 14), ("Ads", 6), ("Email", 9), ("Docs", 4), ("Calls", 7)]),
    ]

    static let comparison: [String: Any] = [
        "id": UUID().uuidString, "template": "comparison", "title": "Laptops under $1,500",
        "columns": ["Air 13", "Zen 14", "Flex 5"],
        "rows": [
            ["label": "Price", "values": ["$1,099", "$1,249", "$899"]],
            ["label": "Battery", "values": ["18 h", "14 h", "11 h"]],
            ["label": "Weight", "values": ["1.2 kg", "1.4 kg", "1.6 kg"]],
            ["label": "Screen", "values": ["13.6\"", "14\" OLED", "14\""]],
        ],
        "highlight": 0,
    ]

    static let ranking: [String: Any] = [
        "id": UUID().uuidString, "template": "ranking", "title": "Top pages this week", "unit": "visits",
        "items": [
            ["label": "/pricing", "number": 1840, "detail": "Most from search"],
            ["label": "/blog/launch", "number": 1210],
            ["label": "/", "number": 960],
            ["label": "/docs/start", "number": 420],
        ],
    ]

    static let steps: [String: Any] = [
        "id": UUID().uuidString, "template": "steps", "title": "Moving the site",
        "items": [
            ["label": "Back up the old site", "state": "done"],
            ["label": "Copy files to the new host", "state": "done", "detail": "2.1 GB"],
            ["label": "Point the domain", "state": "current", "detail": "Waiting for DNS, about an hour"],
            ["label": "Check email still works", "state": "todo"],
        ],
    ]

    static let timeline: [String: Any] = [
        "id": UUID().uuidString, "template": "timeline", "title": "Trip plan",
        "items": [
            ["when": "Fri 3 Jan", "label": "Fly to Lisbon", "detail": "TP 1351, lands 14:20"],
            ["when": "Sat 4 Jan", "label": "Sintra day trip"],
            ["when": "Mon 6 Jan", "label": "Fly home", "detail": "Check out by 11:00"],
        ],
    ]

    static let summary: [String: Any] = [
        "id": UUID().uuidString, "template": "summary", "title": "Your booking",
        "items": [
            ["label": "Hotel", "value": "Casa do Rio"],
            ["label": "Nights", "value": "3"],
            ["label": "Total", "value": "€412", "detail": "Taxes included"],
        ],
    ]

    static let callout: [String: Any] = [
        "id": UUID().uuidString, "template": "callout", "tone": "warning",
        "text": "Your passport expires in March. Some countries need six months left on it.",
    ]

    static func choice(state: String = "pending", answer: [String: Any]? = nil) -> [String: Any] {
        var card: [String: Any] = [
            "id": choiceID.uuidString, "title": "Plan the weekend", "state": state,
            "questions": [
                ["id": "where", "question": "Where should we go?", "multiple": false, "other": true, "options": [
                    ["label": "Lisbon", "detail": "Old town, food, trams"],
                    ["label": "Porto", "detail": "River, wine cellars"],
                    ["label": "Stay home"],
                ]],
                ["id": "area", "question": "Which part of Lisbon?", "multiple": false, "other": false, "options": [
                    ["label": "Alfama"], ["label": "Chiado"], ["label": "Belém"],
                ], "showIf": ["question": "where", "anyOf": ["Lisbon"]]],
                ["id": "plans", "question": "What should I plan?", "multiple": true, "other": false, "options": [
                    ["label": "Dinner"], ["label": "A museum"], ["label": "A walk"], ["label": "Nothing, just rest"],
                ]],
            ],
        ]
        if let answer { card["answer"] = answer }
        return card
    }

    static let answer: [String: Any] = [
        "cardID": choiceID.uuidString, "inWords": false,
        "items": [
            ["questionID": "where", "question": "Where should we go?", "picked": ["Lisbon"]],
            ["questionID": "area", "question": "Which part of Lisbon?", "picked": ["Alfama"]],
            ["questionID": "plans", "question": "What should I plan?", "picked": ["Dinner", "A walk"]],
        ],
    ]
}
