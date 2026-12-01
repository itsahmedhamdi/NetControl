/// Lightweight, rule-based source analyzer for Atelier 04.
///
/// It scans pasted Dart source for the three patterns covered by the workshop.
/// This is not a Dart AST analyzer, SAST engine, or proof that code is secure.
/// Findings are heuristic and must be reviewed by a developer.
enum SecurityFindingStatus { detected, possible, controlsObserved, notObserved }

class SecurityFinding {
  final String id;
  final String title;
  final String severity;
  final SecurityFindingStatus status;
  final int? line;
  final String evidence;
  final String risk;
  final String recommendation;
  final String confidence;

  const SecurityFinding({
    required this.id,
    required this.title,
    required this.severity,
    required this.status,
    required this.line,
    required this.evidence,
    required this.risk,
    required this.recommendation,
    required this.confidence,
  });

  bool get isActionable =>
      status == SecurityFindingStatus.detected ||
      status == SecurityFindingStatus.possible;

  String get statusLabel {
    switch (status) {
      case SecurityFindingStatus.detected:
        return 'Détecté';
      case SecurityFindingStatus.possible:
        return 'À vérifier';
      case SecurityFindingStatus.controlsObserved:
        return 'Contrôles repérés';
      case SecurityFindingStatus.notObserved:
        return 'Non observé';
    }
  }
}

class SecurityAnalysisReport {
  final int scannedLines;
  final List<SecurityFinding> findings;
  final DateTime analyzedAt;

  const SecurityAnalysisReport({
    required this.scannedLines,
    required this.findings,
    required this.analyzedAt,
  });

  int get detectedCount => findings
      .where((finding) => finding.status == SecurityFindingStatus.detected)
      .length;

  int get possibleCount => findings
      .where((finding) => finding.status == SecurityFindingStatus.possible)
      .length;

  int get controlCount => findings
      .where(
        (finding) => finding.status == SecurityFindingStatus.controlsObserved,
      )
      .length;
}

class CodeSecurityAnalyzer {
  static final RegExp _tokenKey = RegExp(
    r'(token|jwt|secret|auth|credential|api[_-]?key)',
    caseSensitive: false,
  );

  static final RegExp _secureValueName = RegExp(
    r'\b(password|passwd|pwd|accessToken|refreshToken|token|secret|apiKey|authorization)\b',
    caseSensitive: false,
  );

  static SecurityAnalysisReport analyze(String source) {
    final findings = <SecurityFinding>[
      _analyzeTokenStorage(source),
      _analyzeSensitiveLogs(source),
      _analyzeJwtRefresh(source),
    ];

    return SecurityAnalysisReport(
      scannedLines: source.isEmpty ? 0 : '\n'.allMatches(source).length + 1,
      findings: findings,
      analyzedAt: DateTime.now(),
    );
  }

