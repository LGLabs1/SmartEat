import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smarteat/screens/login_screen.dart';
import 'package:smarteat/services/auth_provider.dart' as app_auth;
import 'package:smarteat/services/login_password_storage.dart';
import 'package:smarteat/theme.dart';

class _MemoryLoginPasswordStorage implements LoginPasswordStorage {
  String? password;

  @override
  Future<String?> readPassword() async => password;

  @override
  Future<void> savePassword(String value) async {
    password = value;
  }

  @override
  Future<void> clearPassword() async {
    password = null;
  }
}

class _FakeAuthProvider extends app_auth.AuthProvider {
  _FakeAuthProvider(this._loginHandler);

  final Future<void> Function(String email, String password) _loginHandler;

  @override
  Future<void> login(String email, String password) =>
      _loginHandler(email, password);
}

class _FakeFirebasePlatform extends FirebasePlatform {
  _FakeFirebasePlatform() {
    FirebasePlatform.instance = this;
  }

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    return _FakeFirebaseApp();
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) {
    return _FakeFirebaseApp();
  }

  @override
  List<FirebaseAppPlatform> get apps => [_FakeFirebaseApp()];
}

class _FakeFirebaseApp extends FirebaseAppPlatform {
  _FakeFirebaseApp()
      : super(
          defaultFirebaseAppName,
          const FirebaseOptions(
            apiKey: 'test',
            appId: 'test',
            messagingSenderId: 'test',
            projectId: 'test',
          ),
        );
}

class _FakeAuthPlatform extends FirebaseAuthPlatform {
  _FakeAuthPlatform() {
    FirebaseAuthPlatform.instance = this;
  }

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;

  @override
  FirebaseAuthPlatform setInitialValues({
    PigeonUserDetails? currentUser,
    String? languageCode,
  }) =>
      this;

  @override
  Stream<UserPlatform?> authStateChanges() => Stream<UserPlatform?>.value(null);

  @override
  Stream<UserPlatform?> idTokenChanges() => Stream<UserPlatform?>.value(null);

  @override
  Stream<UserPlatform?> userChanges() => Stream<UserPlatform?>.value(null);

  @override
  UserPlatform? get currentUser => null;
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    _FakeFirebasePlatform();
    _FakeAuthPlatform();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget buildLoginRouteApp({
    LoginPasswordStorage? passwordStorage,
  }) {
    final storage = passwordStorage ?? _MemoryLoginPasswordStorage();
    return MaterialApp(
      theme: AppTheme.lightTheme,
      routes: {
        '/': (_) => const Placeholder(key: Key('landing-route')),
        '/login': (_) => ChangeNotifierProvider(
              create: (_) => app_auth.AuthProvider(),
              child: LoginScreen(passwordStorage: storage),
            ),
      },
    );
  }

  Widget buildDirectLoginApp({
    LoginPasswordStorage? passwordStorage,
    app_auth.AuthProvider? authProvider,
  }) {
    final storage = passwordStorage ?? _MemoryLoginPasswordStorage();
    return MaterialApp(
      theme: AppTheme.lightTheme,
      initialRoute: '/login',
      routes: {
        '/': (_) => const Placeholder(key: Key('landing-route')),
        '/login': (_) => ChangeNotifierProvider(
              create: (_) => authProvider ?? app_auth.AuthProvider(),
              child: LoginScreen(passwordStorage: storage),
            ),
      },
    );
  }

