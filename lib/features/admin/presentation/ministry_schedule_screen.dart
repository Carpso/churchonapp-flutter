import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:intl/intl.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/app_error_view.dart';
import '../data/ministry_schedule_service.dart';

class MinistryScheduleScreen extends ConsumerStatefulWidget {
  const MinistryScheduleScreen({super.key});

  @override
  ConsumerState<MinistryScheduleScreen> createState() => _MinistryScheduleScreenState();
}

class _MinistryScheduleScreenState extends ConsumerState<MinistryScheduleScreen> {
  DateTime _currentMonth = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime? _selectedDay;

  @override
  Widget build(BuildContext context) {
    final tenant = ref.watch(currentTenantProvider);
    if (tenant == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: const Center(child: Text('Select a church first')),
      );
    }

    final key = ministryMonthKey(tenant.id, _currentMonth);
    final schedulesAsync = ref.watch(ministryScheduleMonthProvider(key));

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Ministry Schedule'),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        foregroundColor: Colors.black87,
        leading: IconButton(
          icon: const Icon(LucideIcons.chevronLeft),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: schedulesAsync.when(
        data: (schedules) => _buildBody(context, schedules, tenant.id),
        loading: () => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text('Loading ministry schedule...', style: TextStyle(color: Colors.grey[600])),
          ]),
        ),
        error: (e, st) => AppErrorView(
          error: e,
          onRetry: () => ref.invalidate(
            ministryScheduleMonthProvider(ministryMonthKey(tenant.id, _currentMonth)),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showScheduleForm(tenant.id, null),
        backgroundColor: Colors.amber,
        child: const Icon(LucideIcons.plus, color: Colors.white),
      ),
    );
  }

  Widget _buildBody(BuildContext context, List<MinistryScheduleEntry> schedules, String tenantId) {
    return Column(
      children: [
        _buildMonthNavigation(),
        Expanded(
          child: schedules.isEmpty
              ? _buildEmptyState()
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 100),
                  children: [
                    _buildCalendarGrid(schedules),
                    if (_selectedDay != null) ...[
                      const SizedBox(height: 20),
                      _buildSelectedDayHeader(),
                      if (_selectedSchedules(schedules).isEmpty)
                        _buildNoScheduleForDay()
                      else
                        ..._selectedSchedules(schedules).map((e) => _buildScheduleCard(e, tenantId)),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  List<MinistryScheduleEntry> _selectedSchedules(List<MinistryScheduleEntry> schedules) {
    if (_selectedDay == null) return [];
    return schedules.where((s) =>
        s.date.year == _selectedDay!.year &&
        s.date.month == _selectedDay!.month &&
        s.date.day == _selectedDay!.day).toList();
  }

  Widget _buildMonthNavigation() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            icon: const Icon(LucideIcons.chevronLeft),
            onPressed: () => setState(() {
              _currentMonth = DateTime(_currentMonth.year, _currentMonth.month - 1);
              _selectedDay = null;
            }),
          ),
          Text(
            DateFormat('MMMM yyyy').format(_currentMonth),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          IconButton(
            icon: const Icon(LucideIcons.chevronRight),
            onPressed: () => setState(() {
              _currentMonth = DateTime(_currentMonth.year, _currentMonth.month + 1);
              _selectedDay = null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildCalendarGrid(List<MinistryScheduleEntry> schedules) {
    final daysInMonth = DateTime(_currentMonth.year, _currentMonth.month + 1, 0).day;
    final firstWeekday = DateTime(_currentMonth.year, _currentMonth.month, 1).weekday % 7;

    final scheduledDates = schedules
        .where((s) => s.date.year == _currentMonth.year && s.date.month == _currentMonth.month)
        .map((s) => s.date.day)
        .toSet();

    final today = DateTime.now();

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
                .map((d) => Expanded(
                      child: Center(
                        child: Text(d, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey[500])),
                      ),
                    ))
                .toList(),
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              // Real cell width so empty leading/trailing cells keep the
              // weekday columns aligned (they used to be SizedBox(0, 0),
              // which shifted every date onto the wrong weekday).
              final cellWidth = constraints.maxWidth / 7;
              return Wrap(
                children: List.generate(42, (index) {
                  final day = index - firstWeekday + 1;
                  if (day < 1 || day > daysInMonth) {
                    return SizedBox(width: cellWidth, height: 44);
                  }

                  final isSelected = _selectedDay != null &&
                      _selectedDay!.day == day &&
                      _selectedDay!.month == _currentMonth.month;
                  final isToday = today.year == _currentMonth.year &&
                      today.month == _currentMonth.month &&
                      today.day == day;
                  final hasSchedule = scheduledDates.contains(day);

                  return SizedBox(
                    width: cellWidth,
                    height: 44,
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _selectedDay = DateTime(_currentMonth.year, _currentMonth.month, day);
                      }),
                      child: Container(
                        margin: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: isSelected ? Colors.amber : null,
                          shape: BoxShape.circle,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '$day',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: isSelected || isToday ? FontWeight.bold : FontWeight.normal,
                                color: isSelected ? Colors.white : (isToday ? Colors.amber : Colors.black87),
                              ),
                            ),
                            if (hasSchedule)
                              Container(
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(
                                  color: Colors.amber,
                                  shape: BoxShape.circle,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedDayHeader() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(LucideIcons.calendar, size: 16, color: Colors.amber),
          ),
          const SizedBox(width: 12),
          Text(
            DateFormat('EEEE, MMMM d, yyyy').format(_selectedDay!),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Widget _buildNoScheduleForDay() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      child: Column(
        children: [
          Icon(LucideIcons.calendarX, size: 40, color: Colors.grey[300]),
          const SizedBox(height: 12),
          Text('No ministries scheduled for this day',
              style: TextStyle(color: Colors.grey[500], fontSize: 14)),
        ],
      ),
    );
  }

  Widget _buildScheduleCard(MinistryScheduleEntry entry, String tenantId) {
    final timeString = entry.time.format(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(15),
            ),
            child: const Icon(LucideIcons.church, color: Colors.amber, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.ministryName,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                const SizedBox(height: 6),
                _buildInfoRow(LucideIcons.clock, timeString),
                const SizedBox(height: 2),
                if (entry.location.isNotEmpty)
                  _buildInfoRow(LucideIcons.mapPin, entry.location),
                if (entry.leader.isNotEmpty)
                  _buildInfoRow(LucideIcons.user, entry.leader),
              ],
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: () => _showScheduleForm(tenantId, entry),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).primaryColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(LucideIcons.edit2, size: 16, color: Theme.of(context).primaryColor),
                ),
              ),
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () => _confirmDelete(entry, tenantId),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(LucideIcons.trash2, size: 16, color: Colors.red),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 12, color: Colors.grey[500]),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(color: Colors.grey[600], fontSize: 12)),
      ],
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(LucideIcons.calendarDays, size: 64, color: Colors.grey[300]),
          const SizedBox(height: 20),
          Text('No schedules yet', style: TextStyle(color: Colors.grey[500], fontSize: 16)),
          const SizedBox(height: 8),
          Text('Tap + to add a ministry schedule', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        ],
      ),
    );
  }

  void _confirmDelete(MinistryScheduleEntry entry, String tenantId) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Schedule'),
        content: Text('Remove "${entry.ministryName}" from this schedule?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              final service = ref.read(ministryScheduleServiceProvider);
              try {
                final done = await service.delete(entry.id);
                if (!mounted) return;
                ref.invalidate(ministryScheduleMonthProvider(ministryMonthKey(tenantId, _currentMonth)));
                if (ctx.mounted) Navigator.pop(ctx);
                if (!done) {
                  showAppSnackBar(context, 'That schedule entry was already removed.',
                      status: AppStatus.warning);
                }
              } catch (e) {
                debugPrint('[MinistrySchedule] delete failed: $e');
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  showAppSnackBar(context, 'Could not remove the schedule entry. Please try again.',
                      status: AppStatus.error);
                }
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Remove', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _showScheduleForm(String tenantId, MinistryScheduleEntry? existing) async {
    final isEditing = existing != null;
    final ministryNameController = TextEditingController(text: existing?.ministryName ?? '');
    final locationController = TextEditingController(text: existing?.location ?? '');
    final leaderController = TextEditingController(text: existing?.leader ?? '');
    final notesController = TextEditingController(text: existing?.notes ?? '');
    final selectedDate = ValueNotifier<DateTime>(existing?.date ?? DateTime.now());
    final selectedTime = ValueNotifier<TimeOfDay>(existing?.time ?? const TimeOfDay(hour: 9, minute: 0));
    final selectedEndTime = ValueNotifier<TimeOfDay?>(existing?.endTime);
    var recurrence = existing?.recurrence ?? 'none';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Container(
              height: MediaQuery.of(context).size.height * 0.75,
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor,
                borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
              ),
              child: Column(
                children: [
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(color: Colors.grey[300], borderRadius: BorderRadius.circular(2)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            isEditing ? 'Edit Schedule' : 'New Schedule Entry',
                            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(LucideIcons.x),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 40),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildFormField('Ministry Name', ministryNameController, LucideIcons.church),
                          const SizedBox(height: 16),
                          ValueListenableBuilder<DateTime>(
                            valueListenable: selectedDate,
                            builder: (context, date, _) => _buildDatePicker(date, (d) => selectedDate.value = d),
                          ),
                          const SizedBox(height: 16),
                          ValueListenableBuilder<TimeOfDay>(
                            valueListenable: selectedTime,
                            builder: (context, time, _) => _buildTimePicker(time, (t) => selectedTime.value = t),
                          ),
                          const SizedBox(height: 16),
                          ValueListenableBuilder<TimeOfDay?>(
                            valueListenable: selectedEndTime,
                            builder: (context, endTime, _) => _buildTimePicker(
                              endTime ?? const TimeOfDay(hour: 11, minute: 0),
                              (t) => selectedEndTime.value = t,
                              label: 'End time (optional)',
                              icon: LucideIcons.clock,
                              onClear: endTime == null ? null : () => selectedEndTime.value = null,
                            ),
                          ),
                          const SizedBox(height: 16),
                          _buildFormField('Location', locationController, LucideIcons.mapPin),
                          const SizedBox(height: 16),
                          _buildFormField('Leader', leaderController, LucideIcons.user),
                          const SizedBox(height: 16),
                          _buildFormField('Notes (optional)', notesController, LucideIcons.fileText),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              const Text('Repeats', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87)),
                              const Spacer(),
                              DropdownButton<String>(
                                value: recurrence,
                                items: const [
                                  DropdownMenuItem(value: 'none', child: Text('Does not repeat')),
                                  DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
                                  DropdownMenuItem(value: 'monthly', child: Text('Monthly')),
                                ],
                                onChanged: (v) => setSheetState(() => recurrence = v ?? 'none'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 30),
                          SizedBox(
                            width: double.infinity,
                            height: 50,
                               child: ElevatedButton(
            onPressed: () async {
                                 final name = ministryNameController.text.trim();
                                 if (name.isEmpty) {
                                   showAppSnackBar(context, 'Please enter a ministry name.',
                                       status: AppStatus.warning);
                                   return;
                                 }
                                 final service = ref.read(ministryScheduleServiceProvider);
                                 final notes = notesController.text.trim();
                                 try {
                                   if (existing != null) {
                                     final ok = await service.update(
                                       existing.id,
                                       ministryName: name,
                                       date: selectedDate.value,
                                       time: selectedTime.value,
                                       endTime: selectedEndTime.value,
                                       clearEndTime: selectedEndTime.value == null,
                                       location: locationController.text.trim(),
                                       leader: leaderController.text.trim(),
                                       notes: notes,
                                       clearNotes: notes.isEmpty,
                                       recurrence: recurrence,
                                     );
                                     if (!ok) {
                                       throw Exception('not updated');
                                     }
                                   } else {
                                     await service.create(
                                       tenantId: tenantId,
                                       ministryName: name,
                                       date: selectedDate.value,
                                       time: selectedTime.value,
                                       endTime: selectedEndTime.value,
                                       location: locationController.text.trim(),
                                       leader: leaderController.text.trim(),
                                       notes: notes.isEmpty ? null : notes,
                                       recurrence: recurrence,
                                     );
                                   }
                                    ref.invalidate(ministryScheduleMonthProvider(ministryMonthKey(tenantId, _currentMonth)));
                                    if (!ctx.mounted) return;
                                    Navigator.pop(ctx);
                                 } catch (e) {
                                   debugPrint('[MinistrySchedule] save failed: $e');
                                   if (!ctx.mounted) return;
                                   showAppSnackBar(ctx, 'Could not save the schedule entry. Please try again.',
                                       status: AppStatus.error);
                                 }
                               },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                              ),
                              child: Text(
                                isEditing ? 'Update Schedule' : 'Save Schedule',
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    ministryNameController.dispose();
    locationController.dispose();
    leaderController.dispose();
    notesController.dispose();
    selectedDate.dispose();
    selectedTime.dispose();
    selectedEndTime.dispose();
  }

  Widget _buildFormField(String label, TextEditingController controller, IconData icon) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87)),
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(15),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 5)],
          ),
          child: TextField(
            controller: controller,
            decoration: InputDecoration(
              prefixIcon: Icon(icon, size: 18, color: Colors.grey),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDatePicker(DateTime date, ValueChanged<DateTime> onChanged) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Date', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87)),
        const SizedBox(height: 6),
        GestureDetector(
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: date,
              firstDate: DateTime(2020),
              lastDate: DateTime(2035),
            );
            if (picked != null) onChanged(picked);
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(15),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 5)],
            ),
            child: Row(
              children: [
                const Icon(LucideIcons.calendar, size: 18, color: Colors.grey),
                const SizedBox(width: 12),
                Text(
                  DateFormat('MMM d, yyyy').format(date),
                  style: const TextStyle(fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTimePicker(
    TimeOfDay time,
    ValueChanged<TimeOfDay> onChanged, {
    String label = 'Time',
    IconData icon = LucideIcons.clock,
    VoidCallback? onClear,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.black87)),
        const SizedBox(height: 6),
        GestureDetector(
          onTap: () async {
            final picked = await showTimePicker(context: context, initialTime: time);
            if (picked != null) onChanged(picked);
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(15),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 5)],
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: Colors.grey),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    time.format(context),
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
                if (onClear != null)
                  GestureDetector(
                    onTap: onClear,
                    child: const Icon(LucideIcons.x, size: 16, color: Colors.grey),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
