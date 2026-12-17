import 'package:flutter/material.dart';

import 'data/local_store.dart';
import 'services/api_client.dart';
import 'services/google_drive_service.dart';
import 'services/presence_service.dart';
import 'services/sync_service.dart';
import 'ui/app_theme.dart';
import 'ui/library_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final localStore = await LocalStore.open();
  final api = ApiClient(onSessionRefreshed: localStore.saveSession);
  final syncService = SyncService(api: api, localStore: localStore);
  final presenceService = PresenceService(api: api);
  final driveService = GoogleDriveRomService(localStore: localStore);

  runApp(GbaLinkSyncApp(
    localStore: localStore,
    api: api,
    syncService: syncService,
    presenceService: presenceService,
    driveService: driveService,
  ));
}

class GbaLinkSyncApp extends StatelessWidget {
  final LocalStore localStore;
  final ApiClient api;
  final SyncService syncService;
  final PresenceService presenceService;
  final GoogleDriveRomService driveService;

  const GbaLinkSyncApp({
    super.key,
    required this.localStore,
    required this.api,
    required this.syncService,
    required this.presenceService,
    required this.driveService,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GBA LinkSync',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: LibraryScreen(
        localStore: localStore,
        api: api,
        syncService: syncService,
        presenceService: presenceService,
        driveService: driveService,
      ),
    );
  }
}
