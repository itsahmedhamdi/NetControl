import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

import 'weather/weather_page.dart';
import 'security/atelier4_page.dart';
import 'theme/netcontrol_theme.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Hive.initFlutter();
  await Hive.openBox<Map>(weatherCacheBoxName);
  await initializeNetControlTheme();
  runApp(const ProviderScope(child: NetworkDashboardApp()));
}

/// Atelier 02: Authentification réelle via une API locale Python.
/// Les comptes et secrets TOTP sont stockés côté serveur dans SQLite.
final authControllerProvider = ChangeNotifierProvider<AuthController>(
  (ref) => AuthController(),
);

/// GoRouter réagit aux changements d'état publiés par AuthController.
final appRouterProvider = Provider<GoRouter>((ref) {
  final auth = ref.read(authControllerProvider);

  final router = GoRouter(
    initialLocation: '/login',
    refreshListenable: auth,
    redirect: (context, state) {
      final location = state.matchedLocation;
      final onLogin = location == '/login';
      final onRegister = location == '/register';
      final onSetup = location == '/setup-2fa';
      final onTwoFactor = location == '/two-factor';

      // Un compte nouvellement créé doit d'abord enrôler son application TOTP.
      if (auth.isSetupPending) return onSetup ? null : '/setup-2fa';

      // Après le mot de passe, l'accès reste bloqué jusqu'à validation du TOTP.
      if (auth.isLoginChallengePending) {
        return onTwoFactor ? null : '/two-factor';
      }

      // Sans session valide, seules les pages Login et Inscription sont publiques.
      if (!auth.isAuthenticated) {
        return (onLogin || onRegister) ? null : '/login';
      }

      // Session authentifiée: les pages d'accès ne sont plus nécessaires.
      if (onLogin || onRegister || onSetup || onTwoFactor) return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
      GoRoute(
        path: '/register',
        builder: (context, state) => const RegisterPage(),
      ),
      GoRoute(
        path: '/setup-2fa',
        builder: (context, state) => const TwoFactorSetupPage(),
      ),
      GoRoute(
        path: '/two-factor',
        builder: (context, state) => const TwoFactorPage(),
      ),
      GoRoute(
        path: '/',
        builder: (context, state) => const NetworkDashboardPage(),
      ),
      GoRoute(
        path: '/weather',
        builder: (context, state) => const WeatherPage(),
      ),
      GoRoute(
        path: '/security',
        builder: (context, state) => const Atelier4SecurityPage(),
      ),
    ],
  );

  ref.onDispose(router.dispose);
  return router;
});

class AuthController extends ChangeNotifier {
  // L'API Python écoute localement sur le même PC que Chrome.
  static const String _apiBaseUrl = 'http://127.0.0.1:8765';
  final http.Client _client = http.Client();

  String? _setupToken;
  String? _challengeToken;
  String? _provisioningUri;
  String? _totpSecret;
  String? _accessToken;
  String? _email;

  bool get isSetupPending => _setupToken != null;
  bool get isLoginChallengePending => _challengeToken != null;
  bool get isAuthenticated => _accessToken != null;
  String? get provisioningUri => _provisioningUri;
  String? get totpSecret => _totpSecret;
  String? get email => _email;
  String? get accessToken => _accessToken;

  Uri _uri(String path) => Uri.parse('$_apiBaseUrl$path');

  Map<String, dynamic> _decode(http.Response response) {
    if (response.body.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) return decoded;
    return <String, dynamic>{};
  }

  String _serverMessage(Map<String, dynamic> body, String fallback) {
    final message = body['error'];
    return message is String && message.isNotEmpty ? message : fallback;
  }

