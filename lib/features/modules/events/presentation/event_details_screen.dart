import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';
import 'package:church_on_app/features/finance/presentation/lipila_payment_gateway.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/features/finance/data/finance_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/premium_confirmation_sheet.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/core/config/fee_config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/features/events/data/event_ticketing_service.dart';
import 'package:church_on_app/features/events/data/event_stream_service.dart';
import 'package:church_on_app/features/modules/events/presentation/buy_ticket_screen.dart';
import 'package:church_on_app/features/modules/events/presentation/ticket_tier_manager_screen.dart';
import 'event_host_dashboard.dart';

class EventDetailsScreen extends ConsumerStatefulWidget {
  final Map<String, dynamic> event;
  const EventDetailsScreen({super.key, required this.event});

  @override
  ConsumerState<EventDetailsScreen> createState() => _EventDetailsScreenState();
}

class _EventDetailsScreenState extends ConsumerState<EventDetailsScreen> {
  bool _isPurchasing = false;

  @override
  Widget build(BuildContext context) {
    final priceText = widget.event['price']?.toString() ?? '';
    final price = double.tryParse(priceText) ?? 0;
    bool isFree = price <= 0;
    final currentUser = Supabase.instance.client.auth.currentUser;
    final event = widget.event;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 300,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              background: AppImage(
                (event['cover'] != null && (event['cover'] as String?)?.isNotEmpty == true)
                    ? event['cover']
                    : "",
                fit: BoxFit.cover,
              ),
            ),
            actions: [
              IconButton(
                icon: const Icon(LucideIcons.sparkles, color: Colors.amber),
                tooltip: 'Ask Kael',
                onPressed: () {
                  final speakers = (event['speakers'] as String?)?.trim();
                  showKaelExplainSheet(
                    context,
                    action: 'summary',
                    title: 'Kael suggests discussion points',
                    prompt:
                        'Suggest 4 thoughtful discussion points or reflection questions for a church event titled "${event['title']}" (${event['type'] ?? 'Event'})'
                        '${speakers != null && speakers.isNotEmpty ? ' featuring $speakers' : ''}. '
                        'Keep them warm, biblical and practical for a small-group setting.',
                  );
                },
              ),
              IconButton(
                icon: const Icon(LucideIcons.scanLine),
                tooltip: 'Scan Tickets',
                onPressed: () {
                  final eventId = event['id']?.toString() ?? '';
                  if (eventId.isNotEmpty) {
                    context.push('/events/ticket-scanner/$eventId', extra: event['title']?.toString() ?? 'Event');
                  }
                },
              ),
              IconButton(
                icon: const Icon(LucideIcons.share2), 
                onPressed: () {
                  SharePlus.instance.share(ShareParams(
                    text: "Join us at ${event['title'] ?? 'this event'}! Location: ${event['location'] ?? 'TBA'}, Date: ${event['date'] ?? 'TBA'}. Details: https://churchonapp.carpsosolutions.store/events/${event['id']}",
                    subject: event['title']?.toString() ?? 'Church On App Event',
                  ));
                }
              ),
              _buildReminderButton(context),
            ],
          ),
          SliverList(
            delegate: SliverChildListDelegate([
              Padding(
                padding: const EdgeInsets.all(25),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: Theme.of(context).primaryColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                          child: Text((event['type'] ?? 'Event').toUpperCase(), style: TextStyle(color: Theme.of(context).primaryColor, fontSize: 11, fontWeight: FontWeight.bold)),
                        ),
                        if (event['interchurch'] == true)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(color: AppConstants.sunflowerYellow.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(8)),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(LucideIcons.globe, size: 11, color: Color(0xFF1F1B00)),
                                SizedBox(width: 5),
                                Text('INTERCHURCH', style: TextStyle(color: Color(0xFF1F1B00), fontSize: 11, fontWeight: FontWeight.w800)),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 15),
                    Text(event['title']?.toString() ?? 'Event', style: GoogleFonts.plusJakartaSans(fontSize: 28, fontWeight: FontWeight.w900, height: 1.2)),
                    const SizedBox(height: 25),
                    _buildInfoTile(LucideIcons.calendar, "Date & Time", "${event['date'] ?? ''}${event['time'] != null ? ' • ${event['time']}' : ''}${event['end_date'] != null && (event['end_date'] as String?)?.isNotEmpty == true ? ' to ${event['end_date']}' : ''}"),
                    _buildInfoTile(LucideIcons.mapPin, "Location", (event['location'] as String?) ?? 'TBA'),
                    _buildInfoTile(LucideIcons.banknote, "Admission", isFree ? "Free Entry" : "K$price per person"),
                    if (event['speakers'] != null && (event['speakers'] as String?)?.isNotEmpty == true)
                      _buildInfoTile(LucideIcons.mic, "Guest Speakers", (event['speakers'] as String?) ?? ''),
                    const Divider(height: 50),
                    const Text("About the Event", style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 15),
                    Text(
                      event['description'] ?? "Join us for an incredible experience as we gather to worship, learn, and grow together. This event is designed to bring the community closer to God through inspired messages and powerful fellowship.",
                      style: TextStyle(fontSize: 16, height: 1.6, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.85)),
                    ),
                    const SizedBox(height: 30),
                    _EventTicketSection(event: event),
                    const SizedBox(height: 30),
                    // 1. Linked Participating Churches (For interchurch conferences)
                    FutureBuilder<List<Map<String, dynamic>>>(
                      // Two plain queries instead of an embedded join: the embed
                      // depends on PostgREST detecting the FK, and when it did
                      // not the error was swallowed and participating churches
                      // silently never showed.
                      future: () async {
                        final client = Supabase.instance.client;
                        final rows = await client
                            .from('event_participating_churches')
                            .select('church_id')
                            .eq('event_id', event['id']);
                        final ids = (rows as List)
                            .map((r) => r['church_id']?.toString())
                            .whereType<String>()
                            .toList();
                        if (ids.isEmpty) return <Map<String, dynamic>>[];
                        final churches = await client
                            .from('churches')
                            .select('id, name, logo_url')
                            .inFilter('id', ids);
                        return List<Map<String, dynamic>>.from(churches as List);
                      }()
                          .catchError((_) => <Map<String, dynamic>>[]),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState == ConnectionState.waiting) return const SizedBox.shrink();
                        final list = snapshot.data ?? [];
                        if (list.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text("Participating Churches", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              children: list.map((ch) {
                                final name = ch['name'] ?? 'Partner Church';
                                final logo = ch['logo_url'] ?? '';
                                return Chip(
                                  avatar: logo.toString().isNotEmpty 
                                      ? CircleAvatar(child: AppImage(logo.toString(), width: 24, height: 24, fit: BoxFit.cover))
                                      : const CircleAvatar(child: Icon(LucideIcons.home, size: 12)),
                                  label: Text(name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                                  backgroundColor: Colors.grey.shade100,
                                );
                              }).toList(),
                            ),
                            const Divider(height: 40),
                          ],
                        );
                      },
                    ),

                    // 1b. Live stream for this event (ticketed or open).
                    _buildLiveStreamSection(event),

                    // 2. Shared Event Resources (Materials & Booklet Program)
                    FutureBuilder<List<Map<String, dynamic>>>(
                      future: Supabase.instance.client
                          .from('event_resources')
                          .select('id, title, resource_type, resource_url')
                          .eq('event_id', event['id'])
                          .then((data) => List<Map<String, dynamic>>.from(data))
                          .catchError((_) => <Map<String, dynamic>>[]),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState == ConnectionState.waiting) return const SizedBox.shrink();
                        final list = snapshot.data ?? [];
                        if (list.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text("Conference Materials", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                            const Text("Shared documents, files & presentation slides.", style: TextStyle(color: Colors.grey, fontSize: 12)),
                            const SizedBox(height: 15),
                            ...list.map((res) {
                              final title = res['title'] ?? 'Program Booklet';
                              final type = res['resource_type'] ?? 'document';
                              final url = res['resource_url'] ?? '';
                              return Card(
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                                margin: const EdgeInsets.only(bottom: 10),
                                child: ListTile(
                                  leading: Icon(
                                    type == 'media' ? LucideIcons.video : LucideIcons.fileText,
                                    color: Theme.of(context).primaryColor,
                                  ),
                                  title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                  subtitle: const Text("Tap to copy resource URL link", style: TextStyle(fontSize: 11, color: Colors.grey)),
                                  trailing: const Icon(LucideIcons.link2, size: 16),
                                  onTap: () {
                                    Clipboard.setData(ClipboardData(text: url));
                                    PremiumToast.showSuccess(context, "Resource link copied to clipboard!");
                                  },
                                ),
                              );
                            }),
                            const Divider(height: 40),
                          ],
                        );
                      },
                    ),

                    // 3. Organizer Gate check-in console
                    if (currentUser != null && currentUser.id == event['created_by'])
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 30),
                        child: ElevatedButton.icon(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => EventHostDashboardScreen(
                                  eventId: event['id'],
                                  eventTitle: event['title'],
                                ),
                              ),
                            );
                          },
                          icon: const Icon(LucideIcons.shieldCheck),
                          label: const Text("OPEN ORGANIZER PORTAL (GATE PASSES)"),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            minimumSize: const Size(double.infinity, 55),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                          ),
                        ),
                      ),

                    const Text("Special Guests", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 15),
                    ..._buildSpecialGuests(context),
                    if (currentUser != null && currentUser.id == event['created_by'])
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: TextButton.icon(
                          onPressed: () => _addSpecialGuest(context),
                          icon: const Icon(LucideIcons.plus, size: 16),
                          label: const Text("Add Special Guest (Promoter)"),
                        ),
                      ),
                    const SizedBox(height: 100),
                  ],
                ),
              ),
            ]),
          ),
        ],
      ),
      bottomSheet: Container(
        padding: const EdgeInsets.all(25),
        decoration: BoxDecoration(
          color: Colors.white,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 20, offset: const Offset(0, -5))],
        ),
        child: Row(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Ticket Price", style: TextStyle(color: Colors.grey, fontSize: 11)),
                Text(
                  isFree
                      ? "FREE"
                      : "K${(double.tryParse(event['price'].toString()) ?? 0).toStringAsFixed(2)}",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Theme.of(context).colorScheme.onSurface),
                ),
                if (!isFree) ...[
                  const SizedBox(height: 2),
                  Builder(
                    builder: (ctx) {
                      final fees = ref.read(feeConfigProvider).value ?? FeeConfig.defaults;
                      final price = double.tryParse(event['price'].toString()) ?? 0;
                      final pf = fees.platformFee(price);
                      return Text(
                        "Platform Fee: K${pf.toStringAsFixed(2)}",
                        style: TextStyle(color: Colors.grey.shade500, fontSize: 11),
                      );
                    },
                  ),
                ],
              ],
            ),
            const SizedBox(width: 20),
            Expanded(
              child: ElevatedButton(
                  onPressed: _isPurchasing ? null : () {
                    if (isFree) {
                      setState(() => _isPurchasing = true);
                      ref.read(eventServiceProvider).registerForEvent(event['id']).then((_) {
                        if (context.mounted) {
                          setState(() => _isPurchasing = false);
                          PremiumConfirmationSheet.show(
                            context: context,
                            title: "RSVP Successful!",
                            message: "You're registered for ${event['title']}. It has been added to your events.",
                            type: ConfirmationType.success,
                            primaryLabel: "EXCITED!",
                          );
                        }
                      }).catchError((err) {
                        if (context.mounted) {
                          setState(() => _isPurchasing = false);
                          if (err is AuthRequiredException) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(err.message),
                                action: SnackBarAction(
                                  label: 'SIGN IN',
                                  onPressed: () => context.push('/login?redirect=/events'),
                                ),
                              ),
                            );
                            return;
                          }
                          PremiumToast.showError(context, "RSVP Failed: ${err.toString().replaceAll("Exception: ", "")}");
                        }
                      });
                  } else {
                    final double ticketPrice = event['price'] * 1.0;
                    final tenant = ref.read(currentTenantProvider);
                    final String directMomo = (event['organizer_momo_phone']?.toString() ?? '').trim();
                    final String destinationAccount = directMomo.isNotEmpty 
                        ? directMomo 
                        : (tenant?.treasurerPhone ?? "Merchant ID: 68907");
                    final String destinationName = directMomo.isNotEmpty
                        ? "Event Host Payout"
                        : (tenant?.name ?? "Church On App (Events)");

                    setState(() => _isPurchasing = true);
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      isDismissible: true,
                      enableDrag: true,
                      builder: (context) => LipilaPaymentGateway(
                        amount: ticketPrice, 
                        description: "Ticket: ${event['title']}",
                        category: "event",
                        recipientName: destinationName,
                        recipientAccount: destinationAccount,
                        paymentReason: "Ticket: ${event['title']}",
                        onComplete: (success, txId) async {
                          Navigator.pop(context);
                          if (success) {
                            try {
                              await ref.read(financeServiceProvider).logTransaction(
                                ticketPrice,
                                'event',
                                txId!,
                                tenantId: tenant?.id,
                                recipientPhone: event['organizer_momo_phone'],
                                recipientName: event['organizer_momo_name'] ?? destinationName,
                              );
                              await ref.read(eventServiceProvider).registerForEvent(event['id']);

                              if (context.mounted) {
                                setState(() => _isPurchasing = false);
                                PremiumConfirmationSheet.show(
                                  context: context,
                                  title: "Ticket Purchased!",
                                  message: "Your ticket for ${event['title']} has been confirmed. Check 'My Tickets' for details.",
                                  type: ConfirmationType.success,
                                  primaryLabel: "AWESOME",
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                setState(() => _isPurchasing = false);
                                PremiumToast.showWarning(
                                  context,
                                  "Registration Sync Error: ${e.toString().replaceAll("Exception: ", "")}",
                                  title: "Payment Received",
                                );
                              }
                            }
                          } else {
                            if (context.mounted) setState(() => _isPurchasing = false);
                          }
                        },
                      ),
                    ).whenComplete(() {
                      if (mounted && _isPurchasing) {
                        setState(() => _isPurchasing = false);
                      }
                    });
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.secondary,
                  minimumSize: const Size(double.infinity, 60),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                ),
                child: _isPurchasing
                    ? const SizedBox(height: 24, width: 24, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : Text(isFree ? "RSVP NOW" : "SECURE TICKET", style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Live stream attached to this event.
  ///
  /// Ticketing and streaming used to be disconnected: an event could sell
  /// tickets while the stream had no event, and a ticketed stream had no way to
  /// be watched from the event page. This is the bridge - the host links a
  /// stream, viewers are checked by `stream_watch_access` (ticket / member /
  /// public) and sent to the player.
  Widget _buildLiveStreamSection(Map<String, dynamic> event) {
    final eventId = event['id']?.toString() ?? '';
    if (eventId.isEmpty) return const SizedBox.shrink();
    final link = ref.watch(eventStreamLinkProvider(eventId)).value;
    // Deliberately NOT profileProvider: reading the auth/profile providers
    // instantiates AuthNotifier (and its timer) on a screen that otherwise
    // needs no session, and the server already enforces who may link a stream
    // (`set_stream_event` checks authorship + platform staff).
    final signedIn = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user) != null;
    final theme = Theme.of(context);

    if (link == null) {
      if (!signedIn) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
          ),
          child: Row(
            children: [
              Icon(LucideIcons.radio, size: 18, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('LIVE STREAM', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, letterSpacing: 1)),
                    Text('No stream linked to this event yet', style: TextStyle(fontSize: 11, color: Colors.grey)),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _pickStreamForEvent(eventId, event),
                child: const Text('LINK'),
              ),
            ],
          ),
        ),
      );
    }

    final access = ref.watch(eventWatchAccessProvider(link.id)).value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: theme.primaryColor.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(link.isLive ? LucideIcons.radio : LucideIcons.video,
                    size: 18, color: link.isLive ? Colors.red : theme.primaryColor),
                const SizedBox(width: 8),
                const Text('LIVE STREAM',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, letterSpacing: 1)),
                const Spacer(),
                if (link.isTicketed)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(8)),
                    child: const Text('TICKETED',
                        style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(link.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            Text(
              link.isLive ? 'Live now' : link.status.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: link.isLive ? Colors.red : Colors.grey,
              ),
            ),
            const SizedBox(height: 12),
            if (access == null)
              const LinearProgressIndicator(minHeight: 2)
            else if (access.allowed)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => context.push('/live-player?id=${link.id}'),
                  icon: const Icon(LucideIcons.play, size: 16),
                  label: const Text('WATCH LIVE'),
                ),
              )
            else ...[
              Text(access.message, style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 8),
              if (access.reason == 'ticket_required')
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => context.push('/events/$eventId/tickets'),
                    icon: const Icon(LucideIcons.ticket, size: 16),
                    label: const Text('GET A TICKET'),
                  ),
                )
              else if (access.reason == 'not_authenticated')
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => context.push('/login?redirect=/events'),
                    icon: const Icon(LucideIcons.logIn, size: 16),
                    label: const Text('SIGN IN'),
                  ),
                ),
            ],
            if (signedIn) ...[
              const Divider(height: 24),
              Row(
                children: [
                  TextButton(
                    onPressed: () => _setStreamTicketed(eventId, link),
                    child: Text(link.isTicketed ? 'MAKE OPEN' : 'REQUIRE TICKET',
                        style: const TextStyle(fontSize: 11)),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _unlinkStream(eventId, link.id),
                    child: const Text('UNLINK',
                        style: TextStyle(fontSize: 11, color: Colors.red)),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _pickStreamForEvent(String eventId, Map<String, dynamic> event) async {
    final streams = await ref.read(myStreamsProvider.future);
    if (!mounted) return;
    if (streams.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('You have no live stream yet. Start one from Live Streaming first.')));
      return;
    }
    final price = (event['price'] as num?)?.toDouble() ?? 0;
    final selected = await showModalBottomSheet<EventStreamLink>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('LINK A LIVE STREAM',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ),
            ...streams.map((s) => ListTile(
                  leading: Icon(s.isLive ? LucideIcons.radio : LucideIcons.video,
                      color: s.isLive ? Colors.red : null),
                  title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${s.status.toUpperCase()}${s.eventId != null ? ' · linked to another event' : ''}',
                      style: const TextStyle(fontSize: 11)),
                  onTap: () => Navigator.pop(ctx, s),
                )),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _linkStream(eventId, selected.id, ticketed: price > 0);
  }

  Future<void> _linkStream(String eventId, String streamId, {required bool ticketed}) async {
    try {
      await ref.read(eventStreamServiceProvider).link(
            streamId: streamId,
            eventId: eventId,
            ticketed: ticketed,
          );
      ref.invalidate(eventStreamLinkProvider(eventId));
      ref.invalidate(eventWatchAccessProvider(streamId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Live stream linked'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg.contains('ticketing_requires_plan')
            ? 'Ticketed streaming needs the Gold plan or higher.'
            : 'Could not link the stream: $msg'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Future<void> _setStreamTicketed(String eventId, EventStreamLink link) =>
      _linkStream(eventId, link.id, ticketed: !link.isTicketed);

  Future<void> _unlinkStream(String eventId, String streamId) async {
    try {
      await ref.read(eventStreamServiceProvider).link(streamId: streamId);
      ref.invalidate(eventStreamLinkProvider(eventId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Live stream unlinked')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not unlink: $e'), backgroundColor: Colors.red));
      }
    }
  }

  Widget _buildReminderButton(BuildContext context) {
    return FutureBuilder<bool>(
      future: _isReminderSet(),
      builder: (context, snapshot) {
        final isReminderSet = snapshot.data ?? false;
        return IconButton(
          icon: Icon(isReminderSet ? LucideIcons.bellRing : LucideIcons.bell, color: isReminderSet ? Colors.amber : null),
          onPressed: () async {
            if (isReminderSet) {
              await _cancelReminder();
            } else {
              await _scheduleReminder();
            }
            if (context.mounted) setState(() {});
          },
        );
      },
    );
  }

  Future<bool> _isReminderSet() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('reminder_${widget.event['id']}') ?? false;
  }

  Future<void> _scheduleReminder() async {
    final eventDate = widget.event['date']?.toString();
    final eventTime = widget.event['time']?.toString();
    final eventTitle = widget.event['title']?.toString() ?? 'Event';
    if (eventDate == null || eventDate.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No date set for this event')),
      );
      return;
    }
    try {
      final dateStr = eventTime != null ? '$eventDate $eventTime' : eventDate;
      final eventDt = DateTime.tryParse(dateStr);
      if (eventDt == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not parse event date')),
        );
        return;
      }
      final reminderTime = eventDt.subtract(const Duration(hours: 1));
      if (reminderTime.isBefore(DateTime.now())) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Event is less than 1 hour away — too late to set a reminder')),
        );
        return;
      }
      final tzLocation = tz.local;
      final tzScheduled = tz.TZDateTime.from(reminderTime, tzLocation);
      final plugin = FlutterLocalNotificationsPlugin();
      final eventId = (widget.event['id'] ?? '').hashCode.abs() % 100000;
      await plugin.zonedSchedule(
        id: eventId,
        title: 'Upcoming: $eventTitle',
        body: 'Starting in 1 hour!',
        scheduledDate: tzScheduled,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'events',
            'Event Reminders',
            channelDescription: 'Reminders for upcoming events',
            importance: Importance.max,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('reminder_${widget.event['id']}', true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Reminder set for 1 hour before event!'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      debugPrint('Event reminder schedule failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to set reminder')),
        );
      }
    }
  }

  Future<void> _cancelReminder() async {
    final plugin = FlutterLocalNotificationsPlugin();
    final eventId = (widget.event['id'] ?? '').hashCode.abs() % 100000;
    await plugin.cancel(id: eventId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('reminder_${widget.event['id']}', false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Reminder cancelled.'), backgroundColor: Colors.grey),
      );
    }
  }

  Widget _buildInfoTile(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(15)),
            child: Icon(icon, color: Colors.black87, size: 20),
          ),
          const SizedBox(width: 20),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
              Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _buildSpecialGuests(BuildContext context) {
    final raw = widget.event['special_guests'] ?? [];
    final guests = raw is List ? raw.cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
    if (guests.isEmpty) {
      return [
        Text("No special guests added yet.", style: TextStyle(color: Colors.grey.shade500, fontSize: 13)),
        const SizedBox(height: 10),
      ];
    }
    return guests.map((g) => _buildGuestTile(context, g['name'] ?? 'Guest', g['role'] ?? 'Special Guest', g['image_url'])).toList();
  }

  void _addSpecialGuest(BuildContext context) {
    final nameCtrl = TextEditingController();
    final roleCtrl = TextEditingController();
    final imageCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text("Add Special Guest"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: "Full Name", border: OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: roleCtrl, decoration: const InputDecoration(labelText: "Role (e.g. Guest Speaker)", border: OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: imageCtrl, decoration: const InputDecoration(labelText: "Photo URL (optional)", border: OutlineInputBorder())),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CANCEL")),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx);
              final guests = List<Map<String, dynamic>>.from(widget.event['special_guests'] ?? []);
              guests.add({
                'name': nameCtrl.text.trim(),
                'role': roleCtrl.text.trim().isNotEmpty ? roleCtrl.text.trim() : 'Special Guest',
                'image_url': imageCtrl.text.trim().isNotEmpty ? imageCtrl.text.trim() : null,
              });
              await Supabase.instance.client
                  .from('events')
                  .update({'special_guests': guests})
                  .eq('id', widget.event['id']);
              if (context.mounted) {
                PremiumToast.showSuccess(context, "Special guest added!");
              }
            },
            child: const Text("SAVE"),
          ),
        ],
      ),
    );
  }

  Widget _buildGuestTile(BuildContext context, String name, String role, [String? imageUrl]) {
    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(25)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 40,
                  backgroundColor: Colors.blueGrey,
                  child: imageUrl != null && imageUrl.isNotEmpty
                      ? ClipOval(child: AppImage(imageUrl, width: 80, height: 80, fit: BoxFit.cover))
                      : const Icon(LucideIcons.user, color: Colors.white, size: 32),
                ),
                const SizedBox(height: 15),
                Text(name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 5),
                Text(role, style: const TextStyle(color: Colors.grey, fontSize: 14)),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CLOSE")),
            ],
          ),
        );
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.grey.shade50, borderRadius: BorderRadius.circular(15)),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: Colors.blueGrey,
              child: imageUrl != null && imageUrl.isNotEmpty
                  ? ClipOval(child: AppImage(imageUrl, width: 32, height: 32, fit: BoxFit.cover))
                  : const Icon(LucideIcons.user, color: Colors.white, size: 16),
            ),
            const SizedBox(width: 15),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  Text(role, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                ],
              ),
            ),
            const Icon(LucideIcons.chevronRight, size: 16, color: Colors.grey),
          ],
        ),
      ),
    );
  }
}

