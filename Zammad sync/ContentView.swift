import SwiftUI
import WebKit

struct ContentView: View {
    @State private var appState = AppState()
    @State private var remindersService = RemindersService()
    @State private var showLogin = false
    @State private var loginAttemptID = UUID()
    @State private var isSyncing = false
    @State private var statusMessage = ""

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: appState.isLoggedIn ? "checkmark.circle.fill" : "ticket")
                .font(.system(size: 52))
                .foregroundStyle(appState.isLoggedIn ? Color.green : Color.secondary)

            Text(appState.isLoggedIn ? "Ingelogd bij Zammad" : "Niet ingelogd")
                .font(.headline)

            if appState.isCheckingSession {
                ProgressView("Sessie controleren...")
                    .progressViewStyle(.circular)
            } else if appState.isLoggedIn {
                HStack(spacing: 12) {
                    Button(isSyncing ? "Bezig..." : "Sync naar Reminders") {
                        Task { await performSync() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSyncing)

                    Button("Uitloggen") { appState.logout() }
                        .buttonStyle(.bordered)
                }
            } else {
                Button("Inloggen via Keycloak") {
                    loginAttemptID = UUID()
                    showLogin = true
                }
                .buttonStyle(.borderedProminent)
            }

            if isSyncing { ProgressView().scaleEffect(0.8) }

            if let lastSync = appState.lastSyncDate {
                Text("Laatste sync: \(lastSync.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
        }
        .padding(40)
        .frame(width: 380, height: 300)
        .sheet(isPresented: $showLogin) {
            LoginSheet(
                onCookiesReceived: { cookies in
                    appState.login(cookies: cookies)
                },
                onDismiss: { showLogin = false }
            )
            .id(loginAttemptID)
        }
        .task {
            await remindersService.requestAccess()
            await appState.restoreIfValid()
            await startDailyAutoSync()
        }
    }

    private func performSync() async {
        isSyncing = true
        statusMessage = "Tickets ophalen..."
        do {
            let tickets = try await ZammadService.fetchMyOpenTickets(cookies: appState.cookies)
            let (created, updated, toClose) = try await remindersService.sync(tickets: tickets)

            // Sluit afgevinkte tickets in Zammad
            var closed = 0
            for id in toClose {
                try await ZammadService.closeTicket(id: id, cookies: appState.cookies)
                closed += 1
            }

            appState.recordSync()
            var msg = "Klaar: \(created) nieuw, \(updated) bijgewerkt"
            if closed > 0 { msg += ", \(closed) afgesloten in Zammad" }
            statusMessage = msg
        } catch let error as SyncError {
            switch error {
            case .notAuthenticated, .apiError(401):
                appState.logout()
                statusMessage = "Sessie verlopen — log opnieuw in"
            default:
                statusMessage = "Fout: \(error.localizedDescription)"
            }
        } catch {
            statusMessage = "Fout: \(error.localizedDescription)"
        }
        isSyncing = false
    }

    private func startDailyAutoSync() async {
        // Wacht tot sessie hersteld is
        while appState.isCheckingSession {
            try? await Task.sleep(for: .seconds(1))
        }
        guard appState.isLoggedIn else { return }

        // Direct syncen als nog niet vandaag gedaan
        if appState.needsDailySync && !isSyncing {
            await performSync()
        }

        // Controleer elk uur of een nieuwe dag begonnen is
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3600))
            if appState.isLoggedIn && appState.needsDailySync && !isSyncing {
                await performSync()
            }
        }
    }
}

struct LoginSheet: View {
    let onCookiesReceived: ([HTTPCookie]) -> Void
    let onDismiss: () -> Void
    // Closure die cookies ophaalt uit de WKWebView — gezet zodra makeNSView klaar is
    @State private var captureAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Log in → wacht op Zammad dashboard → klik 'Klaar ✓'")
                    .font(.headline)
                Spacer()
                Button("Klaar ✓") { captureAction?() }
                    .buttonStyle(.borderedProminent)
                Button("Annuleren") { onDismiss() }
                    .buttonStyle(.plain)
                    .padding(.leading, 8)
            }
            .padding()
            Divider()
            LoginWebView(
                onReady: { action in
                    DispatchQueue.main.async { captureAction = action }
                },
                onLoggedIn: { cookies in
                    onCookiesReceived(cookies)
                    onDismiss()
                }
            )
        }
        .frame(width: 720, height: 620)
    }
}

struct LoginWebView: NSViewRepresentable {
    /// Callback die een "capture cookies en sluit" actie doorgeeft zodra de WKWebView klaar is
    let onReady: ((@escaping () -> Void) -> Void)
    let onLoggedIn: ([HTTPCookie]) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.load(URLRequest(url: URL(string: "https://tickets.nsoc.itseqr.net")!))

        // Geef de capture-actie door; slaat WKWebView zwak op om retain cycles te voorkomen
        let callback = onLoggedIn
        onReady { [weak wv] in
            guard let wv else { return }
            wv.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                DispatchQueue.main.async { callback(cookies) }
            }
        }
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {}
}

#Preview {
    ContentView()
}