  Future<String?> register(String email, String password) async {
    try {
      final response = await _client.post(
        _uri('/api/auth/register'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email.trim(), 'password': password}),
      );
      final body = _decode(response);
      if (response.statusCode != 201) {
        return _serverMessage(body, 'Impossible de créer le compte.');
      }
      _beginSetup(body);
      notifyListeners();
      return null;
    } catch (_) {
      return 'Impossible de joindre le serveur. Lancez monitor_server.py.';
    }
  }

  Future<String?> login(String email, String password) async {
    try {
      final response = await _client.post(
        _uri('/api/auth/login'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email.trim(), 'password': password}),
      );
      final body = _decode(response);
      if (response.statusCode != 200) {
        return _serverMessage(body, 'Email ou mot de passe incorrect.');
      }
      _email = body['email'] as String? ?? email.trim();
      if (body['next_step'] == 'setup_2fa') {
        _beginSetup(body);
      } else {
        _challengeToken = body['challenge_token'] as String?;
        _setupToken = null;
        _provisioningUri = null;
        _totpSecret = null;
      }
      notifyListeners();
      return null;
    } catch (_) {
      return 'Impossible de joindre le serveur. Lancez monitor_server.py.';
    }
  }

  void _beginSetup(Map<String, dynamic> body) {
    _setupToken = body['setup_token'] as String?;
    _provisioningUri = body['otpauth_uri'] as String?;
    _totpSecret = body['totp_secret'] as String?;
    _challengeToken = null;
    _accessToken = null;
    _email = body['email'] as String? ?? _email;
  }

  Future<String?> enableTwoFactor(String code) async {
    final setupToken = _setupToken;
    if (setupToken == null)
      return 'La configuration 2FA a expiré. Recommencez.';
    try {
      final response = await _client.post(
        _uri('/api/auth/2fa/enable'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'setup_token': setupToken, 'code': code}),
      );
      final body = _decode(response);
      if (response.statusCode != 200) {
        return _serverMessage(body, 'Code invalide ou expiré. Réessayez.');
      }
      _completeAuthentication(body);
      notifyListeners();
      return null;
    } catch (_) {
      return 'Impossible de joindre le serveur.';
    }
  }

  Future<String?> verifyPin(String code) async {
    final challenge = _challengeToken;
    if (challenge == null)
      return 'La demande de connexion a expiré. Reconnectez-vous.';
    try {
      final response = await _client.post(
        _uri('/api/auth/2fa/verify'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'challenge_token': challenge, 'code': code}),
      );
      final body = _decode(response);
      if (response.statusCode != 200) {
        return _serverMessage(body, 'Code incorrect ou expiré. Réessayez.');
      }
      _completeAuthentication(body);
      notifyListeners();
      return null;
    } catch (_) {
      return 'Impossible de joindre le serveur.';
    }
  }

  void _completeAuthentication(Map<String, dynamic> body) {
    _accessToken = body['access_token'] as String?;
    _email = body['email'] as String? ?? _email;
    _setupToken = null;
    _challengeToken = null;
    _provisioningUri = null;
    _totpSecret = null;
  }

  Future<void> logout() async {
    final token = _accessToken;
    if (token != null) {
      try {
        await _client.post(
          _uri('/api/auth/logout'),
          headers: {'Authorization': 'Bearer $token'},
        );
      } catch (_) {
        // La session locale est tout de même effacée si le serveur est arrêté.
      }
    }
    _clearState();
    notifyListeners();
  }

  void cancelPendingFlow() {
    _clearState();
    notifyListeners();
  }

  void _clearState() {
    _setupToken = null;
    _challengeToken = null;
    _provisioningUri = null;
    _totpSecret = null;
    _accessToken = null;
    _email = null;
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}