/// Live ticket inventory for the event page: remaining / sold-out + entry
/// points to buy tickets or (for hosts) manage tiers.
class _EventTicketSection extends ConsumerWidget {
  final Map<String, dynamic> event;
  const _EventTicketSection({required this.event});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final eventId = event['id']?.toString() ?? '';
    if (eventId.isEmpty) return const SizedBox.shrink();
    final inventoryAsync = ref.watch(eventTicketInventoryProvider(eventId));

    return inventoryAsync.maybeWhen(
      data: (inv) {
        if (inv.tiers.where((t) => t.isActive).isEmpty) return const SizedBox.shrink();
        final hostAsync = ref.watch(eventTicketHostProvider(eventId));
        final isHost = hostAsync.value ?? false;
        final low = inv.remaining > 0 && inv.remaining <= 20;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(LucideIcons.ticket, size: 20),
                const SizedBox(width: 8),
                const Text('Tickets', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const Spacer(),
                if (inv.capacity > 0)
                  Text(
                    inv.soldOut ? 'SOLD OUT' : (low ? 'Only ${inv.remaining} left' : '${inv.remaining} left'),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: inv.soldOut ? Colors.red : (low ? Colors.orange : Colors.green),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            ...inv.tiers.where((t) => t.isActive).map((t) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(child: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w600))),
                      if (t.quantityTotal != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: Text(t.isSoldOut ? 'Sold out' : '${t.remaining} left',
                              style: TextStyle(fontSize: 12, color: t.isSoldOut ? Colors.red : Colors.grey)),
                        ),
                      Text(t.price == 0 ? 'FREE' : 'K${t.price.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ],
                  ),
                )),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BuyTicketScreen(
                          eventId: eventId,
                          eventTitle: event['title']?.toString() ?? 'Event',
                          organizerMomoPhone: event['organizer_momo_phone']?.toString(),
                          organizerMomoName: event['organizer_momo_name']?.toString(),
                        ),
                      ),
                    ),
                    icon: const Icon(LucideIcons.ticket, size: 18),
                    label: Text(inv.soldOut ? 'JOIN WAITLIST' : 'GET TICKETS', style: const TextStyle(fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(minimumSize: const Size(double.infinity, 50)),
                  ),
                ),
                if (isHost) ...[
                  const SizedBox(width: 10),
                  OutlinedButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => TicketTierManagerScreen(
                          eventId: eventId,
                          eventTitle: event['title']?.toString() ?? 'Event',
                        ),
                      ),
                    ),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(56, 50)),
                    child: const Icon(LucideIcons.settings2, size: 18),
                  ),
                ],
              ],
            ),
          ],
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}


