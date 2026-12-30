p = r"D:\Explorer\MAYUNDO\KEY PROJECTS\churchonapp_flutter\lib\features\auth\presentation\select_church_screen.dart"
s = open(p).read()
old = """      // Refresh profile after navigation. Defer it to a microtask so the
      // navigation transition is not blocked by the profile fetch (which can
      // take several seconds and is what made the switch look frozen). `container`
      // stays safe after this screen unmounts; `ref` would not.
      Future.microtask(() => container.invalidate(profileProvider));
      return;"""
new = """      // Profile refresh is triggered automatically by the tenant-id change
      // (ProfileNotifier.build watches currentTenantProvider). Do NOT
      // invalidate here: an extra rebuild mid-navigation froze the browser tab.
      return;"""
assert old in s
s = s.replace(old, new, 1)
open(p, "w").write(s)
print("done")