  static SecurityFinding _analyzeTokenStorage(String source) {
    // Match preference setter calls whose key contains a sensitive concept.
    // The variable can be named prefs, preferences, sharedPreferences, etc.
    final setterPattern = RegExp(
      r'''\b([A-Za-z_]\w*)\s*\.\s*set(?:String|Bool|Int|Double|StringList)\s*\(\s*['"]([^'"]+)['"]''',
      caseSensitive: false,
    );
    final hasPreferencesContext = RegExp(
      r'\bSharedPreferences\b|sharedPreferences|getInstance\s*\(',
      caseSensitive: false,
    ).hasMatch(source);

    for (final match in setterPattern.allMatches(source)) {
      final receiver = match.group(1) ?? '';
      final key = match.group(2) ?? '';
      final looksLikePreferences =
          hasPreferencesContext ||
          RegExp(
            r'^(prefs|preferences|sharedPrefs|sharedPreferences)$',
            caseSensitive: false,
          ).hasMatch(receiver);
      if (looksLikePreferences && _tokenKey.hasMatch(key)) {
        final line = _lineAt(source, match.start);
        final evidence = _excerptAtLine(source, line);
        return SecurityFinding(
          id: 'storage',
          title: 'Token / secret dans SharedPreferences',
          severity: 'ÉLEVÉ',
          status: SecurityFindingStatus.detected,
          line: line,
          evidence: evidence,
          risk: 'Une valeur sensible semble être écrite dans un stockage de préférences classique. Ce stockage ne fournit pas à lui seul une protection adaptée aux secrets.',
          recommendation: 'Ne stockez pas access token, refresh token ou secret dans SharedPreferences. Utilisez un stockage sécurisé adapté à la plateforme (par exemple Keychain / Android Keystore via flutter_secure_storage), et vérifiez aussi la configuration Web.',
          confidence: 'Indice fort : appel set… avec une clé sensible.',
        );
      }
    }

    // A preference read of a sensitive key can also indicate insecure storage,
    // even when the write is implemented in another file.
    final readPattern = RegExp(
      r'''\b([A-Za-z_]\w*)\s*\.\s*getString\s*\(\s*['"]([^'"]+)['"]''',
      caseSensitive: false,
    );
    for (final match in readPattern.allMatches(source)) {
      final receiver = match.group(1) ?? '';
      final key = match.group(2) ?? '';
      final looksLikePreferences =
          hasPreferencesContext ||
          RegExp(
            r'^(prefs|preferences|sharedPrefs|sharedPreferences)$',
            caseSensitive: false,
          ).hasMatch(receiver);
      if (looksLikePreferences && _tokenKey.hasMatch(key)) {
        final line = _lineAt(source, match.start);
        return SecurityFinding(
          id: 'storage',
          title: 'Lecture d’un token depuis un stockage de préférences',
          severity: 'MOYEN',
          status: SecurityFindingStatus.possible,
          line: line,
          evidence: _excerptAtLine(source, line),
          risk: 'Le code lit une clé sensible depuis un objet de préférences. L’écriture peut se trouver dans un autre fichier non fourni.',
          recommendation: 'Vérifiez le cycle complet de stockage. Les secrets doivent être écrits et lus depuis un stockage sécurisé, pas depuis SharedPreferences.',
          confidence: 'Indice partiel : lecture détectée, écriture non visible dans cet extrait.',
        );
      }
    }

    return const SecurityFinding(
      id: 'storage',
      title: 'Stockage des tokens',
      severity: '—',
      status: SecurityFindingStatus.notObserved,
      line: null,
      evidence: 'Aucun appel de lecture/écriture de clé sensible dans un objet de préférences n’a été repéré.',
      risk: 'L’absence de motif dans le texte fourni ne prouve pas que les tokens sont stockés de façon sûre. Le stockage peut être implémenté ailleurs ou via une abstraction.',
      recommendation: 'Vérifiez aussi les autres fichiers et services. Recherchez SharedPreferences, setString/getString et les clés access_token, refresh_token, jwt ou secret.',
      confidence: 'Aucun indice correspondant aux règles de cette analyse.',
    );
  }