class NetworkDashboardApp extends ConsumerWidget {
  const NetworkDashboardApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      title: 'NetControl',
      theme: NetControlTheme.light,
      darkTheme: NetControlTheme.dark,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;
  bool _obscurePassword = true;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_emailController.text.trim().isEmpty ||
        _passwordController.text.isEmpty) {
      setState(() => _error = 'Veuillez remplir les deux champs.');
      return;
    }
    setState(() {
      _isLoading = true;
      _error = null;
    });
    final error = await ref
        .read(authControllerProvider)
        .login(_emailController.text, _passwordController.text);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AuthPageFrame(
      step: 'ÉTAPE 01 / 02',
      icon: Icons.lock_person_outlined,
      title: 'Bienvenue sur NetControl',
      subtitle: 'Connectez-vous avec votre compte pour accéder à votre espace sécurisé.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AuthFieldLabel('ADRESSE E-MAIL'),
          const SizedBox(height: 8),
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username, AutofillHints.email],
            decoration: authInputDecoration(
              context,
              hint: 'nom@exemple.com',
              icon: Icons.alternate_email_rounded,
            ),
          ),
          const SizedBox(height: 18),
          const AuthFieldLabel('MOT DE PASSE'),
          const SizedBox(height: 8),
          TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            autofillHints: const [AutofillHints.password],
            decoration:
                authInputDecoration(
                  context,
                  hint: 'Votre mot de passe',
                  icon: Icons.key_rounded,
                ).copyWith(
                  suffixIcon: IconButton(
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: context.netColors.muted,
                    ),
                  ),
                ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            AuthErrorMessage(_error!),
          ],
          const SizedBox(height: 24),
          AuthPrimaryButton(
            label: 'Se connecter',
            isLoading: _isLoading,
            onPressed: _submit,
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => context.go('/register'),
            child: const Text('Créer un nouveau compte'),
          ),
          const SizedBox(height: 4),
          Text(
            'La validation en deux étapes utilise une application Authenticator avec un code qui change toutes les 30 secondes.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 11,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}

class RegisterPage extends ConsumerStatefulWidget {
  const RegisterPage({super.key});

  @override
  ConsumerState<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends ConsumerState<RegisterPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _loading = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty || _confirmController.text.isEmpty) {
      setState(() => _error = 'Veuillez remplir tous les champs.');
      return;
    }
    if (password.length < 10) {
      setState(
        () => _error = 'Le mot de passe doit contenir au moins 10 caractères.',
      );
      return;
    }
    if (password != _confirmController.text) {
      setState(() => _error = 'Les mots de passe ne correspondent pas.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final error = await ref
        .read(authControllerProvider)
        .register(email, password);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AuthPageFrame(
      step: 'CRÉATION DE COMPTE',
      icon: Icons.person_add_alt_1_rounded,
      title: 'Créer votre compte',
      subtitle: 'Votre compte sera enregistré sur le serveur local. La configuration 2FA sera obligatoire.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AuthFieldLabel('ADRESSE E-MAIL'),
          const SizedBox(height: 8),
          TextField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: authInputDecoration(
              context,
              hint: 'nom@exemple.com',
              icon: Icons.alternate_email_rounded,
            ),
          ),
          const SizedBox(height: 16),
          const AuthFieldLabel('MOT DE PASSE (10 CARACTÈRES MINIMUM)'),
          const SizedBox(height: 8),
          TextField(
            controller: _passwordController,
            obscureText: _obscure,
            decoration:
                authInputDecoration(
                  context,
                  hint: 'Créer un mot de passe',
                  icon: Icons.key_rounded,
                ).copyWith(
                  suffixIcon: IconButton(
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
          ),
          const SizedBox(height: 16),
          const AuthFieldLabel('CONFIRMER LE MOT DE PASSE'),
          const SizedBox(height: 8),
          TextField(
            controller: _confirmController,
            obscureText: true,
            onSubmitted: (_) => _register(),
            decoration: authInputDecoration(
              context,
              hint: 'Répéter le mot de passe',
              icon: Icons.verified_user_outlined,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            AuthErrorMessage(_error!),
          ],
          const SizedBox(height: 22),
          AuthPrimaryButton(
            label: 'Créer le compte',
            isLoading: _loading,
            onPressed: _register,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => context.go('/login'),
            child: const Text('J’ai déjà un compte — Se connecter'),
          ),
        ],
      ),
    );
  }
}

class TwoFactorSetupPage extends ConsumerStatefulWidget {
  const TwoFactorSetupPage({super.key});

  @override
  ConsumerState<TwoFactorSetupPage> createState() => _TwoFactorSetupPageState();
}

class _TwoFactorSetupPageState extends ConsumerState<TwoFactorSetupPage> {
  final _codeController = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _activate() async {
    final code = _codeController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(
        () =>
            _error = 'Entrez le code à 6 chiffres affiché dans Authenticator.',
      );
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final error = await ref.read(authControllerProvider).enableTwoFactor(code);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final uri = auth.provisioningUri;
    return AuthPageFrame(
      step: 'CONFIGURATION 2FA',
      icon: Icons.qr_code_2_rounded,
      title: 'Activer la double authentification',
      subtitle: 'Scannez ce QR code avec Google Authenticator ou une application TOTP compatible.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (uri != null)
            Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: QrImageView(
                  data: uri,
                  size: 190,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
          const SizedBox(height: 14),
          Text(
            '1. Ouvrez Authenticator sur votre téléphone.\n2. Ajoutez un compte en scannant le QR code.\n3. Recopiez le code à 6 chiffres affiché.',
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 12,
              height: 1.6,
            ),
          ),
          if (auth.totpSecret != null) ...[
            const SizedBox(height: 12),
            const AuthFieldLabel(
              'CLÉ DE CONFIGURATION (SI LE QR NE FONCTIONNE PAS)',
            ),
            const SizedBox(height: 6),
            SelectableText(
              auth.totpSecret!,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.netColors.accent,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          ],
          const SizedBox(height: 18),
          const AuthFieldLabel('CODE ACTUEL DE L’APPLICATION'),
          const SizedBox(height: 8),
          TextField(
            controller: _codeController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 27,
              letterSpacing: 12,
              fontWeight: FontWeight.w700,
            ),
            decoration: authInputDecoration(
              context,
              hint: '••••••',
              icon: Icons.pin_outlined,
            ).copyWith(counterText: ''),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            AuthErrorMessage(_error!),
          ],
          const SizedBox(height: 18),
          AuthPrimaryButton(
            label: 'Activer la 2FA et continuer',
            isLoading: _loading,
            onPressed: _activate,
          ),
          TextButton(
            onPressed: () =>
                ref.read(authControllerProvider).cancelPendingFlow(),
            child: const Text('Annuler et revenir à la connexion'),
          ),
          Text(
            'Le code TOTP est renouvelé automatiquement toutes les 30 secondes. Ne partagez jamais votre clé secrète.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 10,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class TwoFactorPage extends ConsumerStatefulWidget {
  const TwoFactorPage({super.key});

  @override
  ConsumerState<TwoFactorPage> createState() => _TwoFactorPageState();
}

class _TwoFactorPageState extends ConsumerState<TwoFactorPage> {
  final _pinController = TextEditingController();
  String? _error;
  bool _loading = false;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      setState(() => _error = 'Le code doit contenir 6 chiffres.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final error = await ref.read(authControllerProvider).verifyPin(pin);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AuthPageFrame(
      step: 'ÉTAPE 02 / 02',
      icon: Icons.security_rounded,
      title: 'Vérification en deux étapes',
      subtitle: 'Ouvrez votre application Authenticator et saisissez le code actuel de NetControl.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AuthFieldLabel('CODE TOTP À 6 CHIFFRES'),
          const SizedBox(height: 8),
          TextField(
            controller: _pinController,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            maxLength: 6,
            onSubmitted: (_) => _verify(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 27,
              letterSpacing: 12,
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
            decoration: authInputDecoration(
              context,
              hint: '••••••',
              icon: Icons.pin_outlined,
            ).copyWith(counterText: ''),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            AuthErrorMessage(_error!),
          ],
          const SizedBox(height: 22),
          AuthPrimaryButton(
            label: 'Valider le code',
            isLoading: _loading,
            onPressed: _verify,
          ),
          const SizedBox(height: 10),
          Text(
            'Le code est différent à chaque période de 30 secondes. Vérifiez que l’heure de votre téléphone est automatique.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.netColors.muted,
              fontSize: 11,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => ref.read(authControllerProvider).logout(),
            icon: const Icon(Icons.arrow_back_rounded, size: 17),
            label: const Text('Retour à la connexion'),
            style: TextButton.styleFrom(
              foregroundColor: context.netColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

class AuthPageFrame extends StatelessWidget {
  final String step;
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget child;

  const AuthPageFrame({
    super.key,
    required this.step,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.7),
            radius: 1.25,
            colors: [context.netColors.heroStart, context.netColors.background],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 450),
                child: Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: context.netColors.surface.withValues(alpha: 0.97),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: context.netColors.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black38,
                        blurRadius: 36,
                        offset: Offset(0, 18),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: context.netColors.accent,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(
                              icon,
                              color: context.netColors.buttonText,
                              size: 23,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            'NetControl',
                            style: TextStyle(
                              color: context.netColors.text,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const Spacer(),
                          const ThemeModeToggle(),
                          Text(
                            step,
                            style: TextStyle(
                              color: context.netColors.accent,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 30),
                      Text(
                        title,
                        style: TextStyle(
                          color: context.netColors.text,
                          fontSize: 25,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 9),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: context.netColors.muted,
                          fontSize: 13,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 26),
                      child,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AuthFieldLabel extends StatelessWidget {
  final String text;
  const AuthFieldLabel(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: context.netColors.muted,
      fontSize: 10,
      fontWeight: FontWeight.w800,
      letterSpacing: 1,
    ),
  );
}

InputDecoration authInputDecoration(
  BuildContext context, {
  required String hint,
  required IconData icon,
}) {
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: context.netColors.muted, fontSize: 13),
    prefixIcon: Icon(icon, color: context.netColors.muted, size: 19),
    filled: true,
    fillColor: context.netColors.background,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: context.netColors.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: context.netColors.accent, width: 1.4),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: context.netColors.danger),
    ),
  );
}

class AuthPrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;
  final bool isLoading;
  const AuthPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
  });
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: FilledButton(
        onPressed: isLoading ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: context.netColors.accent,
          foregroundColor: context.netColors.buttonText,
          disabledBackgroundColor: context.netColors.accent.withValues(
            alpha: 0.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: isLoading
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: context.netColors.buttonText,
                ),
              )
            : Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
    );
  }
}

class AuthErrorMessage extends StatelessWidget {
  final String message;
  const AuthErrorMessage(this.message, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(
      color: context.netColors.danger.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: context.netColors.danger.withValues(alpha: 0.45),
      ),
    ),
    child: Row(
      children: [
        Icon(
          Icons.error_outline_rounded,
          color: context.netColors.danger,
          size: 17,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            style: TextStyle(color: context.netColors.text, fontSize: 12),
          ),
        ),
      ],
    ),
  );
}