  Future<void> setSurface(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> settleAuthUi(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('renders premium login controls', (tester) async {
    await setSurface(tester, const Size(1200, 900));
    await tester.pumpWidget(buildLoginRouteApp());
    await settleAuthUi(tester);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pushNamed('/login');
    await settleAuthUi(tester);

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byKey(const Key('login-welcome-panel')), findsOneWidget);
    expect(find.text('Welcome back to\nSmartEat.'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byKey(const Key('login-back-to-home')), findsOneWidget);
    expect(find.byKey(const Key('login-sign-in')), findsOneWidget);
    expect(find.byKey(const Key('login-create-account')), findsOneWidget);
    expect(find.byKey(const Key('login-forgot-password')), findsOneWidget);
    expect(find.text('Sign in to your workspace'), findsOneWidget);
  });

  testWidgets('restores saved email only and lets the user clear it',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'smarteat_remembered_email': 'owner@example.com',
    });
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(buildDirectLoginApp());
    await settleAuthUi(tester);

    final emailField = tester.widget<TextFormField>(
      find.byType(TextFormField).first,
    );
    final passwordField = tester.widget<TextFormField>(
      find.byType(TextFormField).last,
    );
    expect(emailField.controller?.text, 'owner@example.com');
    expect(passwordField.controller?.text, isEmpty);
    expect(find.byKey(const Key('login-remember-email')), findsOneWidget);

    final rememberEmail = find.byKey(const Key('login-remember-email'));
    await tester.ensureVisible(rememberEmail);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(rememberEmail);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('smarteat_remembered_email'), isNull);
  });

  testWidgets('restores a saved password and removes it when unchecked',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'smarteat_remembered_email': 'owner@example.com',
    });
    final storage = _MemoryLoginPasswordStorage()..password = 'stored-password';
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(buildDirectLoginApp(passwordStorage: storage));
    await settleAuthUi(tester);

    final passwordField = tester.widget<TextFormField>(
      find.byType(TextFormField).last,
    );
    expect(passwordField.controller?.text, 'stored-password');
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const Key('login-save-password')),
          )
          .value,
      isTrue,
    );

    final savePassword = find.byKey(const Key('login-save-password'));
    await tester.ensureVisible(savePassword);
    await tester.tap(savePassword);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(storage.password, isNull);
  });

  testWidgets('saves the password only after successful sign-in',
      (tester) async {
    final storage = _MemoryLoginPasswordStorage();
    final authProvider = _FakeAuthProvider((_, __) async {});
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(
      buildDirectLoginApp(
        passwordStorage: storage,
        authProvider: authProvider,
      ),
    );
    await settleAuthUi(tester);

    await tester.enterText(
      find.byType(TextFormField).first,
      'owner@example.com',
    );
    await tester.enterText(
      find.byType(TextFormField).last,
      'valid-password',
    );
    final savePassword = find.byKey(const Key('login-save-password'));
    await tester.ensureVisible(savePassword);
    await tester.tap(savePassword);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(storage.password, isNull);
    final signIn = find.byKey(const Key('login-sign-in'));
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await settleAuthUi(tester);

    expect(storage.password, 'valid-password');
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString('smarteat_remembered_email'),
      'owner@example.com',
    );
  });

  testWidgets('does not save the password after failed sign-in',
      (tester) async {
    final storage = _MemoryLoginPasswordStorage();
    final authProvider = _FakeAuthProvider((_, __) async {
      throw FirebaseAuthException(code: 'wrong-password');
    });
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(
      buildDirectLoginApp(
        passwordStorage: storage,
        authProvider: authProvider,
      ),
    );
    await settleAuthUi(tester);

    await tester.enterText(
      find.byType(TextFormField).first,
      'owner@example.com',
    );
    await tester.enterText(
      find.byType(TextFormField).last,
      'invalid-password',
    );
    final savePassword = find.byKey(const Key('login-save-password'));
    await tester.ensureVisible(savePassword);
    await tester.tap(savePassword);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final signIn = find.byKey(const Key('login-sign-in'));
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await settleAuthUi(tester);

    expect(storage.password, isNull);
  });

  testWidgets('back control pops to landing when login was pushed',
      (tester) async {
    await setSurface(tester, const Size(1200, 900));
    await tester.pumpWidget(buildLoginRouteApp());
    await settleAuthUi(tester);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pushNamed('/login');
    await settleAuthUi(tester);

    await tester.tap(find.byKey(const Key('login-back-to-home')));
    await settleAuthUi(tester);

    expect(find.byKey(const Key('landing-route')), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('back control opens landing when login is opened directly',
      (tester) async {
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(buildDirectLoginApp());
    await settleAuthUi(tester);

    await tester.tap(find.byKey(const Key('login-back-to-home')));
    await settleAuthUi(tester);

    expect(find.byKey(const Key('landing-route')), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('compact login layout renders without overflow', (tester) async {
    await setSurface(tester, const Size(390, 844));
    await tester.pumpWidget(buildDirectLoginApp());
    await settleAuthUi(tester);

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
