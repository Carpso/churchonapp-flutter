import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../../../core/services/expansion_service.dart';
import 'package:church_on_app/core/utils/responsive.dart';
import 'package:church_on_app/core/config/remote_config.dart';
import 'package:church_on_app/core/services/app_download.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:url_launcher/url_launcher.dart';
class LandingScreen extends ConsumerWidget {
  const LandingScreen({super.key});

  // Use the available desktop canvas instead of keeping the website at a
  // mobile-sized 1200px column. On phones the viewport still constrains this
  // to the available width, so the compact layout is unchanged.
  static const double _pageMaxWidth = 1440;

  Widget _pageWrap(Widget child, {EdgeInsetsGeometry? padding}) {
    return Responsive.wrap(
      child,
      maxWidth: _pageMaxWidth,
      padding: padding,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SingleChildScrollView(
        child: Column(
          children: [
            _buildStickyNav(context, ref),
            _buildHero(context, ref),
            _buildPartnersSection(context),
            _buildValueProp(context),
            _buildFeatures(context),
            _buildStats(context),
            _buildPricing(context, ref),
            _buildRegistrationBanner(context),
            _buildFooter(context, ref),
          ],
        ),
      ),
    );
  }

  /// COA can pause the public APK download (`set_app_download_visibility`).
  /// While it is off every download action on this page is hidden, and the
  /// gateway refuses downloads anyway, so there is no dead button.
  bool _downloadVisible(WidgetRef ref) {
    return ref.watch(appDownloadVisibilityProvider).value?.enabled ?? true;
  }

  String? _downloadPausedMessage(WidgetRef ref) {
    final v = ref.watch(appDownloadVisibilityProvider).value;
    if (v == null || v.enabled) return null;
    return v.message?.isNotEmpty == true
        ? v.message
        : 'The Android download is temporarily unavailable.';
  }

