import Foundation

/// Shortens old tool results inside one long reply, so a reply with many tool rounds doesn't carry
/// every 32,000-character result to the end.
///
/// Trimming changes earlier messages, which loses the provider's prompt cache from that point on.
/// So it happens in blocks: the newest `keepRounds` rounds always stay in full, and older rounds are
/// shortened `block` rounds at a time. Between two trims the messages stay byte for byte the same,
/// and the cache holds.
public enum ToolResultTrim {
    /// The newest rounds whose results always stay in full.
    public static let keepRounds = 4
    /// Older rounds are trimmed this many at a time.
    public static let block = 4
    /// A trimmed result keeps this many characters from its start.
    public static let keptCharacters = 1_500
    /// Results this long or shorter are never trimmed (a trimmed result is shorter than this, so
    /// trimming twice changes nothing).
    public static let trimAbove = 2_500

    /// How many of the oldest rounds are trimmed once `completed` rounds have run: 0 until
    /// `keepRounds + block` rounds have run, then growing `block` at a time.
    public static func trimmedRounds(completed: Int, keep: Int = keepRounds, block: Int = block) -> Int {
        let old = completed - keep
        guard old >= block, block > 0 else { return 0 }
        return (old / block) * block
    }

    /// One trimmed result: its start, then a note on what was cut and how to get it back.
    public static func trimmed(_ content: String, limit: Int = trimAbove, keep: Int = keptCharacters) -> String {
        guard content.count > limit else { return content }
        let cut = content.count - keep
        return String(content.prefix(keep)) + "\n\n[Older tool result shortened to save room: \(cut) more characters not shown. Run the tool again if you need the rest.]"
    }

    /// Trims the tool results of the oldest rounds. `rounds` holds, per completed round, the indices
    /// of its tool messages in `messages`, oldest round first.
    public static func apply(to messages: inout [APIMessage], rounds: [[Int]], keep: Int = keepRounds, block: Int = block) {
        let count = trimmedRounds(completed: rounds.count, keep: keep, block: block)
        for round in rounds.prefix(count) {
            for index in round where messages.indices.contains(index) && messages[index].role == "tool" {
                if let content = messages[index].content {
                    messages[index].content = trimmed(content)
                }
            }
        }
    }
}
