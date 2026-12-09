from pathlib import Path
p = Path("lib/core/services/lockdown_service.dart")
s = p.read_text(encoding="utf-8")
old = """  Future<bool> isSystemLocked() async {
    try {
      final result = await _supabase.client.rpc('is_system_locked');
      return result as bool? ?? false;
    } catch (_) {
      return false;
    }
  }"""
new = """  Future<bool> isSystemLocked() async {
    // Fail open: this must never block the app when the RPC is unavailable for
    // anon sessions, denied by RLS, or transient during auth changes.
    try {
      final result = await _supabase.client.rpc('is_system_locked');
      return result as bool? ?? false;
    } catch (_) {
      return false;
    }
  }"""
if old not in s:
    print('NOT FOUND lockdown')
    raise SystemExit(1)
p.write_text(s.replace(old,new), encoding='utf-8')
print('lockdown ok')
