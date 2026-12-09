import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'business_meetings_screen.dart';
import 'meeting_subscription_sheet.dart';
import '../data/meeting_service.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/config/remote_config.dart';
import 'package:church_on_app/core/widgets/media_source_picker.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:image_picker/image_picker.dart';

import 'widgets/discover_tab.dart';
import 'widgets/my_tickets_tab.dart';
import 'widgets/manage_tab.dart';

class EventsScreen extends ConsumerStatefulWidget {
  const EventsScreen({super.key});

  @override
  ConsumerState<EventsScreen> createState() => _EventsScreenState();
}

class _EventsScreenState extends ConsumerState<EventsScreen> with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _showCreateEventModal() {
    final tenantId = ref.read(currentTenantProvider)?.id;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => CreateEventBottomSheet(onCreated: (event) async {
        final eventWithTenant = {...event, 'tenant_id': tenantId};
        try {
          await ref.read(eventServiceProvider).createEvent(eventWithTenant);
        } catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text("Event creation failed: $e"), backgroundColor: Colors.red),
            );
          }
        }
      }),
    );
  }

  void _showBusinessMeetingModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const HostBusinessMeetingSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text(
          "Events",
          style: theme.textTheme.titleLarge?.copyWith(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            color: theme.colorScheme.onSurface,
          ),
        ),
        bottom: TabBar(
          controller: _tabController,
          labelColor: theme.colorScheme.primary,
          unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
          indicatorColor: theme.colorScheme.primary,
          indicatorSize: TabBarIndicatorSize.label,
          dividerColor: Colors.transparent,
          labelStyle: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 12.5,
            letterSpacing: 0.4,
          ),
          unselectedLabelStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 12.5,
            letterSpacing: 0.4,
          ),
          tabs: const [
            Tab(text: "DISCOVER"),
            Tab(text: "MY TICKETS"),
            Tab(text: "MANAGE"),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              LucideIcons.briefcase,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            tooltip: "Business meetings",
            onPressed: _showBusinessMeetingModal,
          ),
          IconButton(
            icon: Icon(LucideIcons.plusCircle, color: theme.colorScheme.primary),
            tooltip: "Host an event",
            onPressed: _showCreateEventModal,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          const DiscoverTab(),
          MyTicketsTab(onBrowseEvents: () => _tabController.animateTo(0)),
          ManageTab(onCreateEvent: _showCreateEventModal),
        ],
      ),
    );
  }
}

// ==========================================
// BOTTOM SHEET FOR CREATING EVENTS
// ==========================================
class CreateEventBottomSheet extends ConsumerStatefulWidget {
  final Function(Map<String, dynamic>) onCreated;
  const CreateEventBottomSheet({super.key, required this.onCreated});

  @override
  ConsumerState<CreateEventBottomSheet> createState() =>
      _CreateEventBottomSheetState();
}