class NetworkDashboardPage extends ConsumerWidget {
  const NetworkDashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authToken = ref.watch(authControllerProvider).accessToken ?? '';
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 1000;
            final isMobile = constraints.maxWidth < 620;

            if (isWide) {
              return Row(
                children: [
                  const SideNavigation(),
                  Expanded(
                    child: DashboardContent(
                      availableWidth: constraints.maxWidth - 232,
                      authToken: authToken,
                    ),
                  ),
                ],
              );
            }

            return Column(
              children: [
                CompactTopBar(isMobile: isMobile),
                Expanded(
                  child: DashboardContent(
                    availableWidth: constraints.maxWidth,
                    authToken: authToken,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class SideNavigation extends ConsumerWidget {
  const SideNavigation({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountEmail =
        ref.watch(authControllerProvider).email ?? 'Compte authentifié';
    final currentLocation = GoRouterState.of(context).matchedLocation;
    return Container(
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
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: context.netColors.accent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.hub_rounded,
                  color: context.netColors.buttonText,
                  size: 22,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  'NetControl',
                  style: TextStyle(
                    color: context.netColors.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
              const ThemeModeToggle(),
            ],
          ),
          const SizedBox(height: 42),
          const SmallLabel('ESPACE DE TRAVAIL'),
          const SizedBox(height: 14),
          NavItem(
            icon: Icons.grid_view_rounded,
            label: 'Vue générale',
            selected: currentLocation == '/',
            onTap: () => context.go('/'),
          ),
          const SizedBox(height: 18),
          const SmallLabel('OUTILS'),
          const SizedBox(height: 14),
          NavItem(
            icon: Icons.cloud_outlined,
            label: 'Météo',
            selected: currentLocation == '/weather',
            onTap: () => context.go('/weather'),
          ),
          const SizedBox(height: 7),
          NavItem(
            icon: Icons.shield_outlined,
            label: 'Audit sécurité',
            selected: currentLocation == '/security',
            onTap: () => context.go('/security'),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: context.netColors.surface,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: context.netColors.border),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: context.netColors.surfaceAlt,
                  child: Icon(
                    Icons.person,
                    color: context.netColors.accent,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Compte authentifié',
                        style: TextStyle(
                          color: context.netColors.text,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        accountEmail,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.netColors.muted,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const NavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        margin: const EdgeInsets.only(bottom: 7),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? context.netColors.accent.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: selected
                  ? context.netColors.accent
                  : context.netColors.muted,
            ),
            const SizedBox(width: 12),
            Text(
              label,
              style: TextStyle(
                color: selected
                    ? context.netColors.accent
                    : context.netColors.muted,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CompactTopBar extends StatelessWidget {
  final bool isMobile;

  const CompactTopBar({super.key, required this.isMobile});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isMobile ? 16 : 24,
        15,
        isMobile ? 16 : 24,
        12,
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: context.netColors.accent,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              Icons.hub_rounded,
              color: context.netColors.buttonText,
              size: 21,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            'NetControl',
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          const ThemeModeToggle(),
          IconButton(
            tooltip: 'Audit sécurité',
            onPressed: () => context.go('/security'),
            icon: Icon(Icons.shield_outlined, color: context.netColors.muted),
          ),
          IconButton(
            tooltip: 'Météo',
            onPressed: () => context.go('/weather'),
            icon: Icon(Icons.cloud_outlined, color: context.netColors.muted),
          ),
          const SizedBox(width: 3),
          CircleAvatar(
            radius: 17,
            backgroundColor: context.netColors.surfaceAlt,
            child: Icon(
              Icons.person,
              color: context.netColors.accent,
              size: 18,
            ),
          ),
        ],
      ),
    );
  }
}

class DashboardContent extends StatefulWidget {
  final double availableWidth;
  final String authToken;

  const DashboardContent({
    super.key,
    required this.availableWidth,
    required this.authToken,
  });

  @override
  State<DashboardContent> createState() => _DashboardContentState();
}

class _DashboardContentState extends State<DashboardContent> {
  static const String _apiUrl = 'http://127.0.0.1:8765/api/metrics';

  Timer? _pollTimer;
  bool _isConnected = false;
  String? _errorMessage;
  double? _cpuPercent;
  double? _ramPercent;
  double? _ramUsedGb;
  double? _ramTotalGb;
  double? _receiveKbps;
  double? _sendKbps;
  int? _apiLatencyMs;
  DateTime? _lastUpdated;

  final List<double> _cpuHistory = [];
  final List<double> _ramHistory = [];

  @override
  void initState() {
    super.initState();
    _fetchMetrics();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _fetchMetrics(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchMetrics() async {
    final stopwatch = Stopwatch()..start();

    try {
      final response = await http
          .get(
            Uri.parse(_apiUrl),
            headers: {'Authorization': 'Bearer ${widget.authToken}'},
          )
          .timeout(const Duration(seconds: 3));
      stopwatch.stop();

      if (response.statusCode != 200) {
        throw Exception('API HTTP ${response.statusCode}');
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      double readNumber(String key) => (data[key] as num).toDouble();

      final cpu = readNumber('cpu_percent').clamp(0.0, 100.0).toDouble();
      final ram = readNumber('ram_percent').clamp(0.0, 100.0).toDouble();
      final ramUsed = readNumber('ram_used_gb');
      final ramTotal = readNumber('ram_total_gb');
      final receive = readNumber('net_recv_kbps');
      final send = readNumber('net_sent_kbps');

      if (!mounted) return;
      setState(() {
        _isConnected = true;
        _errorMessage = null;
        _cpuPercent = cpu;
        _ramPercent = ram;
        _ramUsedGb = ramUsed;
        _ramTotalGb = ramTotal;
        _receiveKbps = receive;
        _sendKbps = send;
        _apiLatencyMs = stopwatch.elapsedMilliseconds;
        _lastUpdated = DateTime.now();

        _cpuHistory.add(cpu);
        _ramHistory.add(ram);
        if (_cpuHistory.length > 30) _cpuHistory.removeAt(0);
        if (_ramHistory.length > 30) _ramHistory.removeAt(0);
      });
    } catch (error) {
      stopwatch.stop();
      if (!mounted) return;
      setState(() {
        _isConnected = false;
        _errorMessage = error.toString();
      });
    }
  }

  String _formatPercent(double? value) =>
      value == null ? '--' : value.toStringAsFixed(1);

  String _formatTime(DateTime? value) {
    if (value == null) return 'En attente';
    final h = value.hour.toString().padLeft(2, '0');
    final m = value.minute.toString().padLeft(2, '0');
    final sec = value.second.toString().padLeft(2, '0');
    return '$h:$m:$sec';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = math.min(
          widget.availableWidth,
          constraints.maxWidth,
        );
        final isMobile = contentWidth < 620;
        final isTablet = contentWidth < 1000;

        final ramText = _ramUsedGb == null || _ramTotalGb == null
            ? '--'
            : '${_ramUsedGb!.toStringAsFixed(1)} / ${_ramTotalGb!.toStringAsFixed(1)} Go';

        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            isMobile ? 16 : 26,
            isMobile ? 12 : 22,
            isMobile ? 16 : 26,
            30,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1450),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PageHeading(isMobile: isMobile),
                  const SizedBox(height: 20),
                  AlertBanner(
                    isConnected: _isConnected,
                    errorMessage: _errorMessage,
                  ),
                  const SizedBox(height: 18),
                  ServerStatusCard(
                    isConnected: _isConnected,
                    cpuPercent: _cpuPercent,
                    ramText: ramText,
                    latencyMs: _apiLatencyMs,
                    lastUpdated: _lastUpdated,
                  ),
                  const SizedBox(height: 18),
                  MetricsGrid(
                    isConnected: _isConnected,
                    cpuPercent: _cpuPercent,
                    ramPercent: _ramPercent,
                    receiveKbps: _receiveKbps,
                    sendKbps: _sendKbps,
                    ramText: ramText,
                  ),
                  const SizedBox(height: 18),
                  if (!isTablet)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 2,
                          child: Column(
                            children: [
                              ChartsSection(
                                isMobile: false,
                                cpuValues: List<double>.of(_cpuHistory),
                                ramValues: List<double>.of(_ramHistory),
                                cpuCurrent: _formatPercent(_cpuPercent),
                                ramCurrent: _formatPercent(_ramPercent),
                              ),
                              const SizedBox(height: 18),
                              DevicesCard(isConnected: _isConnected),
                            ],
                          ),
                        ),
                        const SizedBox(width: 18),
                        Expanded(
                          child: ActivityCard(
                            isConnected: _isConnected,
                            lastUpdated: _formatTime(_lastUpdated),
                            latencyMs: _apiLatencyMs,
                          ),
                        ),
                      ],
                    )
                  else ...[
                    ChartsSection(
                      isMobile: isMobile,
                      cpuValues: List<double>.of(_cpuHistory),
                      ramValues: List<double>.of(_ramHistory),
                      cpuCurrent: _formatPercent(_cpuPercent),
                      ramCurrent: _formatPercent(_ramPercent),
                    ),
                    const SizedBox(height: 18),
                    DevicesCard(isConnected: _isConnected),
                    const SizedBox(height: 18),
                    ActivityCard(
                      isConnected: _isConnected,
                      lastUpdated: _formatTime(_lastUpdated),
                      latencyMs: _apiLatencyMs,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    'Source : Windows / psutil • Actualisation automatique toutes les 2 secondes',
                    style: TextStyle(
                      color: context.netColors.muted.withValues(alpha: 0.8),
                      fontSize: 9,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class PageHeading extends ConsumerWidget {
  final bool isMobile;

  const PageHeading({super.key, required this.isMobile});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Vue générale',
          style: TextStyle(
            color: context.netColors.text,
            fontSize: 25,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          'Surveillez les ressources de votre ordinateur en temps réel.',
          style: TextStyle(
            color: context.netColors.muted,
            fontSize: isMobile ? 12 : 13,
          ),
        ),
      ],
    );

    final dateIndicator = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.calendar_today_outlined,
          size: 14,
          color: context.netColors.muted,
        ),
        SizedBox(width: 7),
        Text(
          'Aujourd’hui',
          style: TextStyle(color: context.netColors.muted, fontSize: 12),
        ),
      ],
    );

    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dateIndicator,
        const SizedBox(width: 14),
        IconButton(
          tooltip: 'Déconnexion',
          onPressed: () => ref.read(authControllerProvider).logout(),
          style: IconButton.styleFrom(
            foregroundColor: context.netColors.muted,
            backgroundColor: context.netColors.surface,
            side: BorderSide(color: context.netColors.border),
          ),
          icon: const Icon(Icons.logout_rounded, size: 18),
        ),
      ],
    );

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [title, const SizedBox(height: 12), actions],
      );
    }

    return Row(
      children: [
        Expanded(child: title),
        actions,
      ],
    );
  }
}

class AlertBanner extends StatelessWidget {
  final bool isConnected;
  final String? errorMessage;