  static SecurityFinding _analyzeSensitiveLogs(String source) {
    final logCallPattern = RegExp(
      r'\b(?:debugPrint|print|log|developer\.log|logger\.(?:trace|debug|info|warn|warning|error))\s*\(([\s\S]{0,500}?)\)',
      caseSensitive: false,
    );
    final interpolatedSecret = RegExp(
      r'\$\{?\s*\w*(?:password|passwd|pwd|token|secret|api.?key|authorization)\w*',
      caseSensitive: false,
    );

    for (final match in logCallPattern.allMatches(source)) {
      final args = match.group(1) ?? '';
      // Catch interpolated secrets such as '$password' or '${accessToken}'.
      final hasInterpolation = interpolatedSecret.hasMatch(args);
      // Remove string literals before checking bare identifiers, so a harmless
      // message like print('Password reset screen') is not flagged by itself.
      final withoutStrings = args.replaceAll(
        RegExp(r'''(?:'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")'''),
        ' ',
      );
      final hasBareSecretVariable = _secureValueName.hasMatch(withoutStrings);
      final hasSensitiveLabelWithValue = RegExp(
        r'(password|passwd|pwd|token|secret|authorization|api[_-]?key)\s*[:=]\s*[^\s,]+',
        caseSensitive: false,
      ).hasMatch(args);

      if (hasInterpolation ||
          hasBareSecretVariable ||
          hasSensitiveLabelWithValue) {
        final line = _lineAt(source, match.start);
        return SecurityFinding(
          id: 'logs',
          title: 'Donnée sensible dans les logs',
          severity: 'ÉLEVÉ',
          status: SecurityFindingStatus.detected,
          line: line,
          evidence: _excerptAtLine(source, line),
          risk: 'Un appel de journalisation semble recevoir un mot de passe, un token, un secret ou un en-tête d’autorisation. Les logs peuvent être collectés ou partagés.',
          recommendation: 'Supprimez la valeur sensible des logs. Journalisez uniquement un événement non sensible (ex. login_failed) et ne journalisez pas les headers Authorization ni les corps contenant des identifiants.',
          confidence:
              'Indice fort : appel de log associé à un nom/valeur sensible.',
        );
      }
    }

    return const SecurityFinding(
      id: 'logs',
      title: 'Secrets dans les logs',
      severity: '—',
      status: SecurityFindingStatus.notObserved,
      line: null,
      evidence: 'Aucun appel print/debugPrint/log contenant un identifiant sensible n’a été repéré.',
      risk: 'Les secrets peuvent être journalisés via un logger personnalisé, un interceptor HTTP ou un autre fichier non fourni.',
      recommendation: 'Vérifiez les loggers personnalisés, les Dio Interceptors et les traces réseau. Ne journalisez jamais de mots de passe, tokens, secrets ou headers Authorization.',
      confidence: 'Aucun indice correspondant aux règles de cette analyse.',
    );
  }

