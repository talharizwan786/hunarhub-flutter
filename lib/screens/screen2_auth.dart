import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../theme/app_theme.dart';
import 'screen3_customer_home.dart';
import 'screen7_worker_dashboard.dart';

class AuthScreen extends StatefulWidget {
  final String initialRole;

  const AuthScreen({
    super.key,
    this.initialRole = 'customer',
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  static const List<String> _workerCategories = [
    'Electrician',
    'Plumber',
    'Carpenter',
    'AC Technician',
    'Tutor',
    'Painter',
  ];

  bool _isSignUp = false;
  bool _obscurePassword = true;
  bool _loading = false;
  bool _sendingReset = false;
  bool _googleInitialized = false;
  String _selectedCategory = 'Electrician';

  late final String _role;
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final normalized = widget.initialRole.trim().toLowerCase();
    _role = normalized == 'worker' ? 'worker' : 'customer';
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  String get _roleTitle {
    if (_role == 'worker') return 'Worker';
    return 'Customer';
  }

  String _formatRoleLabel(String role) {
    final r = role.trim().toLowerCase();
    if (r == 'worker') return 'Worker';
    if (r == 'customer') return 'Customer';
    return role;
  }

  void _navigateToRoleHome() {
    final Widget target = _role == 'worker'
        ? const WorkerDashboardScreen()
        : const CustomerHomeScreen();

    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => target),
      (_) => false,
    );
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: AppColors.danger,
      ),
    );
  }

  /// Pre-auth check by email (safe against unauthenticated Firestore rules).
  Future<bool> _isEmailAllowedForSelectedRole(String rawEmail) async {
    final email = rawEmail.trim().toLowerCase();
    if (email.isEmpty) return false;

    try {
      final existingUsers = await FirebaseFirestore.instance
          .collection('users')
          .where('email', isEqualTo: email)
          .limit(1)
          .get();

      if (existingUsers.docs.isNotEmpty) {
        final data = existingUsers.docs.first.data();
        if (data['isBlocked'] == true) {
          _showError('This account has been blocked.');
          return false;
        }

        final storedRole =
            ((data['role'] as String?) ?? '').trim().toLowerCase();

        if (storedRole.isNotEmpty && storedRole != _role) {
          final existingLabel = _formatRoleLabel(storedRole);
          _showError(
            'Access Denied: $email is registered as $existingLabel. You cannot log in as $_roleTitle.',
          );
          return false;
        }
      }

      if (!_isSignUp && _role == 'worker') {
        final existingWorkers = await FirebaseFirestore.instance
            .collection('workers')
            .where('email', isEqualTo: email)
            .limit(1)
            .get();

        if (existingWorkers.docs.isEmpty && existingUsers.docs.isEmpty) {
          _showError(
            'Access Denied: No Worker account found for $email.',
          );
          return false;
        }
      }
    } catch (_) {
      // If unauthenticated read is blocked by Firestore rules, post-auth check still runs.
    }

    return true;
  }

  /// Post-auth strict verification (runs when user is authenticated).
  Future<bool> _validateOrPersistRoleForUser(User user) async {
    final email = (user.email ?? _emailCtrl.text.trim()).trim().toLowerCase();
    final displayName =
        (user.displayName != null && user.displayName!.trim().isNotEmpty)
            ? user.displayName!.trim()
            : (email.contains('@')
                ? email.split('@').first.replaceAll('.', ' ')
                : _roleTitle);

    final userDocRef =
        FirebaseFirestore.instance.collection('users').doc(user.uid);
    final existingSnap = await userDocRef.get();
    final existingData = existingSnap.data() ?? const <String, dynamic>{};
    final existingRole =
        ((existingData['role'] as String?) ?? '').trim().toLowerCase();

    if (existingData['isBlocked'] == true) {
      _showError('This account has been blocked.');
      return false;
    }

    if (existingRole.isNotEmpty && existingRole != _role) {
      final existingLabel = _formatRoleLabel(existingRole);
      _showError(
        'Access Denied: This email is registered as $existingLabel, not $_roleTitle.',
      );
      return false;
    }

    if (!_isSignUp && _role == 'worker') {
      final workerDoc = await FirebaseFirestore.instance
          .collection('workers')
          .doc(user.uid)
          .get();
      if (!workerDoc.exists && existingRole != 'worker') {
        _showError(
          'Access Denied: No Worker account found for this email.',
        );
        return false;
      }
    }

    final Map<String, dynamic> userPayload = {
      'uid': user.uid,
      'email': email,
      'name': displayName,
      'photoUrl': user.photoURL ?? existingData['photoUrl'] ?? '',
      'role': _role,
      'isBlocked': false,
      'updatedAt': FieldValue.serverTimestamp(),
    };

    if (_role == 'worker') {
      final existingCategory =
          ((existingData['category'] as String?) ?? '').trim();
      final categoryToSave =
          (_isSignUp || existingCategory.isEmpty)
              ? _selectedCategory
              : existingCategory;
      userPayload['category'] = categoryToSave;

      await FirebaseFirestore.instance
          .collection('workers')
          .doc(user.uid)
          .set({
        'uid': user.uid,
        'email': email,
        'name': displayName,
        'category': categoryToSave,
        'isOnline': existingData['isOnline'] ?? true,
        'isAvailable': existingData['isAvailable'] ?? true,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }

    await userDocRef.set(userPayload, SetOptions(merge: true));
    return true;
  }

  Future<void> _signInWithGoogle() async {
    if (_loading) return;
    setState(() => _loading = true);

    try {
      final UserCredential userCred;

      if (kIsWeb) {
        final googleProvider = GoogleAuthProvider();
        googleProvider.setCustomParameters({'prompt': 'select_account'});
        userCred =
            await FirebaseAuth.instance.signInWithPopup(googleProvider);
      } else {
        if (!_googleInitialized) {
          await GoogleSignIn.instance.initialize();
          _googleInitialized = true;
        }
        final GoogleSignInAccount googleUser =
            await GoogleSignIn.instance.authenticate();
        final String? idToken = googleUser.authentication.idToken;
        if (idToken == null) {
          throw FirebaseAuthException(
            code: 'missing-id-token',
            message: 'Could not retrieve Google ID token.',
          );
        }
        final credential = GoogleAuthProvider.credential(idToken: idToken);
        userCred =
            await FirebaseAuth.instance.signInWithCredential(credential);
      }

      if (userCred.user != null) {
        final allowed = await _validateOrPersistRoleForUser(userCred.user!);
        if (!allowed) return;
      }

      if (!mounted) return;
      _navigateToRoleHome();
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      if (e.code == 'popup-closed-by-user' || e.code == 'canceled') {
        return;
      }
      _showError(e.message ?? 'Google sign-in failed (${e.code}).');
    } catch (e) {
      if (!mounted) return;
      final errText = e.toString();
      if (errText.contains('canceled') || errText.contains('cancelled')) {
        return;
      }
      _showError('Google sign-in error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submitAuth() async {
    final email = _emailCtrl.text.trim().toLowerCase();
    final pass = _passwordCtrl.text.trim();

    if (email.isEmpty || pass.isEmpty) {
      _showError('Please enter both email and password.');
      return;
    }

    setState(() => _loading = true);
    try {
      final preCheckAllowed = await _isEmailAllowedForSelectedRole(email);
      if (!preCheckAllowed) return;

      final UserCredential cred;
      if (_isSignUp) {
        cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: email,
          password: pass,
        );
      } else {
        cred = await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email,
          password: pass,
        );
      }

      if (cred.user != null) {
        final allowed = await _validateOrPersistRoleForUser(cred.user!);
        if (!allowed) return;
      }

      if (!mounted) return;
      _navigateToRoleHome();
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      String message = e.message ?? 'Authentication failed.';
      if (e.code == 'user-not-found') {
        message = 'No account found with this email. Switch to Sign Up first.';
      } else if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
        message = 'Incorrect email or password.';
      } else if (e.code == 'email-already-in-use') {
        message = 'This email is already registered. Try logging in.';
      } else if (e.code == 'weak-password') {
        message = 'Password should be at least 6 characters.';
      }
      _showError(message);
    } catch (e) {
      if (!mounted) return;
      _showError('Error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _forgotPassword() async {
    final email = _emailCtrl.text.trim();

    if (email.isEmpty || !email.contains('@')) {
      _showError('Please enter your registered email address first.');
      return;
    }

    setState(() => _sendingReset = true);
    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Password reset email sent to $email. Check your Inbox or Spam folder.',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      String msg = e.message ?? 'Could not send reset email.';
      if (e.code == 'user-not-found') {
        msg = 'No registered account found for $email.';
      } else if (e.code == 'invalid-email') {
        msg = 'Please enter a valid email address.';
      }
      _showError(msg);
    } catch (e) {
      if (!mounted) return;
      _showError('Error: $e');
    } finally {
      if (mounted) setState(() => _sendingReset = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: ResponsiveContainer(
            maxWidth: 460,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        style: IconButton.styleFrom(
                          side: const BorderSide(color: AppColors.border),
                        ),
                        icon: const Icon(Icons.arrow_back, size: 20),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: const Icon(
                          Icons.handyman,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'HunarHub',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    _isSignUp
                        ? 'Create $_roleTitle Account'
                        : '$_roleTitle Login',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _isSignUp
                        ? 'Register a new $_roleTitle account in Wah Cantt.'
                        : 'Sign in to your $_roleTitle account in Wah Cantt.',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setState(() => _isSignUp = false),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: !_isSignUp
                                    ? AppColors.primary
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Login',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: !_isSignUp
                                      ? Colors.white
                                      : AppColors.textDark,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            onTap: () => setState(() => _isSignUp = true),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: _isSignUp
                                    ? AppColors.primary
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Sign Up',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: _isSignUp
                                      ? Colors.white
                                      : AppColors.textDark,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_role == 'worker' && _isSignUp) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Primary Trade / Category',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<String>(
                      initialValue: _selectedCategory,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.work_outline, size: 20),
                      ),
                      items: _workerCategories
                          .map(
                            (cat) => DropdownMenuItem(
                              value: cat,
                              child: Text(cat),
                            ),
                          )
                          .toList(),
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _selectedCategory = val);
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: 18),
                  const Text(
                    'Email Address',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      hintText: 'example@gmail.com',
                      prefixIcon: Icon(Icons.mail_outline, size: 20),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Password',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark,
                        ),
                      ),
                      GestureDetector(
                        onTap: _sendingReset ? null : _forgotPassword,
                        child: Text(
                          _sendingReset ? 'Sending...' : 'Forgot Password?',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      hintText: 'Enter your password',
                      prefixIcon: const Icon(Icons.lock_outline, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: () => setState(
                          () => _obscurePassword = !_obscurePassword,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      onPressed: _loading ? null : _submitAuth,
                      child: _loading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              _isSignUp
                                  ? 'Create $_roleTitle Account'
                                  : 'Login as $_roleTitle',
                            ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Row(
                    children: [
                      Expanded(child: Divider()),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          'or',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                      Expanded(child: Divider()),
                    ],
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _loading ? null : _signInWithGoogle,
                      icon: const Text(
                        'G',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: AppColors.primary,
                          fontSize: 16,
                        ),
                      ),
                      label: Text(
                        'Continue with Google as $_roleTitle',
                        style: const TextStyle(color: AppColors.textDark),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        "Don't have an account? ",
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(() => _isSignUp = !_isSignUp),
                        child: Text(
                          _isSignUp ? 'Login' : 'Create Account',
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'By continuing, you agree to HunarHub Terms & Conditions.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}