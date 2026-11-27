import AppKit
import SwiftUI
import NibCore

/// La fenêtre : en-tête, contenu de l'étape en cours, barre d'action en bas.
struct RootView: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(WindowOpener.self) private var opener
    @Environment(Preferences.self) private var preferences
    @State private var showsOnboarding = false

    var body: some View {
        VStack(spacing: 0) {
            Header()
            GeometryReader { proxy in
                ScrollView {
                    StageContent()
                        .frame(maxWidth: 640)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: proxy.size.height, alignment: isCentered ? .center : .top)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            BottomBar()
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Theme.window)
        .containerBackground(Theme.window, for: .window)
        .foregroundStyle(Theme.text)
        .font(TypeScale.body)
        .tint(Theme.accent)
        .animation(Theme.quick, value: flow.stage)
        .onAppear {
            closeIfStartedInBackground()
            if !preferences.onboardingDone { showsOnboarding = true }
        }
        .sheet(isPresented: $showsOnboarding) {
            OnboardingView()
        }
        .sheet(isPresented: Binding(
            get: { opener.showsHistory },
            set: { opener.showsHistory = $0 })
        ) {
            HistoryView()
        }
        .alert("Nib", isPresented: Binding(
            get: { flow.alertMessage != nil },
            set: { if !$0 { flow.alertMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: flow.alertMessage ?? "")
        }
    }

    /// SwiftUI ouvre toujours la fenêtre au lancement : un lancement par un collage depuis le Finder
    /// la referme aussitôt, la copie se suit dans la barre des menus.
    private func closeIfStartedInBackground() {
        guard opener.startsInBackground else { return }
        opener.startsInBackground = false
        NSApp.windows
            .filter { $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            .forEach { $0.close() }
    }

    private var isCentered: Bool {
        [.copying, .finished, .cancelled, .nothingToCopy].contains(flow.stage)
    }
}

/// En-tête : le symbole et le nom au centre de la barre de titre, l'historique à droite.
private struct Header: View {
    @Environment(WindowOpener.self) private var opener

    var body: some View {
        ZStack {
            HStack(spacing: 7) {
                NibMark(size: 15)
                Text(verbatim: "Nib")
                    .font(TypeScale.bodyEmphasis)
                    .foregroundStyle(Theme.secondary)
            }
            HStack {
                Spacer()
                Button {
                    opener.showsHistory = true
                } label: {
                    Label("Historique", systemImage: "clock.arrow.circlepath")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.glass)
                .help("Historique (⌘Y)")
                .padding(.trailing, 14)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
    }
}

/// Contenu propre à chaque étape.
private struct StageContent: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch flow.stage {
            case .choosing:
                ChooseView()
            case .analyzing:
                RouteCard()
                AnalyzingCard()
                VerifyOptionRow()
            case .ready:
                RouteCard()
                ReadyCard()
                VerifyOptionRow()
                ProblemsCard()
            case .decision:
                RouteCard()
                DecisionCard()
                VerifyOptionRow()
                ProblemsCard()
            case .blocked:
                RouteCard()
                BlockedCard()
                VerifyOptionRow()
            case .nothingToCopy:
                NothingToCopyView()
            case .copying:
                ProgressScreen()
            case .finished:
                ResultScreen()
            case .cancelled:
                CancelledScreen()
            }
            OtherCopies()
        }
        .transition(.opacity)
    }
}

/// Copies qui tournent ou attendent leur tour pendant qu'on en prépare une autre dans la fenêtre.
/// Celles qui visent le même disque passent l'une après l'autre ; les autres tournent en même temps.
private struct OtherCopies: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        let entries = flow.otherEntries
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: flow.stage == .copying ? "Autres copies" : "Copies en cours et en attente")
                ForEach(entries) { entry in
                    JobRow(entry: entry, show: flow.isPreparing ? nil : { flow.show(entry) })
                }
            }
            .padding(.top, 8)
        }
    }
}