  const AlertBanner({
    super.key,
    required this.isConnected,
    required this.errorMessage,
  });

  @override
  Widget build(BuildContext context) {
    final color = isConnected
        ? context.netColors.accent
        : context.netColors.danger;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        border: Border.all(color: color.withValues(alpha: 0.30)),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          Icon(
            isConnected
                ? Icons.check_circle_outline_rounded
                : Icons.warning_amber_rounded,
            color: color,
            size: 21,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isConnected
                      ? 'Collecteur local connecté'
                      : 'Backend Python non connecté',
                  style: TextStyle(
                    color: context.netColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  isConnected
                      ? 'Les mesures CPU, RAM et réseau sont actualisées automatiquement.'
                      : 'Démarrez monitor_server.py puis actualisez cette page. ${errorMessage ?? ''}',
                  style: TextStyle(
                    color: context.netColors.muted,
                    fontSize: 11,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class ServerStatusCard extends StatelessWidget {
  final bool isConnected;
  final double? cpuPercent;
  final String ramText;
  final int? latencyMs;
  final DateTime? lastUpdated;

  const ServerStatusCard({
    super.key,
    required this.isConnected,
    required this.cpuPercent,
    required this.ramText,
    required this.latencyMs,
    required this.lastUpdated,
  });

  String _timeText() {
    if (lastUpdated == null) return 'En attente';
    final t = lastUpdated!;
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final statusColor = isConnected
        ? context.netColors.accent
        : context.netColors.danger;
    return Panel(
      padding: const EdgeInsets.all(17),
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
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Align(
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.computer_rounded,
                        color: context.netColors.accent,
                        size: 22,
                      ),
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.netColors.surface,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Ordinateur surveillé',
                      style: TextStyle(
                        color: context.netColors.text,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Collecteur local • 127.0.0.1:8765',
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              StatusPill(
                label: isConnected ? 'Connecté' : 'Hors ligne',
                color: statusColor,
              ),
            ],
          ),
          const SizedBox(height: 17),
          Divider(color: context.netColors.border, height: 1),
          const SizedBox(height: 14),
          Wrap(
            spacing: 22,
            runSpacing: 12,
            children: [
              ServerInfo(
                label: 'Utilisation CPU',
                value: cpuPercent == null
                    ? '--'
                    : '${cpuPercent!.toStringAsFixed(1)}%',
              ),
              ServerInfo(label: 'RAM utilisée', value: ramText),
              ServerInfo(
                label: 'Latence API locale',
                value: latencyMs == null ? '--' : '$latencyMs ms',
              ),
              ServerInfo(label: 'Dernière mesure', value: _timeText()),
            ],
          ),
        ],
      ),
    );
  }
}

class ServerInfo extends StatelessWidget {
  final String label;
  final String value;

  const ServerInfo({super.key, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 145,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(color: context.netColors.muted, fontSize: 10),
          ),
          const SizedBox(height: 5),
          Text(
            value,
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const StatusPill({super.key, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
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
  }
}

class MetricsGrid extends StatelessWidget {
  final bool isConnected;
  final double? cpuPercent;
  final double? ramPercent;
  final double? receiveKbps;
  final double? sendKbps;
  final String ramText;

  const MetricsGrid({
    super.key,
    required this.isConnected,
    required this.cpuPercent,
    required this.ramPercent,
    required this.receiveKbps,
    required this.sendKbps,
    required this.ramText,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 620;
        const gap = 12.0;
        final itemWidth = isMobile
            ? (constraints.maxWidth - gap) / 2
            : (constraints.maxWidth - gap * 3) / 4;
        String percent(double? value) =>
            value == null ? '--' : value.toStringAsFixed(1);
        String rate(double? value) =>
            value == null ? '--' : value.toStringAsFixed(1);
        final waitText = isConnected
            ? 'Mesure Windows en direct'
            : 'En attente du collecteur';

        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            SizedBox(
              width: itemWidth,
              child: MetricCard(
                title: 'Utilisation CPU',
                value: percent(cpuPercent),
                suffix: '%',
                detail: waitText,
                icon: Icons.memory_rounded,
                color: context.netColors.accent,
              ),
            ),
            SizedBox(
              width: itemWidth,
              child: MetricCard(
                title: 'Mémoire RAM',
                value: percent(ramPercent),
                suffix: '%',
                detail: ramText == '--'
                    ? 'En attente des données'
                    : '$ramText utilisés',
                icon: Icons.storage_rounded,
                color: context.netColors.blue,
              ),
            ),
            SizedBox(
              width: itemWidth,
              child: MetricCard(
                title: 'Débit entrant',
                value: rate(receiveKbps),
                suffix: ' KB/s',
                detail: 'Données reçues',
                icon: Icons.download_rounded,
                color: context.netColors.orange,
              ),
            ),
            SizedBox(
              width: itemWidth,
              child: MetricCard(
                title: 'Débit sortant',
                value: rate(sendKbps),
                suffix: ' KB/s',
                detail: 'Données envoyées',
                icon: Icons.upload_rounded,
                color: context.netColors.accent,
              ),
            ),
          ],
        );
      },
    );
  }
}

class MetricCard extends StatelessWidget {
  final String title;
  final String value;
  final String suffix;
  final String detail;
  final IconData icon;
  final Color color;

  const MetricCard({
    super.key,
    required this.title,
    required this.value,
    required this.suffix,
    required this.detail,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: color),
              const Spacer(),
            ],
          ),
          const SizedBox(height: 13),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.netColors.muted, fontSize: 10),
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: RichText(
              text: TextSpan(
                children: [
                  TextSpan(
                    text: value,
                    style: TextStyle(
                      color: context.netColors.text,
                      fontSize: 25,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text: suffix,
                    style: TextStyle(
                      color: context.netColors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontSize: 9),
          ),
        ],
      ),
    );
  }
}

class ChartsSection extends StatelessWidget {
  final bool isMobile;
  final List<double> cpuValues;
  final List<double> ramValues;
  final String cpuCurrent;
  final String ramCurrent;

