import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'navigation.dart';
import 'widgets.dart';

/// Signed-in users share a personal list, even when sharing an Emby login.
class FavoriteButton extends StatefulWidget {
  const FavoriteButton({super.key, required this.scope, required this.item});

  final BrowseScope scope;
  final EmbyItem item;

  @override
  State<FavoriteButton> createState() => _FavoriteButtonState();
}

class _FavoriteButtonState extends State<FavoriteButton> {
  bool _busy = false;
  bool? _guestValue;
  Future<bool>? _saved;

  @override
  void initState() {
    super.initState();
    widget.scope.activity.favoritesChanged.addListener(_refresh);
    _load();
  }

  @override
  void didUpdateWidget(FavoriteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope.activity != widget.scope.activity ||
        oldWidget.item.id != widget.item.id) {
      oldWidget.scope.activity.favoritesChanged.removeListener(_refresh);
      widget.scope.activity.favoritesChanged.addListener(_refresh);
      _load();
    }
  }

  @override
  void dispose() {
    widget.scope.activity.favoritesChanged.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() => setState(_load);

  void _load() {
    _guestValue = null;
    final activity = widget.scope.activity;
    final id = widget.item.id;
    _saved = activity.owner == null
        ? null
        : activity.favoriteTimes().then((times) => (times[id] ?? 0) > 0);
    _saved?.ignore();
  }

  Future<void> _toggle(bool value, int? owner) async {
    final scope = widget.scope;
    final item = widget.item;
    final activity = scope.activity;
    if (_busy || owner != activity.owner) return;
    setState(() => _busy = true);
    try {
      if (owner != null) {
        await activity.saveFavorites(owner, [item], remove: !value);
      } else {
        await activity.edit(
          () => scope.api.setFavorite(scope.account, item.id, value),
          itemId: item.id,
          favorite: value,
        );
        if (mounted && activity.owner == null) {
          _guestValue = value;
          scope.changed();
        }
      }
    } catch (error, stack) {
      final failure = recordFailure(error, stack, operation: '更新收藏');
      if (mounted) showFailure(context, failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.scope.activity.owner;
    if (owner == null) {
      return _button(_guestValue ?? widget.item.userData.isFavorite, null);
    }
    return FutureBuilder<bool>(
      key: ValueKey((owner, widget.scope.account.key, widget.item.id)),
      future: _saved,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return OutlinedButton.icon(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('重试读取收藏'),
          );
        }
        return _button(snapshot.data, owner);
      },
    );
  }

  Widget _button(bool? favorite, int? owner) => OutlinedButton.icon(
    onPressed: _busy || favorite == null
        ? null
        : () => _toggle(!favorite, owner),
    icon: Icon(
      favorite == true
          ? Icons.bookmark_rounded
          : Icons.bookmark_outline_rounded,
    ),
    label: Text(favorite == true ? '已收藏' : '收藏'),
  );
}
