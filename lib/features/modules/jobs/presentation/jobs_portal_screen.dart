import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../data/jobs_service.dart';
import '../data/job_model.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';

class JobsPortalScreen extends ConsumerStatefulWidget {
  const JobsPortalScreen({super.key});

  @override
  ConsumerState<JobsPortalScreen> createState() => _JobsPortalScreenState();
}

class _JobsPortalScreenState extends ConsumerState<JobsPortalScreen> {
  String _query = '';
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final jobsAsync = ref.watch(jobsPortalProvider);
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Jobs & Volunteering", style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(jobsPortalProvider),
        child: jobsAsync.when(
          data: (jobs) {
            final q = _query.trim().toLowerCase();
            final filtered = q.isEmpty
                ? jobs
                : jobs.where((job) {
                    final hay = '${job.title} ${job.company} ${job.type} ${job.location}'.toLowerCase();
                    return hay.contains(q);
                  }).toList();
            return ListView(
              padding: const EdgeInsets.all(25),
              children: [
                _buildHeader(context),
                const SizedBox(height: 20),
                TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Search jobs, companies, location...',
                    prefixIcon: const Icon(LucideIcons.search, size: 18),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(LucideIcons.x, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          ),
                    filled: true,
                    fillColor: theme.colorScheme.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.dividerColor.withValues(alpha: 0.2)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.dividerColor.withValues(alpha: 0.2)),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text("Latest Openings", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    Text(
                      "${filtered.length} found",
                      style: TextStyle(color: Colors.grey.shade500, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 15),
                ...filtered.map((job) => _buildJobCard(context, job)),
                if (filtered.isEmpty)
                  _buildEmptyState(hasQuery: q.isNotEmpty),
              ],
            );
          },
          loading: () => const ListSkeleton(),
          error: (e, st) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(LucideIcons.alertCircle, size: 42, color: Colors.grey),
                  const SizedBox(height: 12),
                  const Text('Could not load jobs', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text('$e', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: () => ref.invalidate(jobsPortalProvider),
                    icon: const Icon(LucideIcons.refreshCw, size: 16),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/jobs/post'),
        backgroundColor: Colors.black,
        child: const Icon(LucideIcons.plus, color: Colors.white),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [BoxShadow(color: Theme.of(context).primaryColor.withValues(alpha: 0.3), blurRadius: 20, offset: const Offset(0, 10))],
      ),
      child: const Row(
        children: [
          Icon(LucideIcons.briefcase, color: Colors.white, size: 40),
          SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Serve Your Community", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
                SizedBox(height: 5),
                Text("Find faith-centered employment and volunteer opportunities.", style: TextStyle(color: Colors.white70, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState({bool hasQuery = false}) {
    return Center(
      child: Column(
        children: [
          const SizedBox(height: 50),
          Icon(LucideIcons.searchX, size: 64, color: Colors.grey.shade300),
          const SizedBox(height: 20),
          Text(hasQuery ? "No matching jobs" : "No openings right now",
              style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          Text(
            hasQuery ? "Try a different search." : "Check back later for new opportunities.",
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildJobCard(BuildContext context, Job job) {
    final isVolunteer = job.type == "Volunteer";
    return Container(
      margin: const EdgeInsets.only(bottom: 15),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).dividerColor.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Theme.of(context).primaryColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(15)),
                child: Icon(
                  job.type == "Volunteer" ? LucideIcons.heart : LucideIcons.briefcase, 
                  color: Theme.of(context).primaryColor, size: 24
                ),
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(job.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 5),
                    Text(job.company, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                  ],
                ),
              ),
              // COA team moderation: remove a spam/closed posting. The DELETE
              // policy allows platform staff; `.select('id')` proves the row
              // was really removed.
              if (ref.watch(profileProvider).value?.isEmployee == true)
                IconButton(
                  tooltip: 'Delete job (COA)',
                  icon: const Icon(LucideIcons.trash2, size: 18, color: Colors.red),
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete this job?'),
                        content: Text(job.title),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('DELETE', style: TextStyle(color: Colors.red)),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    try {
                      final rows = await Supabase.instance.client
                          .from('jobs')
                          .delete()
                          .eq('id', job.id)
                          .select('id');
                      ref.invalidate(jobsPortalProvider);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text((rows as List).isEmpty ? 'Could not delete (not permitted).' : 'Job deleted'),
                          backgroundColor: (rows as List).isEmpty ? Colors.red : Colors.green,
                        ),
                      );
                    } catch (e) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Delete failed: $e'), backgroundColor: Colors.red),
                      );
                    }
                  },
                ),
            ],
          ),
          const SizedBox(height: 15),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: isVolunteer ? Colors.green.withValues(alpha: 0.1) : Theme.of(context).primaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  job.type, 
                  style: TextStyle(color: isVolunteer ? Colors.green : Theme.of(context).primaryColor, fontWeight: FontWeight.bold, fontSize: 12)
                ),
              ),
              ElevatedButton(
                onPressed: () => context.push('/jobs/details', extra: job),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.secondary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text("View Details", style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