  const ChartsSection({
    super.key,
    required this.isMobile,
    required this.cpuValues,
    required this.ramValues,
    required this.cpuCurrent,
    required this.ramCurrent,
  });

  @override
  Widget build(BuildContext context) {
    final cpuCard = ChartCard(
      title: 'Utilisation CPU',
      currentValue: cpuCurrent == '--' ? '--' : '$cpuCurrent%',
      subtitle: 'Charge processeur',
      values: cpuValues,
      color: context.netColors.accent,
    );
    final ramCard = ChartCard(
      title: 'Utilisation RAM',
      currentValue: ramCurrent == '--' ? '--' : '$ramCurrent%',
      subtitle: 'Mémoire utilisée',
      values: ramValues,
      color: context.netColors.blue,
    );

    if (isMobile) {
      return Column(children: [cpuCard, const SizedBox(height: 14), ramCard]);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: cpuCard),
        const SizedBox(width: 14),
        Expanded(child: ramCard),
      ],
    );
  }
}

class ChartCard extends StatelessWidget {
  final String title;
  final String currentValue;
  final String subtitle;
  final List<double> values;
  final Color color;

  const ChartCard({
    super.key,
    required this.title,
    required this.currentValue,
    required this.subtitle,
    required this.values,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: context.netColors.text,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                currentValue,
                style: TextStyle(
                  color: context.netColors.text,
                  fontSize: 25,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  subtitle,
                  style: TextStyle(
                    color: context.netColors.muted,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 15),
          SizedBox(
            height: 118,
            width: double.infinity,
            child: values.length < 2
                ? Center(
                    child: Text(
                      'Collecte des premières mesures…',
                      style: TextStyle(
                        color: context.netColors.muted,
                        fontSize: 10,
                      ),
                    ),
                  )
                : CustomPaint(
                    painter: LineChartPainter(
                      values: values,
                      color: color,
                      gridColor: context.netColors.border,
                    ),
                  ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Début collecte',
                style: TextStyle(color: context.netColors.muted, fontSize: 9),
              ),
              Text(
                'Maintenant',
                style: TextStyle(color: context.netColors.muted, fontSize: 9),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class LineChartPainter extends CustomPainter {
  final List<double> values;
  final Color color;
  final Color gridColor;

  LineChartPainter({
    required this.values,
    required this.color,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;

    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.75)
      ..strokeWidth = 1;

    for (var i = 0; i <= 3; i++) {
      final y = size.height * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final points = <Offset>[];
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final normalized = values[i].clamp(0, 100).toDouble() / 100.0;
      final y = size.height - normalized * (size.height - 8) - 4;
      points.add(Offset(x, y));
    }

    final linePath = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final previous = points[i - 1];
      final current = points[i];
      final controlPointX = (previous.dx + current.dx) / 2;
      linePath.cubicTo(
        controlPointX,
        previous.dy,
        controlPointX,
        current.dy,
        current.dx,
        current.dy,
      );
    }

    final fillPath = Path.from(linePath)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.01)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(fillPath, fillPaint);

    final linePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(linePath, linePaint);

    final lastPoint = points.last;
    canvas.drawCircle(lastPoint, 4.3, Paint()..color = color);
    canvas.drawCircle(
      lastPoint,
      7.5,
      Paint()
        ..color = color.withValues(alpha: 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(covariant LineChartPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.values != values;
  }
}

class DevicesCard extends StatelessWidget {
  final bool isConnected;

  const DevicesCard({super.key, required this.isConnected});

  @override
  Widget build(BuildContext context) {
    final state = isConnected ? 'Actif' : 'En attente';
    final stateColor = isConnected
        ? context.netColors.accent
        : context.netColors.danger;
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sources de mesure Windows',
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 13),
          DeviceRow(
            icon: Icons.memory_rounded,
            name: 'Processeur',
            address: 'Utilisation CPU via psutil',
            status: state,
            color: stateColor,
          ),
          Divider(color: context.netColors.border, height: 22),
          DeviceRow(
            icon: Icons.storage_rounded,
            name: 'Mémoire vive',
            address: 'RAM utilisée / RAM totale',
            status: state,
            color: stateColor,
          ),
          Divider(color: context.netColors.border, height: 22),
          DeviceRow(
            icon: Icons.wifi_rounded,
            name: 'Interfaces réseau',
            address: 'Octets reçus et envoyés',
            status: state,
            color: stateColor,
          ),
        ],
      ),
    );
  }
}

class DeviceRow extends StatelessWidget {
  final IconData icon;
  final String name;
  final String address;
  final String status;
  final Color color;

  const DeviceRow({
    super.key,
    required this.icon,
    required this.name,
    required this.address,
    required this.status,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: context.netColors.surfaceAlt,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: context.netColors.muted, size: 18),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.netColors.text, fontSize: 11),
              ),
              const SizedBox(height: 3),
              Text(
                address,
                style: TextStyle(color: context.netColors.muted, fontSize: 9),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        StatusPill(label: status, color: color),
      ],
    );
  }
}