class _CreateEventBottomSheetState
    extends ConsumerState<CreateEventBottomSheet> {
  final _titleCtrl = TextEditingController();
  final _priceCtrl = TextEditingController(text: "0");
  final _descriptionCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  final _speakersCtrl = TextEditingController();
  final _momoNameCtrl = TextEditingController();
  final _momoPhoneCtrl = TextEditingController();
  DateTime _selectedDate = DateTime.now().add(const Duration(days: 7));
  TimeOfDay _selectedTime = const TimeOfDay(hour: 10, minute: 0);
  DateTime _endDate = DateTime.now().add(const Duration(days: 7, hours: 2));
  TimeOfDay _endTime = const TimeOfDay(hour: 12, minute: 0);
  String _eventType = "Conference";
  bool _isPaid = false;
  bool _isInterchurch = false;
  bool _enableLiveStream = false;

  /// Banner is held as BYTES, not a `File`. The old `File`/`Image.file` flow
  /// threw on web (`dart:io` is unavailable in the browser), which made the
  /// host-event sheet unusable on churchonapp.carpsosolutions.store.
  Uint8List? _imageBytes;

  /// Hosted banner URL alternative (file OR url, with preview — 2026-12-09).
  /// Used only when no banner file was picked.
  final _bannerUrlCtrl = TextEditingController();
  String? _imageName;
  bool _isUploading = false;

  static const _eventTypes = [
    "Conference",
    "Concert",
    "Youth Camp",
    "Seminar",
    "Crusade",
    "Revival",
    "Prayer Meeting",
    "Bible Study",
    "Worship Night",
    "Youth Rally",
    "Men's Conference",
    "Women's Conference",
    "Children's Program",
    "Marriage Seminar",
    "Leadership Training",
    "Missions Conference",
    "Anniversary Celebration",
    "Christmas Program",
    "Easter Service",
    "New Year Service",
    "Other",
  ];

  @override
  void dispose() {
    _titleCtrl.dispose();
    _priceCtrl.dispose();
    _descriptionCtrl.dispose();
    _locationCtrl.dispose();
    _speakersCtrl.dispose();
    _momoNameCtrl.dispose();
    _momoPhoneCtrl.dispose();
    _bannerUrlCtrl.dispose();
    super.dispose();
  }

  double get platformCommission {
    if (!_isPaid) return 0.0;
    if (_eventType == "Conference") return 0.0;
    final price = double.tryParse(_priceCtrl.text) ?? 0.0;
    final percent =
        widgetRemoteConfig(ref).getDouble('event_commission_percent', 0.10);
    return price * percent;
  }

  Future<void> _pickImage() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 70,
        maxWidth: 1080,
        maxHeight: 1080,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      setState(() {
        _imageBytes = bytes;
        _imageName = picked.name.isNotEmpty ? picked.name : 'banner.jpg';
      });
    } catch (e) {
      debugPrint('Event banner pick failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the gallery')),
      );
    }
  }

  Future<String?> _uploadImage() async {
    final bytes = _imageBytes;
    if (bytes == null) return null;
    setState(() => _isUploading = true);
    try {
      final ext = (_imageName ?? '').split('.').last.toLowerCase();
      final safeExt = const ['jpg', 'jpeg', 'png', 'webp'].contains(ext)
          ? ext
          : 'jpg';
      final fileName =
          "event_${DateTime.now().millisecondsSinceEpoch}.$safeExt";
      return await ref.read(r2ServiceProvider).uploadBytes(
            bytes,
            "events/$fileName",
            contentType: safeExt == 'png' ? 'image/png' : 'image/jpeg',
          );
    } catch (e) {
      debugPrint('Event image upload failed: $e');
      return null;
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  Future<void> _submitEvent() async {
    if (_titleCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Give your event a title first')),
      );
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);

    var coverUrl = "";
    if (_imageBytes != null) {
      final uploadedUrl = await _uploadImage();
      if (uploadedUrl == null) {
        if (!mounted) return;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              R2Service.lastError ?? 'Banner upload failed — publish again to retry',
            ),
            backgroundColor: Colors.red.shade700,
          ),
        );
        return;
      }
      coverUrl = uploadedUrl;
    } else if (_bannerUrlCtrl.text.trim().isNotEmpty) {
      final u = _bannerUrlCtrl.text.trim();
      final uri = Uri.tryParse(u);
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Banner URL must be a full http(s) link')),
        );
        return;
      }
      coverUrl = u;
    }

    final combinedDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );

    final combinedEndDateTime = DateTime(
      _endDate.year,
      _endDate.month,
      _endDate.day,
      _endTime.hour,
      _endTime.minute,
    );

    final newEvent = {
      "title": _titleCtrl.text.trim(),
      "description": _descriptionCtrl.text.trim().isEmpty
          ? "No description provided."
          : _descriptionCtrl.text.trim(),
      "type": _eventType,
      "date": combinedDateTime.toIso8601String(),
      "time":
          "${_selectedTime.hour.toString().padLeft(2, '0')}:${_selectedTime.minute.toString().padLeft(2, '0')}",
      "end_date": combinedEndDateTime.toIso8601String(),
      "speakers": _speakersCtrl.text.trim(),
      "organizer_momo_phone": _momoPhoneCtrl.text.trim(),
      "organizer_momo_name": _momoNameCtrl.text.trim(),
      "location": _locationCtrl.text.trim().isEmpty
          ? "Main Hall"
          : _locationCtrl.text.trim(),
      "isLiveStream": _enableLiveStream,
      "price": _isPaid ? (int.tryParse(_priceCtrl.text) ?? 0) : 0,
      "cover": coverUrl,
      "interchurch": _isInterchurch,
    };

    widget.onCreated(newEvent);
    if (!mounted) return;
    navigator.pop();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          coverUrl.isEmpty
              ? 'Event published'
              : 'Event published with banner',
        ),
        backgroundColor: Colors.green.shade700,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.92,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 10, 20, bottomInset + 26),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppConstants.sunflowerYellow
                            .withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(
                        LucideIcons.calendarPlus,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Host an Event',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Concerts, conferences, church meetings',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11.5,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: Icon(
                        LucideIcons.x,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                _sectionLabel('Event details'),
                _buildTextField('Event title', _titleCtrl, LucideIcons.type),
                const SizedBox(height: 10),
                _buildTextField(
                  'What is this event about?',
                  _descriptionCtrl,
                  LucideIcons.fileText,
                  maxLines: 3,
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  'Location (defaults to Main Hall)',
                  _locationCtrl,
                  LucideIcons.mapPin,
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  'Guest speakers (e.g. Pastor John, Singer Sarah)',
                  _speakersCtrl,
                  LucideIcons.mic,
                ),
                _sectionLabel('Schedule'),
                _buildRangeRow(
                  icon: LucideIcons.calendar,
                  label: 'Starts',
                  date: _selectedDate,
                  time: _selectedTime,
                  onDate: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _selectedDate,
                      firstDate: DateTime.now(),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _selectedDate = picked);
                  },
                  onTime: () async {
                    final picked = await showTimePicker(
                      context: context,
                      initialTime: _selectedTime,
                    );
                    if (picked != null) setState(() => _selectedTime = picked);
                  },
                ),
                const SizedBox(height: 10),
                _buildRangeRow(
                  icon: LucideIcons.calendarClock,
                  label: 'Ends',
                  date: _endDate,
                  time: _endTime,
                  onDate: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _endDate,
                      firstDate: DateTime.now(),
                      lastDate: DateTime(2030),
                    );
                    if (picked != null) setState(() => _endDate = picked);
                  },
                  onTime: () async {
                    final picked = await showTimePicker(
                      context: context,
                      initialTime: _endTime,
                    );
                    if (picked != null) setState(() => _endTime = picked);
                  },
                ),
                _sectionLabel('Event type'),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: _fieldFill(theme),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _eventType,
                      isExpanded: true,
                      borderRadius: BorderRadius.circular(14),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface,
                      ),
                      items: _eventTypes
                          .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _eventType = v);
                      },
                    ),
                  ),
                ),
                _sectionLabel('Payout details'),
                _infoBox(
                  icon: LucideIcons.info,
                  text:
                      'Tickets settle automatically to this MoMo account after the event. Leave blank to use your church payout account.',
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  'Recipient name (e.g. Pastor John)',
                  _momoNameCtrl,
                  LucideIcons.userCheck,
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  'Settlement phone (e.g. 0971234567)',
                  _momoPhoneCtrl,
                  LucideIcons.smartphone,
                  keyboardType: TextInputType.phone,
                ),
                _sectionLabel('Visibility'),
                _buildToggle(
                  title: 'Interchurch event',
                  subtitle:
                      'Let members of other COA churches find and attend.',
                  icon: LucideIcons.globe,
                  value: _isInterchurch,
                  onChanged: (v) => setState(() => _isInterchurch = v),
                ),
                const SizedBox(height: 10),
                _buildToggle(
                  title: 'Enable live stream',
                  subtitle: 'Embeds a watch link inside every digital ticket.',
                  icon: LucideIcons.radio,
                  value: _enableLiveStream,
                  onChanged: (v) => setState(() => _enableLiveStream = v),
                ),
                _sectionLabel('Ticketing'),
                Wrap(
                  spacing: 10,
                  children: [
                    ChoiceChip(
                      label: const Text('Free'),
                      selected: !_isPaid,
                      onSelected: (_) => setState(() => _isPaid = false),
                    ),
                    ChoiceChip(
                      label: const Text('Paid'),
                      selected: _isPaid,
                      onSelected: (_) => setState(() => _isPaid = true),
                    ),
                  ],
                ),
                if (_isPaid) ...[
                  const SizedBox(height: 12),
                  _buildTextField(
                    'Ticket price (K)',
                    _priceCtrl,
                    LucideIcons.banknote,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 10),
                  _infoBox(
                    icon: LucideIcons.receipt,
                    text: _eventType == "Conference"
                        ? 'Platform commission: K0.00 — conferences are fee-free.'
                        : 'Platform commission: K${platformCommission.toStringAsFixed(2)} per ticket.',
                  ),
                ],
                _sectionLabel('Banner'),
                _buildBannerPicker(theme),
                const SizedBox(height: 12),
                _buildTextField(
                  '…or paste banner image URL',
                  _bannerUrlCtrl,
                  LucideIcons.link,
                  keyboardType: TextInputType.url,
                  onChanged: (_) => setState(() {}),
                ),
                if (_bannerUrlCtrl.text.trim().startsWith('http')) ...[
                  const SizedBox(height: 12),
                  MediaPreview(url: _bannerUrlCtrl.text.trim(), height: 140),
                ],
                const SizedBox(height: 26),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _isUploading ? null : _submitEvent,
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.primary,
                      foregroundColor: theme.colorScheme.onPrimary,
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    child: _isUploading
                        ? SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: theme.colorScheme.onPrimary,
                            ),
                          )
                        : const Text('PUBLISH EVENT'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _fieldFill(ThemeData theme) =>
      theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45);

  Widget _sectionLabel(String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.1,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _infoBox({required IconData icon, required String text}) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppConstants.sunflowerYellow.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 11.5,
                height: 1.4,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggle({
    required String title,
    required String subtitle,
    required IconData icon,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: SwitchListTile.adaptive(
        contentPadding: const EdgeInsets.fromLTRB(14, 2, 8, 2),
        dense: true,
        secondary: Icon(
          icon,
          size: 18,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        title: Text(
          title,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.onSurface,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 11,
            height: 1.3,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        activeThumbColor: theme.colorScheme.onPrimary,
        activeTrackColor: theme.colorScheme.primary,
        value: value,
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildRangeRow({
    required IconData icon,
    required String label,
    required DateTime date,
    required TimeOfDay time,
    required VoidCallback onDate,
    required VoidCallback onTime,
  }) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: _pickerTile(
            theme,
            icon: icon,
            caption: label,
            value: "${date.day}/${date.month}/${date.year}",
            onTap: onDate,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 2,
          child: _pickerTile(
            theme,
            icon: LucideIcons.clock,
            caption: 'Time',
            value: time.format(context),
            onTap: onTime,
          ),
        ),
      ],
    );
  }

  Widget _pickerTile(
    ThemeData theme, {
    required IconData icon,
    required String caption,
    required String value,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        decoration: BoxDecoration(
          color: _fieldFill(theme),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    caption.toUpperCase(),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBannerPicker(ThemeData theme) {
    final bytes = _imageBytes;
    return InkWell(
      onTap: _isUploading ? null : _pickImage,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        width: double.infinity,
        height: 150,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: _fieldFill(theme),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: bytes != null
            ? Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    cacheWidth:
                        (360 * MediaQuery.devicePixelRatioOf(context)).round(),
                    errorBuilder: (c, e, s) => Center(
                      child: Icon(
                        LucideIcons.imageOff,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 10,
                    top: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'CHANGE',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      LucideIcons.uploadCloud,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Upload event banner',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Optional · JPG or PNG',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 10.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildTextField(
    String hint,
    TextEditingController controller,
    IconData icon, {
    int maxLines = 1,
    TextInputType? keyboardType,
    ValueChanged<String>? onChanged,
  }) {
    final theme = Theme.of(context);
    return TextField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      onChanged: onChanged,
      textCapitalization: TextCapitalization.sentences,
      style: theme.textTheme.bodyMedium?.copyWith(
        fontSize: 13.5,
        color: theme.colorScheme.onSurface,
      ),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: theme.textTheme.bodyMedium?.copyWith(
          fontSize: 13,
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.8),
        ),
        prefixIcon: maxLines == 1
            ? Icon(icon, size: 17, color: theme.colorScheme.onSurfaceVariant)
            : null,
        filled: true,
        fillColor: _fieldFill(theme),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: theme.colorScheme.primary, width: 1.6),
        ),
      ),
    );
  }
}

// ==========================================
// PRO BUSINESS MEETING BOTTOM SHEET
// ==========================================
class HostBusinessMeetingSheet extends ConsumerStatefulWidget {
  const HostBusinessMeetingSheet({super.key});

  @override
  ConsumerState<HostBusinessMeetingSheet> createState() =>
      _HostBusinessMeetingSheetState();
}

class _HostBusinessMeetingSheetState
    extends ConsumerState<HostBusinessMeetingSheet> {
  bool _busy = false;

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : null,
    ));
  }

  Future<BusinessMeeting?> _createMeeting({
    required String title,
    String? description,
    DateTime? scheduledAt,
    int durationMinutes = 60,
    int? maxParticipants,
    bool isRecurring = false,
    String? recurrenceRule,
    List<String> agenda = const [],
  }) async {
    setState(() => _busy = true);
    try {
      return await ref.read(meetingServiceProvider).createMeeting(
            title: title,
            description: description,
            scheduledAt: scheduledAt,
            durationMinutes: durationMinutes,
            maxParticipants: maxParticipants,
            isRecurring: isRecurring,
            recurrenceRule: recurrenceRule,
            agenda: agenda,
          );
    } catch (e) {
      _snack(e.toString(), error: true);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openMeeting(BusinessMeeting m) async {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    navigator.pop();
    await navigator.push(MaterialPageRoute(
      builder: (_) => BusinessMeetingsScreen(initialMeeting: m),
    ));
    ref.invalidate(myMeetingsProvider);
  }

  Future<void> _startInstant() async {
    final m = await _createMeeting(
      title: 'Instant Meeting',
      scheduledAt: DateTime.now(),
    );
    if (m == null || !mounted) return;
    try {
      await ref.read(meetingServiceProvider).startMeeting(m.id);
    } catch (e) {
      _snack(e.toString(), error: true);
      return;
    }
    final live = await ref.read(meetingServiceProvider).fetchMeeting(m.id) ?? m;
    if (!mounted) return;
    await _openMeeting(live);
  }

  Future<void> _schedule() async {
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime.now().add(const Duration(days: 1)),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
        context: context, initialTime: const TimeOfDay(hour: 9, minute: 0));
    if (time == null || !mounted) return;

    final titleCtrl = TextEditingController(
        text: 'Leadership Meeting ${date.day}/${date.month}');
    final agendaCtrl = TextEditingController();
    var duration = 60;
    var recurring = false;
    var rule = 'weekly';
    final entitlement = ref.read(meetingEntitlementProvider).value;
    final canRecur = entitlement?.recurring ?? false;

    final config = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Schedule meeting'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: titleCtrl,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Title'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: agendaCtrl,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Agenda (one item per line)',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: duration,
                  decoration: const InputDecoration(labelText: 'Duration'),
                  items: const [15, 30, 45, 60, 90, 120]
                      .map((m) => DropdownMenuItem(
                          value: m, child: Text('$m minutes')))
                      .toList(),
                  onChanged: (v) => setDialogState(() => duration = v ?? 60),
                ),
                SwitchListTile.adaptive(
                  value: recurring,
                  onChanged: canRecur
                      ? (v) => setDialogState(() => recurring = v)
                      : null,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Recurring',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    canRecur
                        ? 'Auto-generate the next occurrence'
                        : 'Pro Meeting Suite only',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
                if (recurring)
                  DropdownButtonFormField<String>(
                    initialValue: rule,
                    decoration: const InputDecoration(labelText: 'Repeat'),
                    items: const ['daily', 'weekly', 'biweekly', 'monthly']
                        .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                        .toList(),
                    onChanged: (v) => setDialogState(() => rule = v ?? 'weekly'),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, {
                'title': titleCtrl.text.trim(),
                'agenda': agendaCtrl.text
                    .split('\n')
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty)
                    .toList(),
                'duration': duration,
                'recurring': recurring,
                'rule': rule,
              }),
              child: const Text('Schedule'),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    agendaCtrl.dispose();
    if (config == null || !mounted) return;

    final scheduled =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    final m = await _createMeeting(
      title: (config['title'] as String?)?.isNotEmpty == true
          ? config['title'] as String
          : 'Scheduled Meeting',
      scheduledAt: scheduled,
      durationMinutes: config['duration'] as int,
      isRecurring: config['recurring'] as bool,
      recurrenceRule: config['recurring'] as bool ? config['rule'] as String : null,
      agenda: List<String>.from(config['agenda'] as List),
    );
    if (m == null || !mounted) return;
    await _openMeeting(m);
  }

  Future<void> _joinWithCode() async {
    final ctrl = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Join with code'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'e.g. MTG-A1B2C3'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Join'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (code == null || code.isEmpty || !mounted) return;
    try {
      final m = await ref.read(meetingServiceProvider).fetchMeetingByCode(code);
      if (!mounted) return;
      if (m == null) {
        _snack('No meeting found for that code.', error: true);
        return;
      }
      await _openMeeting(m);
    } catch (e) {
      _snack(e.toString(), error: true);
    }
  }

  void _openUpgrade() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => MeetingSubscriptionSheet(
        onSubscribe: (planType, amountZmw, paymentRef) async {
          final tenant = ref.read(currentTenantProvider);
          // Do NOT swallow the failure: the sheet renders it and offers a
          // "verify payment" retry, because the gateway webhook often lands a
          // few seconds after the PIN prompt returns.
          await ref.read(meetingServiceProvider).recordSubscription(
                planType: planType,
                amountZmw: amountZmw,
                paymentRef: paymentRef,
                tenantId: tenant?.id,
              );
          ref.invalidate(meetingEntitlementProvider);
          return true;
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final bottomSafe = MediaQuery.of(context).padding.bottom;
    final entitlement = ref.watch(meetingEntitlementProvider);
    final meetingsAsync = ref.watch(myMeetingsProvider);

    final theme = Theme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.92,
          ),
          child: SingleChildScrollView(
          padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 22,
              bottom: bottomInset + bottomSafe + 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: AppConstants.sunflowerYellow
                            .withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(13)),
                    child: Icon(LucideIcons.video,
                        size: 20, color: theme.colorScheme.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("Business Meeting",
                            style: theme.textTheme.titleLarge?.copyWith(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: theme.colorScheme.onSurface)),
                        const SizedBox(height: 2),
                        Text("Real video, minutes & voting",
                            style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 11.5,
                                color: theme.colorScheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(LucideIcons.x,
                        size: 18, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(14)),
                child: Row(
                  children: [
                    Icon(
                      entitlement.value?.pro == true
                          ? LucideIcons.crown
                          : LucideIcons.users,
                      color: entitlement.value?.pro == true
                          ? const Color(0xFFD97706)
                          : theme.colorScheme.onSurfaceVariant,
                      size: 16,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        entitlement.value?.pro == true
                            ? 'Pro: up to ${entitlement.value?.maxParticipants} participants · recording · recurring'
                            : 'Free: up to ${entitlement.value?.maxParticipants ?? 5} participants',
                        style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11,
                            height: 1.35,
                            color: theme.colorScheme.onSurface),
                      ),
                    ),
                    if (entitlement.value?.pro != true)
                      TextButton(
                        onPressed: _openUpgrade,
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.primary,
                          textStyle: const TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                        child: const Text('UPGRADE'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: LinearProgressIndicator(),
                ),
              _buildMeetingOption(
                icon: LucideIcons.zap,
                title: "Start instant meeting",
                subtitle: "Creates a real room and goes live now",
                tint: const Color(0xFFD97706),
                onTap: _busy ? null : _startInstant,
              ),
              const SizedBox(height: 10),
              _buildMeetingOption(
                icon: LucideIcons.calendar,
                title: "Schedule meeting",
                subtitle: "Pick a date, duration, agenda & invitees",
                tint: const Color(0xFF059669),
                onTap: _busy ? null : _schedule,
              ),
              const SizedBox(height: 10),
              _buildMeetingOption(
                icon: LucideIcons.logIn,
                title: "Join with code",
                subtitle: "Enter the MTG-XXXXXX code to join",
                tint: theme.colorScheme.onSurfaceVariant,
                onTap: _busy ? null : _joinWithCode,
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: Text('MY MEETINGS',
                        style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.1,
                            color: theme.colorScheme.onSurfaceVariant)),
                  ),
                  IconButton(
                    tooltip: 'Refresh',
                    icon: Icon(LucideIcons.refreshCw,
                        color: theme.colorScheme.onSurfaceVariant, size: 16),
                    onPressed: () => ref.invalidate(myMeetingsProvider),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              meetingsAsync.when(
                data: (meetings) {
                  if (meetings.isEmpty) {
                    return PremiumCard(
                      radius: 16,
                      padding: EdgeInsets.zero,
                      child: PremiumEmpty(
                        dense: true,
                        icon: LucideIcons.users,
                        title: 'No meetings yet',
                        subtitle: 'Start an instant room or schedule one.',
                      ),
                    );
                  }
                  return Column(
                    children: meetings.take(8).map((m) {
                      final live = m.isLive;
                      return PremiumCard(
                        radius: 16,
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        onTap: () => _openMeeting(m),
                        child: Row(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: (live
                                        ? const Color(0xFF059669)
                                        : AppConstants.sunflowerYellow)
                                    .withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Icon(
                                live
                                    ? LucideIcons.radio
                                    : m.isEnded
                                        ? LucideIcons.checkCircle
                                        : LucideIcons.calendarClock,
                                size: 17,
                                color: live
                                    ? const Color(0xFF059669)
                                    : theme.colorScheme.primary,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(m.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodyMedium?.copyWith(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          color: theme.colorScheme.onSurface)),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${m.meetingCode} · ${m.status.toUpperCase()}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.4,
                                        color:
                                            theme.colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            Icon(LucideIcons.chevronRight,
                                size: 16,
                                color: theme.colorScheme.onSurfaceVariant),
                          ],
                        ),
                      );
                    }).toList(),
                  );
                },
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                      child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2))),
                ),
                error: (e, _) => PremiumCard(
                  radius: 16,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Icon(LucideIcons.wifiOff,
                          size: 16, color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text('Could not load meetings',
                            style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant)),
                      ),
                      TextButton(
                        onPressed: () => ref.invalidate(myMeetingsProvider),
                        child: const Text('RETRY'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildMeetingOption({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color tint,
    required VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    return Opacity(
      opacity: onTap == null ? 0.55 : 1,
      child: PremiumCard(
        radius: 16,
        padding: const EdgeInsets.all(14),
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: tint, size: 18),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          height: 1.3,
                          color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            Icon(LucideIcons.chevronRight,
                size: 16, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
