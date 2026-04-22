import Foundation

@Observable
class AppState {
    var isLoggedIn = false
    var isCheckingSession = false
    var cookies: [HTTPCookie] = []

    func login(cookies: [HTTPCookie]) {
        self.cookies = cookies
        self.isLoggedIn = true
        KeychainService.save(cookies)
    }

    func logout() {
        isLoggedIn = false
        cookies = []
        KeychainService.delete()
    }

    func restoreIfValid() async {
        let stored = KeychainService.load()
        guard !stored.isEmpty else { return }
        isCheckingSession = true
        let valid = await ZammadService.validateSession(cookies: stored)
        if valid {
            cookies = stored
            isLoggedIn = true
        } else {
            KeychainService.delete()
        }
        isCheckingSession = false
    }
}