  Widget _buildStickyNav(BuildContext context, WidgetRef ref) {
    final compact = Responsive.isCompact(context);
    final horizontalPadding = Responsive.hPadding(context, maxWidth: _pageMaxWidth);
    // Four mixed-width actions left one orphaned button on narrow browsers.
    // Give them equal widths on compact screens so they form a clean 2x2 grid.
    final actionWidth = compact
        ? (MediaQuery.sizeOf(context).width - 2 * horizontalPadding - 10) / 2
        : null;

    Widget navAction(String label, VoidCallback onTap, {bool primary = false}) {
      return SizedBox(
        width: actionWidth,
        child: _buildSmallButton(label, onTap, isPrimary: primary),
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: horizontalPadding,
        vertical: 25,
      ),
      color: Colors.white,
      child: _pageWrap(
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 14,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFFDA03),
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Image.asset(
                      "assets/app_logo.png",
                      errorBuilder: (c, e, s) =>
                          const Icon(Icons.church, color: Colors.black),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  "Church On App",
                  style: GoogleFonts.plusJakartaSans(
                    fontWeight: FontWeight.w900,
                    fontSize: 22,
                    letterSpacing: -1,
                    color: const Color(0xFF1A1A1A),
                  ),
                ),
              ],
            ),
            SizedBox(
              width: compact ? double.infinity : null,
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: compact ? WrapAlignment.center : WrapAlignment.end,
                children: [
                  navAction("Create Account", () => context.go('/signup')),
                  navAction("Member Login", () => context.go('/login')),
                  navAction(
                    "Register Church",
                    () => context.go('/register-church'),
                    primary: true,
                  ),
                  if (_downloadVisible(ref))
                    navAction("Download App", () async {
                      final url = Uri.parse(
                        AppDownload.apk(source: 'landing-nav'),
                      );
                      if (await canLaunchUrl(url)) {
                        await launchUrl(
                          url,
                          mode: LaunchMode.externalApplication,
                        );
                      }
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHero(BuildContext context, WidgetRef ref) {
    final headline = Responsive.displayFont(context, 64, tablet: 48, phone: 34);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        top: Responsive.isCompact(context) ? 60 : 100,
        bottom: Responsive.isCompact(context) ? 60 : 80,
      ),
      child: _pageWrap(
        Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7E6),
                borderRadius: BorderRadius.circular(100),
                border: Border.all(
                  color: const Color(0xFFFFCC00).withValues(alpha: 0.3),
                ),
              ),
              child: const Text(
                "✨ CONNECTING CHURCHES THROUGH TECHNOLOGY",
                style: TextStyle(
                  color: Color(0xFFB8860B),
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1,
                ),
              ),
            ),
            const SizedBox(height: 30),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                "Connecting Churches\nThrough Technology.",
                textAlign: TextAlign.center,
                style: GoogleFonts.plusJakartaSans(
                  fontSize: headline,
                  height: 1.1,
                  fontWeight: FontWeight.w900,
                  color: const Color(0xFF1A1A1A),
                ),
              ),
            ),
            const SizedBox(height: 25),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700),
                  child: Text(
                    "From Lusaka to Harare, we're uniting churches with live streaming, "
                    "offline maps with turn-by-turn navigation, mobile-money giving, "
                    "an AI Bible study assistant, and deep community engagement — all in one app.",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.inter(
                      fontSize: Responsive.isCompact(context) ? 17 : 20,
                      color: Colors.black45,
                      height: 1.6,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 50),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 20,
              runSpacing: 16,
              children: [
                _buildBigButton(
                  context,
                  "Explore Churches",
                  () => context.go('/select-church'),
                ),
                _buildOutlineBigButton(
                  context,
                  "Register Church",
                  () => context.go('/register-church'),
                ),
                if (_downloadVisible(ref))
                  _buildOutlineBigButton(context, "Download Android App", () async {
                    final url = Uri.parse(
                      AppDownload.apk(source: 'landing-hero'),
                    );
                    if (await canLaunchUrl(url)) {
                      await launchUrl(url, mode: LaunchMode.externalApplication);
                    }
                  }),
                if (!_downloadVisible(ref))
                  _buildPausedNotice(context, ref),
              ],
            ),
            const SizedBox(height: 100),
            _buildPhoneMockup(context),
          ],
        ),
      ),
    );
  }

  /// Shown in place of the download button while COA has the public download
  /// switched off. Honest text from `public_download_message` when set.
  Widget _buildPausedNotice(BuildContext context, WidgetRef ref) {
    final message = _downloadPausedMessage(ref) ??
        'The Android download is temporarily unavailable.';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: Colors.amber.shade700.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.clock, size: 16, color: Colors.amber.shade900),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, color: Colors.amber.shade900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhoneMockup(BuildContext context) {    const appIcons = <(IconData, String, Color)>[
      (Icons.menu_book, 'Bible', Color(0xFF4CAF50)),
      (Icons.play_circle, 'Sermons', Color(0xFF2196F3)),
      (Icons.wallet, 'Give', Color(0xFFFF9800)),
      (Icons.calendar_today, 'Events', Color(0xFFE91E63)),
      (Icons.store, 'Market', Color(0xFF009688)),
      (Icons.quiz, 'Quiz', Color(0xFF3F51B5)),
      (Icons.directions_car, 'Ride', Color(0xFF673AB7)),
      (Icons.radio, 'Radio', Color(0xFFF44336)),
      (Icons.forum, 'Chat', Color(0xFF00BCD4)),
      (Icons.edit_note, 'Notes', Color(0xFF795548)),
      (Icons.videocam, 'Klips', Color(0xFF9C27B0)),
      (Icons.favorite, 'Prayer', Color(0xFFFF5722)),
    ];
    final phoneWidth = (MediaQuery.of(context).size.width * 0.8).clamp(
      280.0,
      340.0,
    );
    final phoneHeight = phoneWidth * 2.0;
    return Center(
      child: Container(
        width: phoneWidth,
        height: phoneHeight,
        decoration: BoxDecoration(
          color: const Color(0xFF1A1A1A),
          borderRadius: BorderRadius.circular(phoneWidth * 0.15),
          border: Border.all(color: Colors.white10, width: 8),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.3),
              blurRadius: 100,
              spreadRadius: 10,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(phoneWidth * 0.13),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(
                color: const Color(0xFF141414),
                child: Column(
                  children: [
                    const SizedBox(height: 34),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Text(
                        "Church On App",
                        style: GoogleFonts.plusJakartaSans(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Expanded(
                      child: GridView.builder(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 3,
                              mainAxisSpacing: 14,
                              crossAxisSpacing: 14,
                              childAspectRatio: 0.8,
                            ),
                        itemCount: appIcons.length,
                        itemBuilder: (context, i) {
                          return Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E1E1E),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.06),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.3),
                                  blurRadius: 6,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [
                                        appIcons[i].$3,
                                        appIcons[i].$3.withValues(alpha: 0.7),
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                    boxShadow: [
                                      BoxShadow(
                                        color: appIcons[i].$3.withValues(
                                          alpha: 0.4,
                                        ),
                                        blurRadius: 8,
                                        offset: const Offset(0, 3),
                                      ),
                                    ],
                                  ),
                                  child: Icon(
                                    appIcons[i].$1,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  appIcons[i].$2,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.8),
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Center(
                child: Container(
                  margin: const EdgeInsets.all(18),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 30,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFDA03),
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(
                                0xFFFFDA03,
                              ).withValues(alpha: 0.4),
                              blurRadius: 24,
                            ),
                          ],
                        ),
                        child: Image.asset(
                          "assets/app_logo.png",
                          width: 64,
                          height: 64,
                          errorBuilder: (c, e, s) =>
                              const Icon(Icons.church, size: 40),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        "Church On App",
                        style: GoogleFonts.plusJakartaSans(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        "Connecting Churches Through Technology",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          letterSpacing: 1.2,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPartnersSection(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 80),
      child: Column(
        children: [
          const Text(
            "JOINING FORCES ACROSS SOUTHERN AFRICA",
            style: TextStyle(
              letterSpacing: 3,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Colors.black26,
            ),
          ),
          const SizedBox(height: 40),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _partnerLogo("ZIMBABWE"),
                _partnerLogo("ZAMBIA"),
                _paymentLogo("assets/logo_airtel.png"),
                _paymentLogo("assets/logo_mtn.png"),
                _paymentLogo("assets/logo_zamtel.png"),
                _partnerLogo("RADIO"),
                _partnerLogo("CARPSO RIDE"),
                _partnerLogo("MOBILE MONEY"),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _partnerLogo(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: Text(
        text,
        style: GoogleFonts.plusJakartaSans(
          fontSize: 16,
          fontWeight: FontWeight.w900,
          color: Colors.black.withValues(alpha: 0.1),
          letterSpacing: 2,
        ),
      ),
    );
  }

  Widget _paymentLogo(String asset) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40),
      child: Image.asset(
        asset,
        height: 40,
        color: Colors.black.withValues(alpha: 0.1),
        errorBuilder: (c, e, s) => Container(),
      ),
    );
  }

  Widget _buildValueProp(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        vertical: Responsive.isCompact(context) ? 60 : 100,
      ),
      color: Colors.white,
      child: _pageWrap(
        LayoutBuilder(
          builder: (context, constraints) {
            final avail = constraints.maxWidth;
            final cols = avail >= 960 ? 3 : (avail >= 560 ? 2 : 1);
            final itemWidth = (avail - 32 * (cols - 1)) / cols;
            final itemPadding = Responsive.isCompact(context) ? 28.0 : 40.0;
            return Wrap(
              spacing: 32,
              runSpacing: 32,
              alignment: WrapAlignment.center,
              children: [
                _valueItem(
                  Icons.security,
                  "Security First",
                  "Your congregation's data is protected by enterprise-grade encryption.",
                  itemWidth,
                  itemPadding,
                ),
                _valueItem(
                  Icons.flash_on,
                  "Real-time Sync",
                  "Instant updates for sermons, events, and community chats.",
                  itemWidth,
                  itemPadding,
                ),
                _valueItem(
                  Icons.public,
                  "Borderless",
                  "Connect with members whether they are in the pews or abroad.",
                  itemWidth,
                  itemPadding,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _valueItem(
    IconData icon,
    String title,
    String desc,
    double width,
    double padding,
  ) {
    return Container(
      width: width,
      padding: EdgeInsets.all(padding),
      child: Column(
        children: [
          Icon(icon, size: 48, color: const Color(0xFFFFCC00)),
          const SizedBox(height: 25),
          Text(
            title,
            style: GoogleFonts.plusJakartaSans(
              fontWeight: FontWeight.bold,
              fontSize: 22,
            ),
          ),
          const SizedBox(height: 15),
          Text(
            desc,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.black45, height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _buildFeatures(BuildContext context) {
    final titleSize = Responsive.displayFont(
      context,
      48,
      tablet: 40,
      phone: 30,
    );
    return Container(
      padding: EdgeInsets.symmetric(
        vertical: Responsive.isCompact(context) ? 70 : 120,
        horizontal: Responsive.hPadding(context, maxWidth: _pageMaxWidth),
      ),
      child: _pageWrap(
        Column(
          children: [
            Text(
              "CHURCH OPERATING SYSTEM",
              style: TextStyle(
                letterSpacing: 2,
                color: const Color(0xFF7A5C00),
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              "Uniting the Faithful.",
              style: GoogleFonts.plusJakartaSans(
                fontSize: titleSize,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 15),
            Text(
              "Everything your church needs—in one digital ecosystem.",
              style: TextStyle(
                fontSize: Responsive.isCompact(context) ? 15 : 18,
                color: Colors.black45,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 80),
            LayoutBuilder(
              builder: (context, constraints) {
                final avail = constraints.maxWidth;
                final cols = avail >= 1100 ? 3 : (avail >= 660 ? 2 : 1);
                const gap = 24.0;
                final specs = <(IconData, String, String)>[
                  (Icons.menu_book, "Holy Bible",
                      "Read, study, and memorize Scripture with multiple translations, cross-references, parallel reading, and audio."),
                  (Icons.play_circle, "Live Streaming & Sermons",
                      "Stream a service live from a phone in seconds, with automatic replays in Sermons — no extra hardware."),
                  (Icons.wallet, "Digital Giving",
                      "Tithes, offerings, and live offering baskets via MTN, Airtel, and Zamtel mobile money — with instant church payouts."),
                  (Icons.calendar_today, "Events & Ticketing",
                      "Never miss a conference or fellowship again — with Ticketmaster-grade ticketing, QR check-in, and waitlists."),
                  (Icons.store, "Marketplace",
                      "Buy and sell within your church community — books, crafts, and more, with door-to-door Carpso delivery."),
                  (Icons.quiz, "Bible Quiz Engine",
                      "PvP duels, wagered matches, daily challenges, and church-vs-church tournaments with brackets and prizes."),
                  (Icons.navigation, "Offline Maps & Navigation",
                      "Turn-by-turn voice navigation on self-hosted maps of Zambia, Zimbabwe and six cities — working even with no signal."),
                  (Icons.auto_awesome, "Kael AI Assistant",
                      "Study Scripture with AI — verse explanations, chapter summaries, exegesis, and a quiz opponent that plays back."),
                  (Icons.directions_car, "Carpso Ride",
                      "Safe, affordable church commutes and deliveries with live driver tracking and proof of delivery."),
                  (Icons.radio, "Kingdom Radio",
                      "Broadcasting the Word 24/7 with worship music across the continent."),
                  (Icons.forum, "Church Social",
                      "Stories, Klips (short video), prayer walls, testimonies, follow friends, and pastor-led groups."),
                  (Icons.edit_note, "Notebook & Study",
                      "Sermon notes, personal journaling, and deep study tools for every book and chapter."),
                  (Icons.dashboard, "Church Micro-sites",
                      "Every branch gets its own digital home with a website builder and public church pages."),
                  (Icons.volunteer_activism, "Charity & Missions",
                      "Organize giving and track impact for those who need it most."),
                  (Icons.shield, "Bank-Grade Security",
                      "Server-verified payments, encrypted KYC, multi-factor auth, and full audit trails protect every kwacha."),
                ];
                final rows = <Widget>[];
                for (var i = 0; i < specs.length; i += cols) {
                  final chunk = specs.skip(i).take(cols).toList();
                  final isLast = i + cols >= specs.length;
                  rows.add(Padding(
                    padding: EdgeInsets.only(bottom: isLast ? 0 : gap),
                    // IntrinsicHeight + stretch keeps every card in a row the
                    // same height (ragged bottoms are the tell of a cheap grid).
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var j = 0; j < cols; j++) ...[
                            if (j > 0) const SizedBox(width: gap),
                            Expanded(
                              child: j < chunk.length
                                  ? _FeatureCard(
                                      icon: chunk[j].$1,
                                      title: chunk[j].$2,
                                      desc: chunk[j].$3,
                                    )
                                  : const SizedBox.shrink(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ));
                }
                return Column(children: rows);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStats(BuildContext context) {
    final dense = Responsive.isCompact(context);
    return Container(
      padding: EdgeInsets.symmetric(vertical: dense ? 60 : 100),
      child: _pageWrap(
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 24,
          runSpacing: 24,
          children: [
            _statItem("30+", "Churches & Growing", dense),
            _statItem("2", "Nations — Zambia & Zimbabwe", dense),
            _statItem("100+", "Features Built", dense),
          ],
        ),
      ),
    );
  }

  Widget _statItem(String val, String label, bool dense) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: dense ? 16 : 60),
      child: Column(
        children: [
          Text(
            val,
            style: GoogleFonts.plusJakartaSans(
              fontSize: dense ? 34 : 48,
              fontWeight: FontWeight.w900,
              color: const Color(0xFFFFDA03),
            ),
          ),
          Text(
            label,
            style: const TextStyle(
              color: Colors.black26,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPricing(BuildContext context, WidgetRef ref) {
    final titleSize = Responsive.displayFont(
      context,
      48,
      tablet: 40,
      phone: 30,
    );
    // Live plan pricing from platform_settings (synced with the admin
    // Subscription Pricing editor) so the landing page never shows stale
    // hardcoded amounts.
    final cfg = ref.watch(remoteConfigProvider).value;
    // Match the server-side K500 floor and the paywall: remote config may
    // raise the fee, but a stale/tampered value can never advertise less.
    final onboardingFee = (cfg?.getDouble('onboarding_fee', 500) ?? 500)
        .clamp(500, 1000000)
        .toDouble();
    final goldMonthly = cfg?.getDouble('gold_monthly_fee', 100) ?? 100;
    final platinumMonthly = cfg?.getDouble('platinum_monthly_fee', 500) ?? 500;
    final goldText = 'K${goldMonthly.toStringAsFixed(0)}/mo';
    final platinumText = 'K${platinumMonthly.toStringAsFixed(0)}/mo';
    final onboardingText = 'K${onboardingFee.toStringAsFixed(0)}';
    return Container(
      padding: EdgeInsets.symmetric(
        vertical: Responsive.isCompact(context) ? 70 : 120,
        horizontal: Responsive.hPadding(context, maxWidth: _pageMaxWidth),
      ),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: _pageWrap(
        Column(
          children: [
            Text(
              "CHURCH PROMO 🚀",
              style: TextStyle(
                letterSpacing: 2,
                color: const Color(0xFF7A5C00),
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              "Invest in Your Digital Future.",
              style: GoogleFonts.plusJakartaSans(
                fontSize: titleSize,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 80),
            LayoutBuilder(
              builder: (context, constraints) {
                final avail = constraints.maxWidth;
                final cols = avail >= 1000 ? 4 : (avail >= 640 ? 2 : 1);
                final cardWidth = (avail - 30 * (cols - 1)) / cols;
                return Wrap(
                  spacing: 30,
                  runSpacing: 30,
                  alignment: WrapAlignment.center,
                  children: [
                    _pricingCard(
                      "Churches",
                      goldText,
                      "$onboardingText one-time setup",
                      [
                        "14-day free trial",
                        "Gold $goldText • Platinum $platinumText",
                        "One-time $onboardingText onboarding fee after the trial",
                        "Digital Tithes & Offerings",
                      ],
                      isFeatured: true,
                      onTap: () => context.go('/register-church'),
                      width: cardWidth,
                    ),
                    _pricingCard(
                      "Bookshops",
                      "K0",
                      "onboarding",
                      [
                        "Digital Storefront",
                        "Inventory Management",
                        "Secure Payments",
                        "10% Commission",
                      ],
                      onTap: () => context.go('/signup'),
                      width: cardWidth,
                    ),
                    _pricingCard(
                      "Vendors",
                      "K0",
                      "onboarding",
                      [
                        "Sell Goods & Services",
                        "Integrated Delivery",
                        "Instant Payouts",
                        "10% Commission",
                      ],
                      onTap: () => context.go('/signup'),
                      width: cardWidth,
                    ),
                    _pricingCard(
                      "Drivers",
                      "K0",
                      "onboarding",
                      [
                        "Flexible Hours",
                        "In-App Navigation",
                        "Instant Payouts",
                        "10% Commission",
                      ],
                      onTap: () => context.go('/signup'),
                      width: cardWidth,
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _pricingCard(
    String title,
    String price,
    String period,
    List<String> features, {
    bool isFeatured = false,
    VoidCallback? onTap,
    double? width,
  }) {
    return Container(
      width: width ?? 280,
      padding: const EdgeInsets.all(35),
      decoration: BoxDecoration(
        color: isFeatured ? Colors.black : Colors.white.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(30),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 30,
            offset: const Offset(0, 15),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 18,
              color: isFeatured ? Colors.white : Colors.black,
            ),
          ),
          const SizedBox(height: 15),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                price,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 32,
                  height: 1.1,
                  color: isFeatured ? const Color(0xFFFFDA03) : Colors.black,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                period,
                style: TextStyle(
                  fontSize: 13,
                  color: isFeatured ? Colors.white70 : Colors.black45,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 30),
          ...features.map(
            (f) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Icon(
                    Icons.check_circle,
                    size: 16,
                    color: isFeatured ? const Color(0xFFFFDA03) : Colors.green,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      f,
                      style: TextStyle(
                        fontSize: 13,
                        color: isFeatured ? Colors.white70 : Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 30),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onTap,
              style: ElevatedButton.styleFrom(
                backgroundColor: isFeatured
                    ? const Color(0xFFFFDA03)
                    : Colors.black,
                foregroundColor: isFeatured ? Colors.black : Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 20),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
              child: const Text(
                "Get Started",
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRegistrationBanner(BuildContext context) {
    final dense = Responsive.isCompact(context);
    return _pageWrap(
      Container(
        margin: EdgeInsets.symmetric(vertical: dense ? 16 : 60),
        padding: EdgeInsets.all(dense ? 28 : 80),
        decoration: BoxDecoration(
          color: const Color(0xFFFFCC00),
          borderRadius: BorderRadius.circular(dense ? 28 : 50),
        ),
        child: Column(
          children: [
            Text(
              "Ready to digitalize your ministry?",
              textAlign: TextAlign.center,
              style: GoogleFonts.plusJakartaSans(
                fontSize: dense ? 24 : 36,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              "Join the fastest growing ecosystem today.",
              style: TextStyle(fontSize: 18, color: Colors.black54),
            ),
            const SizedBox(height: 40),
            ElevatedButton(
              onPressed: () => context.go('/register-church'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: dense ? 26 : 50,
                  vertical: dense ? 18 : 25,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
              child: Text(
                "REGISTER YOUR CHURCH NOW",
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, WidgetRef ref) {
    return Container(
      padding: EdgeInsets.only(
        top: 100,
        bottom: 40,
        left: Responsive.hPadding(context, maxWidth: _pageMaxWidth),
        right: Responsive.hPadding(context, maxWidth: _pageMaxWidth),
      ),
      color: const Color(0xFF1A1A1A),
      child: _pageWrap(
        Column(
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.start,
              runSpacing: 40,
              spacing: 60,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Image.asset(
                          "assets/app_logo.png",
                          height: 30,
                          errorBuilder: (c, e, s) =>
                              const Icon(Icons.church, color: Colors.white),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          "Church On App",
                          style: GoogleFonts.plusJakartaSans(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      "Connecting Churches Through Technology.",
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(height: 25),
                    _footerContact(Icons.phone, "+260 968 551 110"),
                    _footerContact(Icons.mail, "hello@churchonapp.carpsosolutions.store"),
                  ],
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.start,
                  runSpacing: 40,
                  spacing: 60,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _footerHeading("Features"),
                        _footerLink(
                          "Sermons & Teachings",
                          onTap: () => context.push('/sermons'),
                        ),
                        _footerLink(
                          "Events & Calendars",
                          onTap: () => context.push('/events'),
                        ),
                        _footerLink(
                          "Klips",
                          onTap: () => context.push('/kingdom-klips'),
                        ),
                        _footerLink(
                          "Bible Quiz",
                          onTap: () => context.push('/quiz'),
                        ),
                        _footerLink(
                          "Carpso Ride",
                          onTap: () => context.push('/ride'),
                        ),
                        _footerLink(
                          "Jobs Portal",
                          onTap: () => context.push('/jobs'),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _footerHeading("Resources"),
                        if (_downloadVisible(ref))
                          _footerLink(
                            "Download Android App",
                            onTap: () async {
                              final url = Uri.parse(
                                AppDownload.apk(source: 'landing-footer'),
                              );
                              if (await canLaunchUrl(url)) {
                                await launchUrl(
                                  url,
                                  mode: LaunchMode.externalApplication,
                                );
                              }
                            },
                          ),
                        _footerLink(
                          "Privacy Policy",
                          onTap: () => context.push('/privacy'),
                        ),
                        _footerLink(
                          "Terms of Service",
                          onTap: () => context.push('/terms'),
                        ),
                        _footerLink(
                          "About Us",
                          onTap: () => context.push('/about'),
                        ),
                        _footerLink(
                          "Support",
                          onTap: () => context.push('/support'),
                        ),
                        _footerLink(
                          "Contact Us",
                          onTap: () async {
                            final url = Uri.parse(
                              "mailto:hello@churchonapp.carpsosolutions.store",
                            );
                            if (await canLaunchUrl(url)) {
                              await launchUrl(
                                url,
                                mode: LaunchMode.inAppWebView,
                              );
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 40),
            Center(
              child: TextButton.icon(
                onPressed: () => _showExpansionDialog(context),
                icon: const Icon(Icons.add_location_alt, color: Colors.amber),
                label: const Text(
                  "Tell us which church to add next",
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
            const SizedBox(height: 40),
            const Divider(color: Colors.white12),
            const SizedBox(height: 20),
            Text(
              AppConstants.publicCreditLine,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.3),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footerContact(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Row(
        children: [
          Icon(icon, color: Colors.white24, size: 20),
          const SizedBox(width: 15),
          Text(text, style: const TextStyle(color: Colors.white70)),
        ],
      ),
    );
  }

  Widget _footerHeading(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.amber,
          fontSize: 13,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.5,
        ),
      ),
    );
  }

  Widget _footerLink(String text, {VoidCallback? onTap}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onTap: onTap,
        child: Text(
          text,
          style: const TextStyle(color: Colors.white60, fontSize: 13),
        ),
      ),
    );
  }

  Widget _buildSmallButton(
    String text,
    VoidCallback onTap, {
    bool isPrimary = false,
  }) {
    const radius = BorderRadius.all(Radius.circular(12));
    const padding = EdgeInsets.symmetric(horizontal: 20, vertical: 15);
    const textStyle = TextStyle(fontWeight: FontWeight.bold);

    // Transparent ElevatedButtons looked like plain, misaligned text links on
    // the website. Give secondary actions a real, consistent button boundary
    // and keep ONE yellow primary action (Register Church).
    if (!isPrimary) {
      return OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black,
          side: const BorderSide(color: Color(0xFFD8D8D8)),
          minimumSize: const Size(0, 48),
          shape: const RoundedRectangleBorder(borderRadius: radius),
          padding: padding,
        ),
        child: Text(text, style: textStyle),
      );
    }
    return ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFFFFDA03),
        foregroundColor: Colors.black,
        elevation: 0,
        minimumSize: const Size(0, 48),
        shape: const RoundedRectangleBorder(borderRadius: radius),
        padding: padding,
      ),
      child: Text(text, style: textStyle),
    );
  }

  Widget _buildBigButton(
    BuildContext context,
    String text,
    VoidCallback onTap,
  ) {
    return ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 25),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      child: Text(text, style: const TextStyle(fontWeight: FontWeight.bold)),
    );
  }

  Widget _buildOutlineBigButton(
    BuildContext context,
    String text,
    VoidCallback onTap,
  ) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.black,
        side: const BorderSide(color: Colors.black, width: 2),
        padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 25),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      child: Text(text, style: const TextStyle(fontWeight: FontWeight.bold)),
    );
  }

  void _showExpansionDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, child) {
          final churchCtrl = TextEditingController();
          final locCtrl = TextEditingController();
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
            ),
            title: const Text(
              "Join the Expansion",
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  "Don't see your church? Let us know and we'll prioritize bringing them online!",
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: churchCtrl,
                  decoration: InputDecoration(
                    labelText: "Church Name",
                    prefixIcon: const Icon(Icons.church),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ),
                ),
                const SizedBox(height: 15),
                TextField(
                  controller: locCtrl,
                  decoration: InputDecoration(
                    labelText: "Location (City/Country)",
                    prefixIcon: const Icon(Icons.map),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Later"),
              ),
              ElevatedButton(
                onPressed: () async {
                  if (churchCtrl.text.isNotEmpty) {
                    await ref
                        .read(expansionServiceProvider)
                        .trackChurchInterest(
                          churchName: churchCtrl.text,
                          location: locCtrl.text,
                        );
                    if (!context.mounted) return;
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text("Thanks! We've logged your interest."),
                      ),
                    );
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.black,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
                ),
                child: const Text("Notify Me"),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// A feature tile in the product grid.
///
/// Stateful only for the web hover lift: on a phone the card is static, on a
/// desktop browser it responds to the pointer (border warms, shadow deepens,
/// card rises 4px) the way a premium marketing site does. Equal heights across
/// a row come from the IntrinsicHeight + stretch Row that lays these out.
class _FeatureCard extends StatefulWidget {
  final IconData icon;
  final String title;
  final String desc;

  const _FeatureCard({
    required this.icon,
    required this.title,
    required this.desc,
  });

  @override
  State<_FeatureCard> createState() => _FeatureCardState();
}

class _FeatureCardState extends State<_FeatureCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final compact = Responsive.isCompact(context);
    const brand = Color(0xFFFFDA03);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, _hover ? -4 : 0, 0),
        padding: EdgeInsets.all(compact ? 24 : 30),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.white, Color(0xFFFFFBEC)],
          ),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(
            color: brand.withValues(alpha: _hover ? 0.9 : 0.32),
            width: _hover ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: _hover ? 0.10 : 0.04),
              blurRadius: _hover ? 36 : 22,
              offset: Offset(0, _hover ? 18 : 10),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [brand, Color(0xFFFFC400)],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: brand.withValues(alpha: 0.35),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Icon(
                    widget.icon,
                    color: const Color(0xFF1A1A1A),
                    size: 26,
                  ),
                ),
                const Spacer(),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: _hover
                        ? const Color(0xFF1A1A1A)
                        : const Color(0xFFF5EFD8),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.arrow_outward_rounded,
                    size: 17,
                    color: _hover ? brand : const Color(0xFF8A7A3A),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Text(
              widget.title,
              style: GoogleFonts.plusJakartaSans(
                fontWeight: FontWeight.w800,
                fontSize: compact ? 19 : 20,
                letterSpacing: -0.2,
                color: const Color(0xFF1A1A1A),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              widget.desc,
              style: const TextStyle(
                color: Color(0xFF5A5240),
                fontSize: 14.5,
                height: 1.55,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
