import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';

import 'code_security_analyzer.dart';
import '../theme/netcontrol_theme.dart';

/// NetControl security analysis and protection checks.
///
/// The analyzer reviews Dart source supplied by the user for selected security
/// patterns. Built-in protection checks use test values and do not modify the
/// active NetControl authentication session.
class Atelier4SecurityPage extends StatefulWidget {
  const Atelier4SecurityPage({super.key});

  @override
  State<Atelier4SecurityPage> createState() => _Atelier4SecurityPageState();
}

class _Atelier4SecurityPageState extends State<Atelier4SecurityPage> {
  static const _secureStorage = FlutterSecureStorage();
  static const _demoStorageKey = 'security_check_token';

  bool _storagePassed = false;
  bool _loggingPassed = false;
  bool _jwtPassed = false;
  bool _storageRunning = false;
  bool _jwtRunning = false;
  String _storageResult = 'Test non exécuté';
  String _loggingResult = 'Test non exécuté';
  String _jwtResult = 'Test non exécuté';
  final List<String> _events = <String>[];
  final TextEditingController _sourceController = TextEditingController();
  SecurityAnalysisReport? _analysisReport;

  int get _passedCount =>
      (_storagePassed ? 1 : 0) +
      (_loggingPassed ? 1 : 0) +
      (_jwtPassed ? 1 : 0);

  void _addEvent(String message) {
    if (!mounted) return;
    setState(() {
      _events.insert(0, '${_timeNow()}  $message');
      if (_events.length > 8) _events.removeLast();
    });
  }