class ActivityCard extends StatelessWidget {
  final bool isConnected;
  final String lastUpdated;
  final int? latencyMs;

  const ActivityCard({
    super.key,
    required this.isConnected,
    required this.lastUpdated,
    required this.latencyMs,
  });

  @override
  Widget build(BuildContext context) {
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'État de la surveillance',
            style: TextStyle(
              color: context.netColors.text,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 17),
          ActivityRow(
            icon: isConnected
                ? Icons.check_circle_outline_rounded
                : Icons.error_outline_rounded,
            color: isConnected
                ? context.netColors.accent
                : context.netColors.danger,
            title: isConnected
                ? 'API Python connectée'
                : 'API Python indisponible',
            time: 'http://127.0.0.1:8765',
          ),
          const SizedBox(height: 17),
          ActivityRow(
            icon: Icons.memory_rounded,
            color: context.netColors.accent,
            title: 'Lecture CPU avec psutil',
            time: 'Mesure du processeur Windows',
          ),
          const SizedBox(height: 17),
          ActivityRow(
            icon: Icons.storage_rounded,
            color: context.netColors.blue,
            title: 'Lecture RAM avec psutil',
            time: 'Mémoire utilisée et totale',
          ),
          const SizedBox(height: 17),
          ActivityRow(
            icon: Icons.update_rounded,
            color: context.netColors.orange,
            title: 'Dernière mise à jour : $lastUpdated',
            time: latencyMs == null
                ? 'Latence API : --'
                : 'Latence API : $latencyMs ms',
          ),
        ],
      ),
    );
  }
}

class ActivityRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String time;

  const ActivityRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.time,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 17),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(color: context.netColors.text, fontSize: 11),
              ),
              const SizedBox(height: 4),
              Text(
                time,
                style: TextStyle(color: context.netColors.muted, fontSize: 9),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;

  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: context.netColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.netColors.border, width: 1),
      ),
      child: child,
    );
  }
}

class SmallLabel extends StatelessWidget {
  final String text;

  const SmallLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: context.netColors.muted,
        fontSize: 9,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.1,
      ),
    );
  }
}
