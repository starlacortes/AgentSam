import SwiftUI

/// What goes under Ada's reply text: her info cards, then her choice card, which ends the reply.
struct MessageCardsView: View {
    let message: ConversationMessage
    var choice: ChoiceCardContext?

    var body: some View {
        if !message.cards.isEmpty || message.choice != nil {
            VStack(alignment: .leading, spacing: 12) {
                InfoCardsView(cards: message.cards)
                if let card = message.choice, !card.questions.isEmpty {
                    ChoiceCardView(card: card, context: choice)
                }
            }
            .padding(.top, 4)
        }
    }
}
