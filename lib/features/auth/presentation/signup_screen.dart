import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_error_view.dart';
import '../../profile/data/referral_service.dart';

class SignupScreen extends ConsumerStatefulWidget {
  const SignupScreen({super.key});

  @override
  ConsumerState<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends ConsumerState<SignupScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _referralController = TextEditingController();
  bool _isPasswordVisible = false;
  final _formKey = GlobalKey<FormState>();

  Future<void> _handleSignup() async {
    if (!_formKey.currentState!.validate()) return;
    try {
      await ref
          .read(authProvider.notifier)
          .signUp(
            _emailController.text.trim(),
            _passwordController.text.trim(),
            _nameController.text.trim(),
          );

      if (mounted) {
        final session = Supabase.instance.client.auth.currentSession;
        if (session == null) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (context) => AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(25),
              ),
              title: const Text("Success!"),
              content: const Text(
                "Your account has been created. Please check your email inbox to verify your account before logging in.",
              ),
              actions: [
                ElevatedButton(
                  onPressed: () => context.go('/login'),
                  child: const Text("GO TO LOGIN"),
                ),
              ],
            ),
          );
        } else {
          final referralCode = _referralController.text.trim();
          if (referralCode.isNotEmpty) {
            try {
              await ref
                  .read(referralServiceProvider)
                  .recordReferral(referralCode, session.user.id);
            } catch (e) {
              debugPrint("Referral recording failed (non-fatal): $e");
            }
          }

          if (mounted) {
            showAppSnackBar(
              context,
              "Account created successfully!",
              status: AppStatus.success,
            );
            // Return to where the visitor came from (e.g. /register-church
            // after filling the church form on the website) instead of home.
            final redirect =
                GoRouterState.of(context).uri.queryParameters['redirect'];
            final target = (redirect != null && redirect.isNotEmpty)
                ? Uri.decodeComponent(redirect)
                : '/';
            context.go(target.startsWith('/') ? target : '/');
          }
        }
      }
    } catch (e) {
      if (mounted) {
        showAppSnackBar(
          context,
          AppErrorView.friendlyMessage(e),
          status: AppStatus.error,
        );
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _referralController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.getTheme(null),
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          leading: IconButton(
            icon: Icon(
              LucideIcons.arrowLeft,
              color: Theme.of(context).colorScheme.onSurface,
            ),
            onPressed: () =>
                context.canPop() ? context.pop() : context.go('/landing'),
          ),
        ),
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(30.0),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Join Us",
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    "Create an account to start your journey with us.",
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 16),
                  ),
                  const SizedBox(height: 50),
                  _buildTextField(
                    controller: _nameController,
                    label: "Full Name",
                    icon: LucideIcons.user,
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Required';
                      if (v.trim().length < 2) return 'Min 2 characters';
                      return null;
                    },
                  ),
                  const SizedBox(height: 20),
                  _buildTextField(
                    controller: _emailController,
                    label: "Email Address",
                    icon: LucideIcons.mail,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Required';
                      if (!v.contains('@')) return 'Enter a valid email';
                      return null;
                    },
                  ),
                  const SizedBox(height: 20),
                  _buildTextField(
                    controller: _passwordController,
                    label: "Password",
                    icon: LucideIcons.lock,
                    isPassword: true,
                    autofillHints: const [AutofillHints.password],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Required';
                      if (v.length < 8) return 'Min 8 characters';
                      if (!RegExp(r'[A-Z]').hasMatch(v)) {
                        return 'Need an uppercase letter';
                      }
                      if (!RegExp(r'[0-9]').hasMatch(v)) return 'Need a digit';
                      if (!RegExp(r'[!@#$%^&*(),.?":{}|<>]').hasMatch(v)) {
                        return 'Need a special character';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 20),
                  _buildTextField(
                    controller: _referralController,
                    label: "Referral Code (Optional)",
                    icon: LucideIcons.gift,
                    validator: null,
                  ),
                  const SizedBox(height: 40),
                  ElevatedButton(
                    onPressed: _handleSignup,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).primaryColor,
                      foregroundColor: Theme.of(context).colorScheme.secondary,
                      minimumSize: const Size(double.infinity, 60),
                    ),
                    child: const Text(
                      "CREATE ACCOUNT",
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  const SizedBox(height: 30),
                  Center(
                    child: TextButton(
                      onPressed: () => context.canPop()
                          ? context.pop()
                          : context.go('/login'),
                      child: RichText(
                        text: TextSpan(
                          text: "Already have an account? ",
                          style: const TextStyle(color: Colors.grey),
                          children: [
                            TextSpan(
                              text: "Login",
                              style: TextStyle(
                                color: Theme.of(context).primaryColor,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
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

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    bool isPassword = false,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
    List<String>? autofillHints,
  }) {
    final isName = label.toLowerCase().contains('name');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 5),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.02),
            blurRadius: 10,
          ),
        ],
      ),
      child: TextFormField(
        controller: controller,
        obscureText: isPassword && !_isPasswordVisible,
        validator: validator,
        keyboardType: keyboardType,
        textCapitalization: isName
            ? TextCapitalization.words
            : TextCapitalization.none,
        autofillHints: autofillHints,
        decoration: InputDecoration(
          icon: Icon(icon, color: Theme.of(context).primaryColor, size: 20),
          labelText: label,
          labelStyle: const TextStyle(color: Colors.grey, fontSize: 14),
          border: InputBorder.none,
          suffixIcon: isPassword
              ? IconButton(
                  icon: Icon(
                    _isPasswordVisible ? LucideIcons.eye : LucideIcons.eyeOff,
                    color: Colors.grey,
                    size: 18,
                  ),
                  onPressed: () =>
                      setState(() => _isPasswordVisible = !_isPasswordVisible),
                )
              : null,
        ),
      ),
    );
  }
}
