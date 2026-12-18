import 'package:material_ui/material_ui.dart';

import '../cloud/library_sync.dart';
import '../emby/emby.dart';
import 'app_controller.dart';
import 'library_views.dart';
import 'media_detail.dart';
import 'person_page.dart';
import 'playlists_view.dart';

/// What a page needs to show Emby items and to open the next page.
class BrowseScope {
  const BrowseScope({
    required this.controller,
    required this.account,
    required this.television,
    this.onChanged,
  });

  final AppController controller;

  /// The account whose server the items come from. Search across servers
  /// opens results with the account they were found on.
  final EmbyAccount account;
  final bool television;

  /// Called after favorites or watched state change, so lists can refresh.
  final VoidCallback? onChanged;

  EmbyApi get api => controller.api;
  LibraryActivity get activity => controller.activityFor(account.key);

  void changed() => onChanged?.call();

  BrowseScope withAccount(EmbyAccount account) => BrowseScope(
    controller: controller,
    account: account,
    television: television,
    onChanged: onChanged,
  );

  BrowseScope withChanged(VoidCallback? listener) => BrowseScope(
    controller: controller,
    account: account,
    television: television,
    onChanged: listener == null
        ? onChanged
        : () {
            onChanged?.call();
            listener();
          },
  );
}

/// Opens the page that suits [item]: details, a person, a genre, a library
/// or a folder.
Future<void> openItem(BuildContext context, BrowseScope scope, EmbyItem item) {
  final routeName = switch (item.type) {
    'Person' => 'person:演员 · ${item.name}',
    'Genre' => 'genre:类型 · ${item.name}',
    'CollectionFolder' || 'UserView' => 'library:媒体库 · ${item.name}',
    'Folder' => 'folder:文件夹 · ${item.name}',
    'Playlist' => 'playlist:播放列表 · ${item.name}',
    _ => 'detail:影片详情 · ${item.name}',
  };
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      settings: RouteSettings(name: routeName),
      builder: (_) => pageFor(scope, item),
    ),
  );
}

Widget pageFor(BrowseScope scope, EmbyItem item) => switch (item.type) {
  'Person' => PersonPage(scope: scope, person: item),
  'Genre' => ItemBrowserPage(
    scope: scope,
    title: item.name,
    query: EmbyQuery(genreIds: [item.id]),
  ),
  'CollectionFolder' || 'UserView' => LibraryPage(scope: scope, library: item),
  'Folder' => ItemBrowserPage(
    scope: scope,
    title: item.name,
    query: folderQuery(item.id),
  ),
  'Playlist' => PlaylistPage(scope: scope, playlist: item),
  _ => MediaDetailPage(
    controller: scope.controller,
    account: scope.account,
    item: item,
    television: scope.television,
    onChanged: scope.changed,
  ),
};

/// Lists a folder's direct children, folders first.
EmbyQuery folderQuery(String folderId) => EmbyQuery(
  parentId: folderId,
  recursive: false,
  includeTypes: const [],
  sortBy: const ['IsFolder', 'SortName'],
);

/// Opens a titled grid of the items matching [query].
Future<void> openQuery(
  BuildContext context,
  BrowseScope scope, {
  required String title,
  required EmbyQuery query,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => ItemBrowserPage(scope: scope, title: title, query: query),
  ),
);