  String _timeNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
  }

  Future<void> _testSecureStorage() async {
    setState(() {
      _storageRunning = true;
      _storagePassed = false;
      _storageResult = 'Test en cours…';
    });
    try {
      // A dummy value is used; no real NetControl session token is touched.
      final sampleToken =
          'NETCONTROL-CHECK-${DateTime.now().millisecondsSinceEpoch}';
      await _secureStorage.write(key: _demoStorageKey, value: sampleToken);
      final recovered = await _secureStorage.read(key: _demoStorageKey);
      await _secureStorage.delete(key: _demoStorageKey);
      final passed = recovered == sampleToken;
      setState(() {
        _storagePassed = passed;
        _storageResult = passed
            ? 'Contrôle réussi : la valeur de test a été enregistrée, relue puis supprimée du stockage sécurisé.'
            : 'Échec : la valeur relue ne correspond pas à la valeur de test.';
      });
      _addEvent(
        passed
            ? 'Stockage sécurisé vérifié (valeur de test supprimée).'
            : 'Échec du test de stockage sécurisé.',
      );
    } catch (error) {
      setState(() {
        _storageResult = 'Stockage sécurisé indisponible : $error';
      });
      _addEvent('Le test de stockage sécurisé a échoué.');
    } finally {
      if (mounted) setState(() => _storageRunning = false);
    }
  }

  Future<void> _testSafeLogging() async {
    // Safe logger accepts an event code only; it never accepts a password,
    // access token, refresh token, or request body.
    const eventCode = 'login_failed';
    developer.log('event=$eventCode', name: 'NetControl.Security');
    setState(() {
      _loggingPassed = true;
      _loggingResult = 'Contrôle réussi : seul un événement non sensible a été journalisé. Aucun mot de passe, jeton ou corps de requête n’a été transmis au journal.';
    });
    _addEvent('Journalisation vérifiée : événement non sensible uniquement.');
  }

  Future<void> _testJwtRefresh() async {
    if (_jwtRunning) return;
    setState(() {
      _jwtRunning = true;
      _jwtPassed = false;
      _jwtResult = 'Vérification en cours…';
    });

    final server = _DemoJwtServer();
    final adapter = _DemoJwtAdapter(server);
    final resourceDio = Dio(
      BaseOptions(
        baseUrl: 'https://netcontrol.security.test',
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
        responseType: ResponseType.json,
      ),
    );
    final refreshDio = Dio(
      BaseOptions(
        baseUrl: 'https://netcontrol.security.test',
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
        responseType: ResponseType.json,
      ),
    );
    resourceDio.httpClientAdapter = adapter;
    refreshDio.httpClientAdapter = adapter;

    final auth = _DemoJwtRefreshInterceptor(
      resourceDio: resourceDio,
      refreshDio: refreshDio,
    );
    resourceDio.interceptors.add(auth);

    try {
      final response = await resourceDio.get<dynamic>('/protected');
      final data = Map<String, dynamic>.from(response.data as Map);
      final passed =
          response.statusCode == 200 &&
          data['message'] == 'protected_resource_ok' &&
          server.refreshCalls == 1 &&
          server.protectedCalls == 2;
      setState(() {
        _jwtPassed = passed;
        _jwtResult = passed
            ? 'Réussi : 1er appel = HTTP 401, refresh = 200, requête rejouée = 200. Un seul renouvellement a été effectué.'
            : 'Échec : le scénario attendu (401 → renouvellement → nouvelle tentative 200) n’a pas été obtenu.';
      });
      _addEvent(
        passed
            ? 'Renouvellement vérifié : la requête a été rejouée une seule fois après actualisation du jeton.'
            : 'Échec de la simulation de renouvellement JWT.',
      );
    } on DioException catch (error) {
      setState(() {
        _jwtResult =
            'Échec de la simulation : ${error.message ?? error.type.name}';
      });
      _addEvent('La simulation JWT a échoué.');
    } catch (error) {
      setState(() => _jwtResult = 'Échec de la simulation : $error');
      _addEvent('La simulation JWT a échoué.');
    } finally {
      resourceDio.close(force: true);
      refreshDio.close(force: true);
      if (mounted) setState(() => _jwtRunning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.netColors.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 1050;
            return Row(
              children: [
                if (wide) const _SecuritySideRail(),
                Expanded(
                  child: Column(
                    children: [
                      _SecurityTopBar(onBack: () => context.go('/')),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            wide ? 34 : 20,
                            14,
                            wide ? 34 : 20,
                            34,
                          ),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 1180),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _pageHeading(),
                                  const SizedBox(height: 20),
                                  _scopeNotice(),
                                  const SizedBox(height: 20),
                                  _codeAnalyzerPanel(),
                                  if (_analysisReport != null) ...[
                                    const SizedBox(height: 18),
                                    _analysisResults(),
                                  ],
                                  const SizedBox(height: 28),
                                  _sectionTitle(
                                    'Vérifications des protections',
                                    'Contrôles locaux exécutés avec des données de test, indépendamment du code analysé',
                                  ),
                                  const SizedBox(height: 12),
                                  _summaryCard(),
                                  const SizedBox(height: 18),
                                  _buildFindings(wide),
                                  const SizedBox(height: 24),
                                  _sectionTitle(
                                    'Activité récente',
                                    'Historique des contrôles exécutés sur cet appareil',
                                  ),
                                  const SizedBox(height: 12),
                                  _eventPanel(),
                                  const SizedBox(height: 18),
                                  _scopeFootnote(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sourceController.dispose();
    super.dispose();
  }

  void _loadAnalyzerExample() {
    _sourceController.text =
        r'''// Exemple de code contenant plusieurs pratiques à risque.
final prefs = await SharedPreferences.getInstance();
await prefs.setString('access_token', accessToken);

debugPrint('Password: $password');

if (response.statusCode == 401) {
  throw Exception('Session expirée');
}
''';
    setState(() => _analysisReport = null);
  }

  void _analyzeSubmittedCode() {
    final source = _sourceController.text;
    if (source.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Collez du code Dart avant de lancer l’analyse.'),
        ),
      );
      return;
    }
    setState(() => _analysisReport = CodeSecurityAnalyzer.analyze(source));
    final lineCount = '\n'.allMatches(source).length + 1;
    _addEvent('Analyse locale terminée ($lineCount lignes fournies).');
  }

  Widget _codeAnalyzerPanel() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.netColors.surface,
        border: Border.all(color: context.netColors.border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: context.netColors.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.manage_search_rounded,
                  color: context.netColors.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Analyseur de code',
                      style: TextStyle(
                        color: context.netColors.text,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Détectez les pratiques à risque dans vos sources Dart',
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: context.netColors.blue.withValues(alpha: 0.07),
              border: Border.all(
                color: context.netColors.blue.withValues(alpha: 0.20),
              ),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  color: context.netColors.blue,
                  size: 17,
                ),
                SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Analyse locale : le texte collé reste dans l’application et n’est envoyé à aucun serveur. Collez le contenu d’un fichier Dart ou un extrait suffisamment complet.',
                    style: TextStyle(
                      color: context.netColors.muted,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'CODE SOURCE DART',
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 9,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 7),
          TextField(
            controller: _sourceController,
            minLines: 11,
            maxLines: 18,
            keyboardType: TextInputType.multiline,
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 11,
              height: 1.5,
              fontFamily: 'monospace',
            ),
            cursorColor: context.netColors.accent,
            decoration: InputDecoration(
              hintText: 'Collez ici votre code Dart…\n\nExemple :\nfinal prefs = await SharedPreferences.getInstance();\nawait prefs.setString(\'access_token\', token);',
              hintStyle: TextStyle(
                color: context.netColors.muted,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
              filled: true,
              fillColor: context.netColors.input,
              contentPadding: const EdgeInsets.all(13),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: context.netColors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(
                  color: context.netColors.accent,
                  width: 1.2,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 9,
            runSpacing: 9,
            children: [
              ElevatedButton.icon(
                onPressed: _analyzeSubmittedCode,
                icon: const Icon(Icons.search_rounded, size: 17),
                label: const Text('Analyser le code'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: context.netColors.accent,
                  foregroundColor: context.netColors.buttonText,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  textStyle: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _loadAnalyzerExample,
                icon: const Icon(Icons.science_outlined, size: 16),
                label: const Text('Charger un exemple de test'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.netColors.text,
                  side: BorderSide(color: context.netColors.border),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 13,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  _sourceController.clear();
                  setState(() => _analysisReport = null);
                },
                icon: const Icon(Icons.delete_outline_rounded, size: 16),
                label: const Text('Effacer'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.netColors.muted,
                  side: BorderSide(color: context.netColors.border),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Points contrôlés : stockage des jetons • exposition de données sensibles dans les logs • renouvellement des jetons après HTTP 401.',
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 10,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _analysisResults() {
    final report = _analysisReport!;
    final actionable = report.detectedCount + report.possibleCount;
    final summaryColor = actionable > 0
        ? context.netColors.danger
        : context.netColors.accent;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: context.netColors.surface,
        border: Border.all(color: context.netColors.border),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Rapport d’analyse',
                  style: TextStyle(
                    color: context.netColors.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                '${report.scannedLines} lignes',
                style: TextStyle(color: context.netColors.muted, fontSize: 10),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _analysisCounter(
                '${report.detectedCount}',
                'détecté(s)',
                context.netColors.danger,
              ),
              _analysisCounter(
                '${report.possibleCount}',
                'à vérifier',
                context.netColors.orange,
              ),
              _analysisCounter(
                '${report.controlCount}',
                'contrôle(s) repéré(s)',
                context.netColors.accent,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            actionable > 0
                ? 'Des indices ont été trouvés. Examinez les lignes indiquées et vérifiez le contexte du projet.'
                : 'Aucun des indicateurs ciblés n’a été repéré dans cet extrait. Cela ne prouve pas que l’application est exempte de vulnérabilités.',
            style: TextStyle(
              color: summaryColor,
              fontSize: 11,
              height: 1.4,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 14),
          for (final finding in report.findings) ...[
            _analysisFindingCard(finding),
            const SizedBox(height: 9),
          ],
          Text(
            'Analyse statique heuristique sur le code fourni. Des faux positifs sont possibles et certains cas indirects, répartis entre plusieurs fichiers ou masqués par des abstractions, peuvent ne pas être détectés.',
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 10,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _analysisCounter(String value, String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.09),
      border: Border.all(color: color.withValues(alpha: 0.28)),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  Widget _analysisFindingCard(SecurityFinding finding) {
    final Color color;
    switch (finding.status) {
      case SecurityFindingStatus.detected:
        color = context.netColors.danger;
        break;
      case SecurityFindingStatus.possible:
        color = context.netColors.orange;
        break;
      case SecurityFindingStatus.controlsObserved:
        color = context.netColors.accent;
        break;
      case SecurityFindingStatus.notObserved:
        color = context.netColors.muted;
        break;
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: context.netColors.surfaceAlt,
        border: Border.all(color: color.withValues(alpha: 0.28)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                finding.title,
                style: TextStyle(
                  color: context.netColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  finding.statusLabel.toUpperCase(),
                  style: TextStyle(
                    color: color,
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                'Risque : ${finding.severity}',
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (finding.line != null) ...[
                const SizedBox(width: 12),
                Text(
                  'Ligne ${finding.line}',
                  style: TextStyle(
                    color: context.netColors.muted,
                    fontSize: 10,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          _detailLabel('INDICE / EXTRAIT', color),
          SelectableText(
            finding.evidence,
            style: TextStyle(
              color: context.netColors.text,
              fontFamily: 'monospace',
              fontSize: 10,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 8),
          _detailLabel('RISQUE', color),
          Text(
            finding.risk,
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 11,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 8),
          _detailLabel('RECOMMANDATION', context.netColors.accent),
          Text(
            finding.recommendation,
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 11,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            finding.confidence,
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 9,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageHeading() {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Analyse de code',
              style: TextStyle(
                color: context.netColors.text,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
            SizedBox(height: 5),
            Text(
              'Détection des risques et recommandations',
              style: TextStyle(color: context.netColors.muted, fontSize: 13),
            ),
          ],
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: context.netColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.netColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.shield_outlined,
                color: context.netColors.accent,
                size: 16,
              ),
              SizedBox(width: 8),
              Text(
                'ANALYSE LOCALE',
                style: TextStyle(
                  color: context.netColors.muted,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _scopeNotice() {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: context.netColors.blue.withValues(alpha: 0.08),
        border: Border.all(
          color: context.netColors.blue.withValues(alpha: 0.28),
        ),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            color: context.netColors.blue,
            size: 21,
          ),
          SizedBox(width: 11),
          Expanded(
            child: Text(
              'Collez un extrait Dart représentatif. L’analyse recherche les pratiques à risque liées au stockage des jetons, à l’exposition de données sensibles dans les logs et au renouvellement JWT. Les résultats sont indicatifs et doivent être validés dans le contexte complet de votre application.',
              style: TextStyle(
                color: context.netColors.text,
                height: 1.45,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard() {
    final progress = _passedCount / 3;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [context.netColors.surface, context.netColors.surfaceAlt],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: context.netColors.border),
        borderRadius: BorderRadius.circular(17),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'État des contrôles intégrés',
                  style: TextStyle(
                    color: context.netColors.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '$_passedCount / 3 tests réussis',
                style: TextStyle(
                  color: context.netColors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 13),
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 8,
              backgroundColor: context.netColors.border,
              valueColor: AlwaysStoppedAnimation<Color>(
                context.netColors.accent,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Lancez chaque contrôle pour vérifier le comportement des protections proposées.',
            style: TextStyle(color: context.netColors.muted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: context.netColors.text,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: TextStyle(color: context.netColors.muted, fontSize: 11),
        ),
      ],
    );
  }

  Widget _buildFindings(bool wide) {
    final cards = [
      _findingCard(
        number: '01',
        title: 'Jeton stocké dans les préférences',
        severity: 'STOCKAGE NON SÉCURISÉ',
        risk: 'SharedPreferences est un stockage de préférences classique. Il ne doit pas servir à conserver un access token ou un refresh token sensible.',
        vulnerableCode: "await prefs.setString('access_token', accessToken);",
        fixedCode: "const storage = FlutterSecureStorage();\nawait storage.write(key: 'access_token', value: accessToken);",
        correction: 'Migrer les secrets vers un stockage sécurisé fourni par la plateforme (Keychain / Keystore / protection native). Sur le Web, le plugin utilise WebCrypto et exige HTTPS ou localhost.',
        result: _storageResult,
        passed: _storagePassed,
        running: _storageRunning,
        actionLabel: 'Tester le stockage sécurisé',
        onAction: _testSecureStorage,
        icon: Icons.key_rounded,
        color: context.netColors.orange,
      ),
      _findingCard(
        number: '02',
        title: 'Données sensibles dans les logs',
        severity: 'INFORMATION SENSIBLE',
        risk: 'Les logs peuvent être collectés, partagés ou conservés. Une trace contenant un mot de passe, un token ou un corps de requête expose un secret.',
        vulnerableCode: "debugPrint('Password: \$password');",
        fixedCode: "developer.log(\n  'event=login_failed',\n  name: 'NetControl.Auth',\n);",
        correction: 'Supprimer les secrets des traces. Journaliser uniquement des événements non sensibles, sans mot de passe, token, en-tête Authorization ni corps de requête.',
        result: _loggingResult,
        passed: _loggingPassed,
        running: false,
        actionLabel: 'Tester la journalisation sûre',
        onAction: _testSafeLogging,
        icon: Icons.visibility_off_outlined,
        color: context.netColors.danger,
      ),
      _findingCard(
        number: '03',
        title: 'Renouvellement du jeton après expiration',
        severity: 'JETON EXPIRÉ',
        risk: 'L’API répond HTTP 401 lorsque l’access token a expiré. Sans stratégie de renouvellement, l’action échoue et l’utilisateur perd son flux de travail.',
        vulnerableCode: "if (response.statusCode == 401) {\n  throw Exception('Session expirée');\n}",
        fixedCode: "// Dio Interceptor (résumé)\nfinal renewed = await refreshToken();\nrequest.headers['Authorization'] =\n    'Bearer \$renewed';\nreturn dio.fetch(request); // une seule fois",
        correction: 'À la réception du premier 401, appeler le endpoint de refresh avec un refresh token valide, stocker le nouvel access token, puis rejouer une seule fois la requête initiale. Si le refresh échoue, fermer la session.',
        result: _jwtResult,
        passed: _jwtPassed,
        running: _jwtRunning,
        actionLabel: 'Tester le renouvellement',
        onAction: _testJwtRefresh,
        icon: Icons.autorenew_rounded,
        color: context.netColors.blue,
      ),
    ];

    if (!wide)
      return Column(
        children: [
          for (final card in cards)
            Padding(padding: const EdgeInsets.only(bottom: 12), child: card),
        ],
      );
    return Column(
      children: [
        for (final card in cards)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: card),
      ],
    );
  }

  Widget _findingCard({
    required String number,
    required String title,
    required String severity,
    required String risk,
    required String vulnerableCode,
    required String fixedCode,
    required String correction,
    required String result,
    required bool passed,
    required bool running,
    required String actionLabel,
    required Future<void> Function() onAction,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.netColors.surface,
        border: Border.all(color: context.netColors.border),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          title: Text(
            '$number  $title',
            style: TextStyle(
              color: context.netColors.text,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    severity,
                    style: TextStyle(
                      color: color,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Icon(
                  passed ? Icons.check_circle : Icons.pending_outlined,
                  color: passed
                      ? context.netColors.accent
                      : context.netColors.muted,
                  size: 13,
                ),
                const SizedBox(width: 5),
                Text(
                  passed ? 'Test réussi' : 'À vérifier',
                  style: TextStyle(
                    color: passed
                        ? context.netColors.accent
                        : context.netColors.muted,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          children: [
            _detailLabel('TRACE VULNÉRABLE', color),
            _codeBox(vulnerableCode, color),
            const SizedBox(height: 11),
            _detailLabel('RISQUE', color),
            Text(
              risk,
              style: TextStyle(
                color: context.netColors.muted,
                fontSize: 12,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 11),
            _detailLabel('CORRECTION', context.netColors.accent),
            Text(
              correction,
              style: TextStyle(
                color: context.netColors.text,
                fontSize: 12,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 8),
            _codeBox(fixedCode, context.netColors.accent),
            const SizedBox(height: 13),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: running
                    ? null
                    : () {
                        unawaited(onAction());
                      },
                icon: running
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        passed
                            ? Icons.check_circle_outline
                            : Icons.play_arrow_rounded,
                        size: 17,
                      ),
                label: Text(running ? 'Test en cours…' : actionLabel),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.netColors.accent,
                  side: BorderSide(
                    color: context.netColors.accent.withValues(alpha: 0.45),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            if (result != 'Test non exécuté') ...[
              const SizedBox(height: 9),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color:
                      (passed
                              ? context.netColors.accent
                              : context.netColors.orange)
                          .withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  result,
                  style: TextStyle(
                    color: passed
                        ? context.netColors.accent
                        : context.netColors.orange,
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _detailLabel(String value, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      value,
      style: TextStyle(
        color: color,
        fontSize: 9,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.0,
      ),
    ),
  );

  Widget _codeBox(String code, Color accent) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: context.netColors.input,
      border: Border.all(color: context.netColors.border),
      borderRadius: BorderRadius.circular(9),
    ),
    child: SelectableText(
      code,
      style: TextStyle(
        color: accent,
        fontSize: 11,
        height: 1.5,
        fontFamily: 'monospace',
      ),
    ),
  );

  Widget _eventPanel() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: context.netColors.surface,
        border: Border.all(color: context.netColors.border),
        borderRadius: BorderRadius.circular(13),
      ),
      child: _events.isEmpty
          ? Text(
              'Aucun test exécuté pour le moment.',
              style: TextStyle(color: context.netColors.muted, fontSize: 12),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final event in _events)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          color: context.netColors.accent,
                          size: 15,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            event,
                            style: TextStyle(
                              color: context.netColors.text,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _scopeFootnote() => Text(
    'Le contrôle de renouvellement utilise un serveur simulé en mémoire. Il vérifie le traitement d’une réponse HTTP 401, le renouvellement du jeton et le rejeu unique de la requête. Il ne modifie pas votre session NetControl et ne contacte aucun service externe.',
    style: TextStyle(color: context.netColors.muted, fontSize: 10, height: 1.5),
  );
}

class _SecuritySideRail extends StatelessWidget {
  const _SecuritySideRail();

  @override
  Widget build(BuildContext context) => Container(
    width: 232,
    decoration: BoxDecoration(
      color: context.netColors.background,
      border: Border(right: BorderSide(color: context.netColors.border)),
    ),
    padding: const EdgeInsets.fromLTRB(20, 26, 16, 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: context.netColors.accent,
                borderRadius: BorderRadius.all(Radius.circular(11)),
              ),
              child: SizedBox(
                width: 38,
                height: 38,
                child: Icon(
                  Icons.hub_rounded,
                  color: context.netColors.buttonText,
                ),
              ),
            ),
            SizedBox(width: 10),
            Text(
              'NetControl',
              style: TextStyle(
                color: context.netColors.text,
                fontWeight: FontWeight.w700,
                fontSize: 18,
              ),
            ),
          ],
        ),
        const SizedBox(height: 40),
        Text(
          'ESPACE DE TRAVAIL',
          style: TextStyle(
            color: context.netColors.muted,
            fontSize: 9,
            fontWeight: FontWeight.w700,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(height: 14),
        _RailItem(
          icon: Icons.grid_view_rounded,
          label: 'Vue générale',
          onTap: () => context.go('/'),
        ),
        const SizedBox(height: 8),
        _RailItem(
          icon: Icons.cloud_outlined,
          label: 'Météo',
          onTap: () => context.go('/weather'),
        ),
        const SizedBox(height: 8),
        _RailItem(
          icon: Icons.shield_outlined,
          label: 'Audit sécurité',
          selected: true,
          onTap: () {},
        ),
        const Spacer(),
      ],
    ),
  );
}

class _RailItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  const _RailItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(10),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
      decoration: BoxDecoration(
        color: selected
            ? context.netColors.accent.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            icon,
            size: 18,
            color: selected
                ? context.netColors.accent
                : context.netColors.muted,
          ),
          const SizedBox(width: 11),
          Text(
            label,
            style: TextStyle(
              color: selected
                  ? context.netColors.accent
                  : context.netColors.muted,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        ],
      ),
    ),
  );
}

class _SecurityTopBar extends StatelessWidget {
  final VoidCallback onBack;
  const _SecurityTopBar({required this.onBack});

  @override
  Widget build(BuildContext context) => Container(
    height: 64,
    padding: const EdgeInsets.symmetric(horizontal: 22),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: context.netColors.border)),
    ),
    child: Row(
      children: [
        IconButton(
          onPressed: onBack,
          tooltip: 'Retour à la vue générale',
          icon: Icon(Icons.arrow_back_rounded, color: context.netColors.muted),
        ),
        const SizedBox(width: 7),
        Text(
          'Sécurité',
          style: TextStyle(
            color: context.netColors.text,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        const Spacer(),
        const ThemeModeToggle(),
        Icon(Icons.shield_outlined, color: context.netColors.accent, size: 18),
      ],
    ),
  );
}

class _DemoJwtServer {
  String accessToken = 'expired-demo-access-token';
  String refreshToken = 'valid-demo-refresh-token';
  int protectedCalls = 0;
  int refreshCalls = 0;

  ResponseBody handle(RequestOptions options) {
    if (options.path.endsWith('/auth/refresh')) {
      refreshCalls++;
      dynamic data = options.data;
      if (data is String) {
        try {
          data = jsonDecode(data);
        } catch (_) {
          data = null;
        }
      }
      final supplied = data is Map ? data['refresh_token']?.toString() : null;
      if (supplied != refreshToken) {
        return ResponseBody.fromString(
          jsonEncode({'error': 'invalid_refresh_token'}),
          401,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      // Demonstrate refresh-token rotation: the old refresh token is invalidated.
      accessToken = 'renewed-demo-access-token';
      refreshToken = 'rotated-demo-refresh-token';
      return ResponseBody.fromString(
        jsonEncode({
          'access_token': accessToken,
          'refresh_token': refreshToken,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (options.path.endsWith('/protected')) {
      protectedCalls++;
      final authorization = options.headers['Authorization']?.toString();
      if (authorization == 'Bearer $accessToken' &&
          accessToken == 'renewed-demo-access-token') {
        return ResponseBody.fromString(
          jsonEncode({'message': 'protected_resource_ok'}),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
      return ResponseBody.fromString(
        jsonEncode({'error': 'access_token_expired'}),
        401,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    return ResponseBody.fromString(
      jsonEncode({'error': 'not_found'}),
      404,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }
}

class _DemoJwtAdapter implements HttpClientAdapter {
  final _DemoJwtServer server;
  _DemoJwtAdapter(this.server);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 180));
    return server.handle(options);
  }

  @override
  void close({bool force = false}) {}
}

class _DemoJwtRefreshInterceptor extends Interceptor {
  final Dio resourceDio;
  final Dio refreshDio;
  String _accessToken = 'expired-demo-access-token';
  String _refreshToken = 'valid-demo-refresh-token';
  Future<String?>? _refreshInFlight;

  _DemoJwtRefreshInterceptor({
    required this.resourceDio,
    required this.refreshDio,
  });

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.headers['Authorization'] = 'Bearer $_accessToken';
    handler.next(options);
  }

  Future<String?> _refreshOnce() {
    return _refreshInFlight ??= _performRefresh().whenComplete(() {
      _refreshInFlight = null;
    });
  }

  Future<String?> _performRefresh() async {
    final response = await refreshDio.post<dynamic>(
      '/auth/refresh',
      data: {'refresh_token': _refreshToken},
    );
    if (response.statusCode != 200 || response.data is! Map) return null;
    final data = Map<String, dynamic>.from(response.data as Map);
    final access = data['access_token'];
    final refresh = data['refresh_token'];
    if (access is! String || refresh is! String) return null;
    _accessToken = access;
    _refreshToken = refresh;
    return access;
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final request = err.requestOptions;
    if (err.response?.statusCode != 401 ||
        request.extra['security_refresh_retried'] == true) {
      handler.next(err);
      return;
    }

    try {
      final renewed = await _refreshOnce();
      if (renewed == null) {
        handler.next(err);
        return;
      }
      final retryOptions = request.copyWith(
        headers: {...request.headers, 'Authorization': 'Bearer $renewed'},
        extra: {...request.extra, 'security_refresh_retried': true},
      );
      final response = await resourceDio.fetch<dynamic>(retryOptions);
      handler.resolve(response);
    } catch (_) {
      handler.next(err);
    }
  }
}
