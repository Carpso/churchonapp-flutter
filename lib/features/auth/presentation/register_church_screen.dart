import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:geolocator/geolocator.dart';
import 'package:church_on_app/core/utils/location_permission_helper.dart';
import 'package:geocoding/geocoding.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/providers/profile_provider.dart';
import '../../../core/services/tenant_service.dart';
import '../../../core/widgets/app_error_view.dart';
import '../../../core/services/code_generator_service.dart';
import '../../../core/utils/country_detection_util.dart';
import '../../../core/config/remote_config.dart';

class RegisterChurchScreen extends ConsumerStatefulWidget {
  /// Pre-fill values when the user came from a map pin ("Register This Church").
  /// Passing the tapped place's own name/address/coords means the new church is
  /// created AT that place instead of as a duplicate pin somewhere else.
  final String? initialName;
  final String? initialAddress;
  final double? initialLat;
  final double? initialLng;

  const RegisterChurchScreen({
    super.key,
    this.initialName,
    this.initialAddress,
    this.initialLat,
    this.initialLng,
  });

  @override
  ConsumerState<RegisterChurchScreen> createState() => _RegisterChurchScreenState();
}

/// Keeps what the visitor typed across the sign-in round trip.
///
/// The website lets anyone open the registration form, but a church is created
/// under an ACCOUNT. When an anonymous visitor submits, we send them to
/// /login or /signup with `redirect=/register-church`; this in-memory draft
/// restores their entries when the route is rebuilt afterwards.
class _RegisterDraft {
  static String? name;
  static String? address;
  static String? treasurerPhone;
  static String? role;
  static String? country;
  static double? lat;
  static double? lng;

  static bool get hasData =>
      (name != null && name!.isNotEmpty) || (address != null && address!.isNotEmpty);

  static void clear() {
    name = null;
    address = null;
    treasurerPhone = null;
    role = null;
    country = null;
    lat = null;
    lng = null;
  }
}