  static SecurityFinding _analyzeJwtRefresh(String source) {
    final has401 = RegExp(
      r'\b401\b|unauthorized|statusCode\s*={1,2}\s*401',
      caseSensitive: false,
    ).hasMatch(source);
    final hasAuthContext = RegExp(
      r'\b(jwt|access[_\s]?token|authorization|bearer|session\s+expir)',
      caseSensitive: false,
    ).hasMatch(source);
    final hasRefresh = RegExp(
      r'\brefresh[_A-Za-z]*token\b|/auth/refresh|\brefresh\s*\(',
      caseSensitive: false,
    ).hasMatch(source);
    final hasRetry = RegExp(
      r'\brequestOptions\b|\bdio\s*\.\s*fetch\s*\(|\.fetch\s*\(|\bretry\b|\breplay\b|copyWith\s*\(',
      caseSensitive: false,
    ).hasMatch(source);

    if (has401) {
      final hasExpiryContext =
          hasAuthContext ||
          RegExp(r'expir', caseSensitive: false).hasMatch(source);
      final line = _firstLineMatching(
        source,
        RegExp(r'\b401\b|unauthorized', caseSensitive: false),
      );
      if (!hasRefresh) {
        return SecurityFinding(
          id: 'jwt',
          title: hasExpiryContext
              ? 'JWT / session expirée sans renouvellement détecté'
              : 'HTTP 401 sans refresh repéré — contexte à confirmer',
          severity: hasExpiryContext ? 'ÉLEVÉ' : 'À CONFIRMER',
          status: hasExpiryContext
              ? SecurityFindingStatus.detected
              : SecurityFindingStatus.possible,
          line: line,
          evidence: line == null
              ? 'Traitement HTTP 401 détecté.'
              : _excerptAtLine(source, line),
          risk: 'Le flux semble arrêter la requête sur HTTP 401 sans mécanisme de renouvellement visible dans cet extrait. Le contexte peut toutefois se trouver dans un autre fichier.',
          recommendation: 'Vérifiez le Dio Interceptor : sur le premier 401, appelez le endpoint de refresh avec un refresh token valide, mettez à jour les tokens puis rejouez la requête une seule fois. Si le refresh échoue, fermez la session.',
          confidence: hasExpiryContext
              ? 'Indice fort : HTTP 401 / expiration sans mécanisme de refresh repéré.'
              : 'Indice partiel : HTTP 401 seul; confirmez qu’il concerne un access token expiré.',
        );
      }
      if (!hasRetry) {
        final refreshLine = _firstLineMatching(
          source,
          RegExp(r'refresh', caseSensitive: false),
        );
        return SecurityFinding(
          id: 'jwt',
          title: 'Renouvellement présent, rejeu non repéré',
          severity: 'MOYEN',
          status: SecurityFindingStatus.possible,
          line: refreshLine,
          evidence: refreshLine == null
              ? 'Un mécanisme de refresh est mentionné.'
              : _excerptAtLine(source, refreshLine),
          risk: 'Le code semble connaître un refresh token, mais aucun rejeu contrôlé de la requête initiale n’a été repéré dans le texte fourni.',
          recommendation: 'Après un refresh réussi, mettez à jour Authorization et rejouez la RequestOptions une seule fois. Ajoutez un marqueur dans extra pour éviter les boucles infinies et excluez la route de refresh elle-même.',
          confidence:
              'Indice partiel : refresh mentionné, rejeu non identifié.',
        );
      }
      final retryLine = _firstLineMatching(
        source,
        RegExp(
          r'requestOptions|\.fetch\s*\(|retry|replay|copyWith',
          caseSensitive: false,
        ),
      );
      return SecurityFinding(
        id: 'jwt',
        title: 'Flux de refresh/rejeu repéré',
        severity: 'À REVUE',
        status: SecurityFindingStatus.controlsObserved,
        line: retryLine,
        evidence: retryLine == null
            ? 'HTTP 401, refresh et rejeu semblent présents.'
            : _excerptAtLine(source, retryLine),
        risk: 'Des indices de renouvellement et de rejeu sont présents. Une analyse par motifs ne peut pas vérifier la rotation, la validation serveur, la concurrence ni l’absence de boucle.',
        recommendation: 'Vérifiez manuellement la rotation du refresh token, le stockage sécurisé, le verrouillage des refresh concurrents, le rejeu unique et le logout si le refresh échoue.',
        confidence:
            'Contrôles apparents uniquement : revue manuelle indispensable.',
      );
    }

    if (hasAuthContext && (hasRefresh || hasRetry)) {
      return const SecurityFinding(
        id: 'jwt',
        title: 'Flux JWT incomplet dans l’extrait',
        severity: 'À REVUE',
        status: SecurityFindingStatus.possible,
        line: null,
        evidence: 'Des références au token/refresh/rejeu existent, mais aucun traitement HTTP 401 suffisamment clair n’a été trouvé.',
        risk: 'L’extrait ne montre pas toute la séquence d’expiration. Le contrôle peut se trouver dans un autre fichier.',
        recommendation: 'Fournissez le Dio Interceptor complet ainsi que la méthode refresh. Vérifiez le traitement du 401, le refresh, la mise à jour du header et le rejeu unique.',
        confidence:
            'Contexte incomplet : résultat à confirmer avec les fichiers liés.',
      );
    }

    return const SecurityFinding(
      id: 'jwt',
      title: 'Gestion de l’expiration JWT',
      severity: '—',
      status: SecurityFindingStatus.notObserved,
      line: null,
      evidence: 'Aucun flux identifiable token + HTTP 401 / expiration n’a été trouvé dans le texte fourni.',
      risk: 'La gestion du JWT peut être implémentée dans un autre fichier ou derrière une abstraction.',
      recommendation: 'Scannez aussi le service API, le Dio Interceptor et la méthode de renouvellement. L’absence d’indice ici ne prouve pas que le flux est sécurisé.',
      confidence: 'Contexte insuffisant pour conclure.',
    );
  }

  static int _lineAt(String source, int offset) =>
      '\n'.allMatches(source.substring(0, offset)).length + 1;

  static int? _firstLineMatching(String source, RegExp pattern) {
    final match = pattern.firstMatch(source);
    return match == null ? null : _lineAt(source, match.start);
  }

  static String _excerptAtLine(String source, int line) {
    final lines = source.split('\n');
    if (line < 1 || line > lines.length) return 'Ligne $line';
    final excerpt = lines[line - 1].trim();
    return excerpt.length > 180 ? '${excerpt.substring(0, 177)}…' : excerpt;
  }
}
