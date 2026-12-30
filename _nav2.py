p = r"D:\Explorer\MAYUNDO\KEY PROJECTS\churchonapp_flutter\lib\features\auth\presentation\select_church_screen.dart"
s = open(p).read()
old = """      // Navigate synchronously now that the redirect is guaranteed not to
      // fight us (it returns null while an explicit switch is fresh). Relying
      // on a post-frame callback was unreliable: if the widget unmounted
      // before the next frame the callback could be dropped and the screen
      // stayed on /select-church looking frozen.
      if (redirect != null && redirect.isNotEmpty) {
        router.go(Uri.decodeComponent(redirect));
      } else if (navigator.canPop()) {
        // The select-church screen was pushed on top of the current route
        // (Navigator.push). Pop it first: go() alone cannot dismiss a
        // raw-pushed route on the branch navigator.
        navigator.pop();
        // Always land on the new type's surface after a switch, even for a
        // same-type switch or a first selection (previousType may be null):
        // otherwise the underlying route of the OLD tenant stays visible.
        router.go(target);
      } else {
        router.go(target);
      }
      // Profile refresh is triggered automatically by the tenant-id change
      // (ProfileNotifier.build watches currentTenantProvider). Do NOT
      // invalidate here: an extra rebuild mid-navigation froze the browser tab.
      return;"""
new = """      // Navigate synchronously now that the redirect is guaranteed not to
      // fight us (it returns null while an explicit switch is fresh). Relying
      // on a post-frame callback was unreliable: if the widget unmounted
      // before the next frame the callback could be dropped and the screen
      // stayed on /select-church looking frozen.
      try {
        if (redirect != null && redirect.isNotEmpty) {
          router.go(Uri.decodeComponent(redirect));
        } else if (navigator.canPop()) {
          // The select-church screen was pushed on top of the current route
          // (Navigator.push). Capture the underlying route first.
          final underlying = router.routerDelegate.currentConfiguration.uri.path;
          navigator.pop();
          // Only navigate if the underlying route is not already the target:
          // a redundant router.go() on top of a just-popped raw route was
          // freezing the browser tab.
          if (underlying != target) {
            router.go(target);
          }
        } else {
          router.go(target);
        }
      } catch (e) {
        debugPrint('TENANT NAV ERROR: $e');
        router.go(target);
      }
      // Profile refresh is triggered automatically by the tenant-id change
      // (ProfileNotifier.build watches currentTenantProvider). Do NOT
      // invalidate here: an extra rebuild mid-navigation froze the browser tab.
      return;"""
assert old in s
s = s.replace(old, new, 1)
open(p, "w").write(s)
print("done")