class _RegisterChurchScreenState extends ConsumerState<RegisterChurchScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _locationController = TextEditingController();
  final _treasurerPhoneController = TextEditingController();
  String _selectedRole = 'pastor'; // pastor or bishop
  bool _loading = false;
  double? _lat;
  double? _lng;
  String _detectedCountry = 'Zambia';
  bool _detectingLocation = false;
  String? _locationError;

  @override
  void initState() {
    super.initState();
    // Pre-fill from the tapped map place (if any).
    if (widget.initialName != null && widget.initialName!.trim().isNotEmpty) {
      _nameController.text = widget.initialName!.trim();
    }
    if (widget.initialAddress != null && widget.initialAddress!.trim().isNotEmpty) {
      _locationController.text = widget.initialAddress!.trim();
    }
    _lat = widget.initialLat;
    _lng = widget.initialLng;
    // Restore a draft saved before the sign-in redirect (website visitors).
    if (_RegisterDraft.hasData) {
      if (_nameController.text.isEmpty) _nameController.text = _RegisterDraft.name ?? '';
      if (_locationController.text.isEmpty) {
        _locationController.text = _RegisterDraft.address ?? '';
      }
      _treasurerPhoneController.text = _RegisterDraft.treasurerPhone ?? '';
      _selectedRole = _RegisterDraft.role ?? _selectedRole;
      _detectedCountry = _RegisterDraft.country ?? _detectedCountry;
      _lat ??= _RegisterDraft.lat;
      _lng ??= _RegisterDraft.lng;
    }
    _detectLocation();
  }

  Future<void> _detectLocation() async {
    // Don't overwrite coordinates that came from the tapped place — the church
    // must be created exactly where the user tapped.
    if (_lat != null && _lng != null) return;

    // Geolocator is unsupported on web and its web shim can throw a null-check
    // error instead of a clear exception. Skip it and tell the user how to
    // proceed (address text / map tap) rather than crashing into a catch all.
    if (kIsWeb) {
      if (mounted) {
        setState(() => _locationError =
            'Location unavailable on web — type the address or pick the location on the map.');
      }
      return;
    }

    if (mounted) {
      setState(() {
        _detectingLocation = true;
        _locationError = null;
      });
    }
    try {
      if (!kIsWeb && !await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          setState(() => _locationError =
              'Location is off — type the address or pick the location on the map.');
        }
        return;
      }
      // Prominent disclosure before requesting location (Google Play User Data policy).
      if (!mounted) return;
      final allowed = await LocationPermissionHelper.showDisclosureIfNeeded(
        context,
        purpose: 'detecting the church location on the map',
      );
      if (!allowed) {
        if (mounted) {
          setState(() => _locationError =
              'Location permission not granted — type the address or pick the location on the map.');
        }
        return;
      }

      // Null-safe: getLastKnownPosition may be null and getCurrentPosition can
      // surface a null position from the platform. Never force-unwrap.
      Position? pos = await Geolocator.getLastKnownPosition();
      if (pos != null &&
          DateTime.now().difference(pos.timestamp) > const Duration(minutes: 10)) {
        pos = null;
      }
      pos ??= await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 30),
        ),
      );
      final position = pos;

      String? country;
      try {
        final placemarks =
            await placemarkFromCoordinates(position.latitude, position.longitude);
        country = placemarks.isEmpty ? null : placemarks.first.country;
      } catch (geocodeErr) {
        debugPrint('Reverse geocode for country failed (non-fatal): $geocodeErr');
      }

      if (!mounted) return;
      setState(() {
        if (_lat == null || _lng == null) {
          _lat = position.latitude;
          _lng = position.longitude;
        }
        _detectedCountry = detectCountryFromPlacemark(country) ?? 'Zambia';
      });
    } catch (e) {
      debugPrint('Error detecting location: $e');
      if (mounted) {
        setState(() => _locationError =
            'Location unavailable — type the address or pick the location on the map.');
      }
    } finally {
      if (mounted) setState(() => _detectingLocation = false);
    }
  }

  Future<void> _handleRegistration() async {
    if (!_formKey.currentState!.validate()) return;

    // A church is created under an account. Anonymous website visitors used to
    // reach the end of this form and only then get "Please login first" - the
    // registration was never created. Ask for auth FIRST and come back here.
    final signedInUser = ref.read(authProvider).user;
    if (signedInUser == null) {
      _RegisterDraft.name = _nameController.text.trim();
      _RegisterDraft.address = _locationController.text.trim();
      _RegisterDraft.treasurerPhone = _treasurerPhoneController.text.trim();
      _RegisterDraft.role = _selectedRole;
      _RegisterDraft.country = _detectedCountry;
      _RegisterDraft.lat = _lat;
      _RegisterDraft.lng = _lng;
      await _showSignInRequiredDialog();
      return;
    }

    setState(() => _loading = true);
    try {
      final user = signedInUser;
      final slug = _nameController.text.toLowerCase().replaceAll(' ', '-').replaceAll(RegExp(r'[^a-z0-9-]'), '');
      final client = Supabase.instance.client;

      // Check for duplicate church name. `.limit(1)` (not maybeSingle): a name
      // shared by several churches made maybeSingle THROW, which surfaced as
      // the generic "Something went wrong" instead of the real dialog.
      final existing = await client
          .from('tenants')
          .select('id')
          .ilike('name', _nameController.text.trim())
          .limit(1);
      if ((existing as List).isNotEmpty) {
        if (mounted) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: const Icon(Icons.warning, color: Colors.orange, size: 40),
              content: const Text("This church is already registered"),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text("Cancel"),
                ),
                ElevatedButton(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    // Sign in to the existing church instead of blocking.
                    // (This used to push a NAMED route that does not exist.)
                    if (mounted) {
                      context.push('/login?redirect=${Uri.encodeComponent('/register-church')}');
                    }
                  },
                  child: const Text("Login"),
                ),
              ],
            ),
          );
        }
        return;
      }

      final tenantRes = await client.from('tenants').insert({
        'name': _nameController.text.trim(),
        'type': 'church',
        'country': _detectedCountry,
      }).select('id').single();
      final tenantId = tenantRes['id'] as String;

      await client.from('churches').insert({
        'id': tenantId,
        'name': _nameController.text.trim(),
        'address': _locationController.text.trim(),
        'country': _detectedCountry,
        'latitude': _lat,
        'longitude': _lng,
        'contact_phone': _treasurerPhoneController.text.trim(),
        'treasurer_phone': _treasurerPhoneController.text.trim(),
        'slug': slug,
        'tenant_id': tenantId,
        'is_verified': false,
        'subscription_ends_at': DateTime.now()
            .add(Duration(days: widgetRemoteConfig(ref).trialDurationDays))
            .toIso8601String(),
      });

      await client.from('profiles').update({
        'tenant_id': tenantId,
        'role': _selectedRole,
      }).eq('id', user.id);

      // Record the role assignment BEFORE the tenant is activated: setTenant()
      // re-derives the profile role from role_assignments (pastor in Tenant A
      // is not automatically pastor in Tenant B), so an approved assignment
      // must exist first — otherwise the fresh pastor/bishop role would be
      // wiped back to 'member' and the role_assignments insert (RLS-gated on
      // the caller already being a pastor/bishop) would fail afterwards.
      try {
        await client.from('role_assignments').insert({
          'user_id': user.id,
          'role_name': _selectedRole,
          'tenant_id': tenantId,
          'assigned_by': user.id,
          'status': 'approved',
          'created_at': DateTime.now().toIso8601String(),
        });
      } catch (e) {
        debugPrint('Role assignment audit insert failed: $e');
      }

      // Make the new church the user's active tenant so the app switches
      // straight to the home shell (router watches currentTenantProvider).
      try {
        final tenantService = ref.read(tenantServiceProvider);
        final newTenant = await tenantService.getTenantById(tenantId);
        if (newTenant != null) {
          await ref.read(currentTenantProvider.notifier).setTenant(newTenant);
        }
      } catch (e) {
        debugPrint('Tenant activation failed (best-effort): $e');
      }
      ref.invalidate(profileProvider);

      String? inviteCode;
      try {
        final codeGen = CodeGeneratorService(client);
        inviteCode = await codeGen.generateTenantCode(_detectedCountry);
        await codeGen.registerCode(
          codeType: 'tenant',
          codeValue: inviteCode,
          countryIso: CodeGeneratorService.countryToISO(_detectedCountry),
          userId: user.id,
          metadata: {'tenant_id': tenantId, 'church_name': _nameController.text.trim()},
        );
      } catch (e) {
        debugPrint('Invite code generation failed: $e');
      }

      if (mounted) {
        _RegisterDraft.clear();
        _showSuccessDialog(inviteCode: inviteCode);
      }
    } catch (e) {
      if (mounted) {
        showAppSnackBar(
          context,
          AppErrorView.friendlyMessage(e),
          status: AppStatus.error,
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Explains why an anonymous visitor cannot submit, and takes them to auth.
  /// The draft is restored when they come back to this route.
  Future<void> _showSignInRequiredDialog() async {
    final createAccount = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Sign in to register'),
        content: const Text(
            'Your church is created under your account, so we need to know who you are first. '
            'Your entries are kept — you will come back to this form.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('SIGN IN'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('CREATE ACCOUNT'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    final target = Uri.encodeComponent('/register-church');
    if (createAccount == true) {
      context.push('/signup?redirect=$target');
    } else if (createAccount == false) {
      context.push('/login?redirect=$target');
    }
  }

  void _showSuccessDialog({String? inviteCode}) {
    final roleFee = widgetRemoteConfig(ref).getDouble('onboarding_fee', 500);
    final fee = 'K${roleFee.toStringAsFixed(roleFee % 1 == 0 ? 0 : 2)}';
    final churchName = _nameController.text.trim();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        title: const Icon(LucideIcons.checkCircle, color: Colors.green, size: 60),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Registration Received!", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20)),
              const SizedBox(height: 15),
              Text(
                "You're on a 30-day FREE trial! After the trial a one-time onboarding fee of $fee is REQUIRED to keep $churchName active — it covers setup, verification and 30 days of Platinum. You can pay it by Mobile Money from your Home screen, or split it into installments.",
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Column(
                  children: [
                    const Text("Pay by Mobile Money (MTN / Airtel / Zamtel)",
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text(
                      "$fee · paid securely in the app",
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      "No cash or manual transfers. When the trial ends, open Home → "
                      "Pay Onboarding Fee. You'll get a PIN prompt on your phone and "
                      "your church activates automatically once it's confirmed.",
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              if (inviteCode != null) ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Column(
                    children: [
                      const Text("Share This Invite Code", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      const SizedBox(height: 8),
                      SelectableText(inviteCode, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, letterSpacing: 2)),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: () {
                            final link = "https://churchonapp.carpsosolutions.store/join?code=$inviteCode";
                            SharePlus.instance.share(
                              ShareParams(
                                text: "Join our church $churchName on Church On App!\n\nUse invite code: $inviteCode\nOr open: $link",
                              ),
                            );
                          },
                          icon: const Icon(LucideIcons.share2, size: 18),
                          label: const Text("Share Invite Link"),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Theme.of(context).colorScheme.onSurface,
                            foregroundColor: Theme.of(context).colorScheme.surface,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          Center(
            child: ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                // Explicitly land the new pastor/bishop on the app home shell —
                // a bare Navigator.pop left landing-screen entries stuck on
                // /register-church (nothing below the dialog to pop to).
                context.go('/');
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.onSurface,
                foregroundColor: Theme.of(context).colorScheme.surface,
                minimumSize: const Size(200, 50),
              ),
              child: const Text("UNDERSTOOD"),
            ),
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fee = widgetRemoteConfig(ref).getDouble('onboarding_fee', 500);
    final feeText = 'K ${fee.toStringAsFixed(fee % 1 == 0 ? 0 : 2)}';

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Register Your Church", style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(30),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text("Join Church On App", style: GoogleFonts.plusJakartaSans(fontSize: 28, fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              const Text("Empower your ministry with Zambia's leading church management suite.", style: TextStyle(color: Colors.grey)),
              const SizedBox(height: 40),
              
              const Text("I am registering as a:", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _buildRoleCard('pastor', 'Pastor', LucideIcons.user),
                  ),
                  const SizedBox(width: 15),
                  Expanded(
                    child: _buildRoleCard('bishop', 'Bishop', LucideIcons.crown),
                  ),
                ],
              ),
              const SizedBox(height: 30),
              
              _buildTextField(_nameController, "Church Name", LucideIcons.church),
              const SizedBox(height: 20),
              _buildTextField(_locationController, "Main Location / City", LucideIcons.mapPin),
              if (_detectingLocation)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 8),
                      Text("Detecting your location...", style: TextStyle(fontSize: 12)),
                    ],
                  ),
                )
              else if (_locationError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(LucideIcons.alertTriangle,
                          size: 14, color: Colors.orange),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _locationError!,
                          style: const TextStyle(fontSize: 12, color: Colors.orange),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              _buildTextField(_treasurerPhoneController, "Treasurer / Financial Phone #", LucideIcons.phone, keyboardType: TextInputType.phone),
              
              const SizedBox(height: 40),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    const Icon(LucideIcons.wallet, color: Colors.amber),
                    const SizedBox(width: 15),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text("Required Onboarding Fee", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        Text(
                          feeText,
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: Colors.amber),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 40),
              
              _loading 
                ? const Center(child: CircularProgressIndicator())
                : ElevatedButton(
                    onPressed: _handleRegistration,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.onSurface,
                      foregroundColor: Theme.of(context).colorScheme.surface,
                      minimumSize: const Size(double.infinity, 60),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    child: const Text("SUBMIT REGISTRATION", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
              const SizedBox(height: 20),
              const Center(
                child: Text(
                  "By submitting, you agree to our Terms of Service. Church approvals typically take 24-48 hours.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRoleCard(String role, String title, IconData icon) {
    final active = _selectedRole == role;
    return GestureDetector(
      onTap: () => setState(() => _selectedRole = role),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: active ? Theme.of(context).colorScheme.onSurface : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? Theme.of(context).colorScheme.onSurface : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.1),
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              color: active ? Theme.of(context).colorScheme.surface : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
              size: 30,
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: TextStyle(
                color: active ? Theme.of(context).colorScheme.surface : Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField(TextEditingController controller, String label, IconData icon, {TextInputType? keyboardType}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 5),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: TextFormField(
        controller: controller,
        keyboardType: keyboardType,
        textCapitalization: label.contains("Phone") || label.contains("Number") ? TextCapitalization.none : TextCapitalization.words,
        validator: (v) {
          if (v == null || v.trim().isEmpty) return 'Required';
          if (label == "Church Name" && v.trim().length < 2) return 'Min 2 characters';
          if (label == "Church Name" && v.trim().length > 60) return 'Max 60 characters';
          if (label == "Treasurer / Financial Phone #" && v.replaceAll(RegExp(r'\D'), '').length < 10) return 'Min 10 digits';
          return null;
        },
        decoration: InputDecoration(
          icon: Icon(icon, color: Colors.grey, size: 20),
          labelText: label,
          labelStyle: const TextStyle(fontSize: 14, color: Colors.grey),
          border: InputBorder.none,
        ),
      ),
    );
  }
}

