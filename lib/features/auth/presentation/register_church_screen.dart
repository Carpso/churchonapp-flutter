import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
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
/// /login or /signup with `redirect=/register-church`; the draft restores their
/// entries when the route is rebuilt afterwards.
///
/// PERSISTED, not just in-memory: an OAuth sign-in (Google) does a full page
/// reload on web, which wipes static fields and lost the whole form.
class _RegisterDraft {
  static const _key = 'church_register_draft';
  static String? name;
  static String? address;
  static String? treasurerPhone;
  static String? role;
  static String? country;
  static double? lat;
  static double? lng;

  static bool get hasData =>
      (name != null && name!.isNotEmpty) || (address != null && address!.isNotEmpty);

  static Map<String, dynamic> get _asMap => {
        'name': name,
        'address': address,
        'treasurerPhone': treasurerPhone,
        'role': role,
        'country': country,
        'lat': lat,
        'lng': lng,
      };

  static void capture({
    required String name,
    required String address,
    required String treasurerPhone,
    required String role,
    required String country,
    double? lat,
    double? lng,
  }) {
    _RegisterDraft.name = name;
    _RegisterDraft.address = address;
    _RegisterDraft.treasurerPhone = treasurerPhone;
    _RegisterDraft.role = role;
    _RegisterDraft.country = country;
    _RegisterDraft.lat = lat;
    _RegisterDraft.lng = lng;
  }

  /// Survives a web reload (OAuth round trip).
  static Future<void> persist() async {
    if (!hasData) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(_asMap));
    } catch (_) {
      // Best effort - the in-memory draft still works on mobile.
    }
  }

  /// Restores a persisted draft into the static fields (once).
  static Future<bool> restore() async {
    if (hasData) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return false;
      final map = jsonDecode(raw);
      if (map is! Map) return false;
      name = map['name']?.toString();
      address = map['address']?.toString();
      treasurerPhone = map['treasurerPhone']?.toString();
      role = map['role']?.toString();
      country = map['country']?.toString();
      lat = (map['lat'] as num?)?.toDouble();
      lng = (map['lng'] as num?)?.toDouble();
      return hasData;
    } catch (_) {
      return false;
    }
  }

  static Future<void> clear() async {
    name = null;
    address = null;
    treasurerPhone = null;
    role = null;
    country = null;
    lat = null;
    lng = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
    } catch (_) {
      // nothing to clean up
    }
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
    _restoreDraftThenDetect();
  }

  /// Restores the draft (in-memory, or the PERSISTED one after a web OAuth
  /// reload) before detecting the location, so a restored pin is never
  /// overwritten by the device position.
  Future<void> _restoreDraftThenDetect() async {
    if (!_RegisterDraft.hasData) {
      await _RegisterDraft.restore();
    }
    if (mounted && _RegisterDraft.hasData) {
      setState(() {
        if (_nameController.text.isEmpty) {
          _nameController.text = _RegisterDraft.name ?? '';
        }
        if (_locationController.text.isEmpty) {
          _locationController.text = _RegisterDraft.address ?? '';
        }
        if ((_RegisterDraft.treasurerPhone ?? '').isNotEmpty) {
          _treasurerPhoneController.text = _RegisterDraft.treasurerPhone!;
        }
        _selectedRole = _RegisterDraft.role ?? _selectedRole;
        _detectedCountry = _RegisterDraft.country ?? _detectedCountry;
        _lat ??= _RegisterDraft.lat;
        _lng ??= _RegisterDraft.lng;
      });
    }
    await _detectLocation();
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
      Position? pos;
      if (!kIsWeb) {
        pos = await Geolocator.getLastKnownPosition();
        if (pos != null &&
            DateTime.now().difference(pos.timestamp) > const Duration(minutes: 10)) {
          pos = null;
        }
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
      _RegisterDraft.capture(
        name: _nameController.text.trim(),
        address: _locationController.text.trim(),
        treasurerPhone: _treasurerPhoneController.text.trim(),
        role: _selectedRole,
        country: _detectedCountry,
        lat: _lat,
        lng: _lng,
      );
      // Also persist: a Google sign-in reloads the page on web.
      await _RegisterDraft.persist();
      await _showSignInRequiredDialog();
      return;
    }

    setState(() => _loading = true);
    try {
      final user = signedInUser;
      final client = Supabase.instance.client;

      // ONE server transaction: tenant + church + creator role + the approved
      // role assignment (and an organisation for a bishop). The old client
      // sequence wrote the profile role, which the server's per-tenant role
      // derivation then reset to 'member' because its role_assignments insert
      // was RLS-denied for a brand-new account.
      final res = await client.rpc('register_church', params: {
        'p_name': _nameController.text.trim(),
        'p_address': _locationController.text.trim(),
        'p_country': _detectedCountry,
        'p_lat': _lat,
        'p_lng': _lng,
        'p_phone': _treasurerPhoneController.text.trim(),
        'p_role': _selectedRole,
      });
      final data = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      final tenantId = data['tenant_id']?.toString();
      if (tenantId == null || tenantId.isEmpty) {
        throw Exception('Registration could not be completed. Please try again.');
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
        await _RegisterDraft.clear();
        _showSuccessDialog(inviteCode: inviteCode);
      }
    } on PostgrestException catch (e) {
      if (!mounted) return;
      final msg = e.message.toLowerCase();
      if (msg.contains('church_name_taken')) {
        await _showNameTakenDialog();
      } else if (msg.contains('sign_in_required')) {
        await _showSignInRequiredDialog();
      } else if (msg.contains('church_name_too_short')) {
        showAppSnackBar(context, 'Please enter the full church name.',
            status: AppStatus.warning);
      } else {
        showAppSnackBar(context, AppErrorView.friendlyMessage(e),
            status: AppStatus.error);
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

  /// The name is already in the directory: never pretend it registered, and
  /// never send the visitor to "log in to that church" (you cannot log in to a
  /// church - you choose one).
  Future<void> _showNameTakenDialog() async {
    final signedIn = ref.read(authProvider).user != null;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Icon(Icons.info_outline, color: Colors.orange, size: 40),
        content: const Text(
            'A church with this name is already on Church On App.\n\n'
            'Use a different name, or open it from the church list if it is yours.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('rename'),
            child: const Text('USE ANOTHER NAME'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('open'),
            child: Text(signedIn ? 'MY CHURCHES' : 'SIGN IN'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      _nameController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _nameController.text.length,
      );
      return;
    }
    // The tenant picker is the one place that decides which church you are in.
    const target = '/select-church';
    if (signedIn) {
      context.go(target);
    } else {
      context.push('/login?redirect=${Uri.encodeComponent(target)}');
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
                "You're on a 14-day FREE trial! After the trial (or any time before it ends) a one-time onboarding fee of $fee unlocks 30 days of Gold — it covers setup, verification and onboarding. It is not mandatory, but without it $churchName stays on free Silver with the trial streaming minutes. Pay it by Mobile Money from your Home screen, in full or in installments.",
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

              const SizedBox(height: 20),
              // Terms note: the person registering is the church's pastor /
              // bishop of record, and the verified mark needs documents later.
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(LucideIcons.shieldCheck, size: 18, color: Theme.of(context).primaryColor),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        "By registering you confirm you are the pastor or bishop of this church. "
                        "Your church is created active and IN REVIEW, and is listed in the church "
                        "directory right away. The verified mark is granted after review - you will "
                        "be asked for supporting documents (registration certificate, ID and proof "
                        "of leadership) when you apply for verification. A church that turns out "
                        "not to be genuine is removed.",
                        style: TextStyle(fontSize: 11.5, height: 1.45),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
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

