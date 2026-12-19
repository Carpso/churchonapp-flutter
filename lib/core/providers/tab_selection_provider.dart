import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One bottom-navigation tap: the branch index plus a monotonically
/// increasing tick, so tapping the SAME tab twice still notifies listeners.
typedef TabTap = ({int index, int tick});

/// Publishes bottom-nav taps to screens that the navigation shell keeps
/// alive. Without this, a kept-alive tab (e.g. Sermons, which loads once in
/// `initState`) never notices that new data arrived while it was hidden.
class TabSelectionNotifier extends Notifier<TabTap> {
  @override
  TabTap build() => (index: 0, tick: 0);

  void select(int index) => state = (index: index, tick: state.tick + 1);
}

final tabSelectionProvider =
    NotifierProvider<TabSelectionNotifier, TabTap>(TabSelectionNotifier.new);
