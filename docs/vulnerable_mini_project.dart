// Atelier 04 — EXEMPLES VOLONTAIREMENT VULNÉRABLES.
// Ce fichier est pédagogique et n'est PAS importé par l'application NetControl.
// Ne pas copier ces méthodes dans une application réelle.

// TRACE 1 — le jeton est conservé dans un stockage de préférences classique.
class VulnerableTokenStore {
  Future<void> saveToken(dynamic sharedPreferences, String token) async {
    await sharedPreferences.setString('access_token', token);
  }
}

// TRACE 2 — le mot de passe est écrit dans les journaux.
class VulnerableLoginLogger {
  void logPassword(String password) {
    // Faille intentionnelle : ne jamais journaliser un secret.
    // ignore: avoid_print
    print('Password: $password');
  }
}

// TRACE 3 — le JWT expiré arrête le flux sans renouvellement contrôlé.
class VulnerableApiFlow {
  void handleStatusCode(int statusCode) {
    if (statusCode == 401) {
      throw Exception('Session expirée');
    }
  }
}
