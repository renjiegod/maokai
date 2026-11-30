import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import 'library_views.dart';
import 'navigation.dart';

/// An actor's or director's filmography on this server.
class PersonPage extends StatelessWidget {
  const PersonPage({super.key, required this.scope, required this.person});

  final BrowseScope scope;
  final EmbyItem person;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(person.name)),
    body: SafeArea(
      top: false,
      child: CatalogView(
        api: scope.api,
        account: scope.account,
        television: scope.television,
        revision: 0,
        autofocus: scope.television,
        emptyTitle: '这个服务器上没有 TA 的作品',
        load: (offset, cancelToken) => scope.api.browse(
          scope.account,
          EmbyQuery(
            personIds: [person.id],
            sortBy: const ['ProductionYear', 'SortName'],
            descending: true,
          ),
          startIndex: offset,
          cancelToken: cancelToken,
        ),
        onOpen: (item) => openItem(context, scope, item),
      ),
    ),
  );
}
