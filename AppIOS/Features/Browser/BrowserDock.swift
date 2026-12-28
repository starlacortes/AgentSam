import SwiftUI

extension View {
    /// Adds Ada's browser to a chat: a toolbar button, the strip at the top while she browses, and the
    /// sheet that rises by itself when she starts. Does nothing for people without a browser.
    func adaBrowser(client: any AdaAPIClientProtocol, conversationID: UUID, conversation: Conversation?) -> some View {
        modifier(BrowserDock(client: client, conversationID: conversationID, conversation: conversation))
    }
}

struct BrowserDock: ViewModifier {
    /// Half height: the chat stays in view, and usable, above the browser.
    static let halfDetent = PresentationDetent.fraction(0.58)

    @Environment(\.scenePhase) private var scenePhase
    @State private var model: BrowserModel?
    @State private var detent: PresentationDetent = BrowserDock.halfDetent
    let conversation: Conversation?

    init(client: any AdaAPIClientProtocol, conversationID: UUID, conversation: Conversation?) {
        self.conversation = conversation
        if let api = client as? any AdaBrowserAPI {
            _model = State(initialValue: BrowserModel(conversationID: conversationID, api: api, actionsAPI: client as? any AdaActionsAPI))
        }
    }

    /// For screenshots and tests: a model already set up.
    init(model: BrowserModel, conversation: Conversation?) {
        self.conversation = conversation
        _model = State(initialValue: model)
    }

    func body(content: Content) -> some View {
        if let model {
            docked(content, model: model)
        } else {
            content
        }
    }

    private func docked(_ content: Content, model: BrowserModel) -> some View {
        @Bindable var model = model
        return content
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.showsMiniStrip {
                    BrowserMiniStrip(glance: model.glance) {
                        detent = BrowserDock.halfDetent
                        model.present(byPerson: true)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.25), value: model.showsMiniStrip)
            .toolbar {
                if model.available {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            if model.isPresented {
                                model.close()
                            } else {
                                detent = BrowserDock.halfDetent
                                model.present(byPerson: true)
                            }
                        } label: {
                            Image(systemName: "macwindow")
                                .overlay(alignment: .topTrailing) {
                                    if model.activity.replyID != nil || model.approvalWaiting {
                                        Circle()
                                            .fill(model.approvalWaiting ? AdaTheme.gold2 : AdaTheme.accent)
                                            .frame(width: 8, height: 8)
                                            .offset(x: 3, y: -2)
                                    }
                                }
                                .accessibilityLabel(model.isPresented ? browserText("Hide Ada’s browser") : browserText("Show Ada’s browser"))
                                .accessibilityValue(model.activity.replyID != nil ? browserText("Ada is browsing") : "")
                        }
                        .accessibilityIdentifier("chat.browser")
                    }
                }
            }
            .sheet(isPresented: $model.isPresented, onDismiss: { model.sheetDismissed() }) {
                BrowserSheet(model: model, detent: $detent)
                    .presentationDetents([BrowserDock.halfDetent, .large], selection: $detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: BrowserDock.halfDetent))
                    .presentationBackground(AdaTheme.background)
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.scrolls)
                    .presentationCornerRadius(24)
                    .preferredColorScheme(.dark)
            }
            .task { await model.start() }
            .onAppear { model.update(conversation: conversation) }
            .onChange(of: conversation) { _, next in model.update(conversation: next) }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: Task { await model.start() }
                default: model.stop()
                }
            }
            .onDisappear { model.stop() }
    }
}
