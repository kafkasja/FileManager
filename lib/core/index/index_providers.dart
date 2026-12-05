import 'dart:io';

import 'package:kfm/core/db/db_providers.dart';
import 'package:kfm/core/db/settings/app_settings.dart';
import 'package:kfm/core/files/file_source_provider.dart';
import 'package:kfm/core/index/index_query.dart';
import 'package:kfm/core/index/media_change_source.dart';
import 'package:kfm/core/index/media_index_dao.dart';
import 'package:kfm/core/index/media_indexer.dart';
import 'package:kfm/core/index/media_store_counts.dart';
import 'package:kfm/core/platform/host_platform.dart';
import 'package:kfm/core/platform/permissions/storage_access.dart';
import 'package:kfm/core/platform/permissions/storage_access_provider.dart';
import 'package:kfm/core/platform/volumes/volumes_providers.dart';
import 'package:kfm/core/platform/windows/index_roots.dart';
import 'package:kfm/core/platform/windows/shell_thumbnails.dart';
import 'package:kfm/core/thumbs/thumbnail_cache.dart';
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'index_providers.g.dart';

@Riverpod(keepAlive: true)
MediaIndexDao mediaIndexDao(Ref ref) =>
    MediaIndexDao(ref.watch(appDatabaseProvider));

bool _canSeeAllFiles(Ref ref) =>
    ref.read(storageAccessControllerProvider).value?.canSeeAllFiles ?? false;

/// Live MediaStore changes (Android), directory watchers over the index
/// roots (Windows, PL1). Empty elsewhere and in tests.
@Riverpod(keepAlive: true)
Raw<Stream<MediaChange>> mediaChanges(Ref ref) {
  final Stream<MediaChange> raw;
  if (Platform.isAndroid) {
    raw = photoManagerChanges();
  } else if (isWindowsHost) {
    raw = windowsDirectoryChanges(
      ref.watch(windowsIndexRootsProvider).watch(),
      pauses: ref.watch(watchPausesProvider),
    );
  } else {
    return const Stream.empty();
  }
  return raw.isBroadcast ? raw : raw.asBroadcastStream();
}

/// N7: Files-table changes (non-media files) from the native observer.
/// Empty off Android and in tests. The observer runs only while listened
/// (the share server's `ShareChangeTracker`).
@Riverpod(keepAlive: true)
Raw<Stream<FilesTableChange>> filesTableChanges(Ref ref) =>
    Platform.isAndroid ? filesTableChangeStream() : const Stream.empty();

/// What a storage-access change means for the index.
enum IndexTrigger { none, start, fullScan }

/// App start with access → [IndexTrigger.start] (incremental if a full scan
/// exists). Any change of what is visible later (media granted / limited /
/// re-granted, All files access turned on) → a full scan: an incremental
/// scan would miss older files that just became visible (seen on a device:
/// a scan during the permission dialog recorded an empty index).
IndexTrigger indexTriggerFor(StorageAccess? before, StorageAccess? now) {
  if (now == null || !now.canUseSwipe) return IndexTrigger.none;
  if (before == null) return IndexTrigger.start;
  final widened =
      before.media != now.media ||
      (!before.canSeeAllFiles && now.canSeeAllFiles);
  return widened ? IndexTrigger.fullScan : IndexTrigger.none;
}

/// Starts once storage access allows it (and rescans when it widens). The shell reads it so it exists for the app's lifetime.
@Riverpod(keepAlive: true)
MediaIndexer mediaIndexer(Ref ref) {
  final dao = ref.watch(mediaIndexDaoProvider);
  final volumes = ref.watch(volumesPlatformProvider);
  final indexer = MediaIndexer(
    dao: dao,
    // U1: rows of a detached SD card / USB stick are kept by scans.
    keepRoots: volumes == null ? null : () => readDetachedRoots(dao, volumes),
    source: ref.watch(fileSourceProvider),
    settings: ref.watch(settingsRepositoryProvider),
    canSeeAllFiles: () => _canSeeAllFiles(ref),
    changes: ref.watch(mediaChangesProvider),
    mediaStoreCounts: Platform.isAndroid ? photoManagerMediaCounts : null,
  );
  ref
    ..onDispose(indexer.dispose)
    ..listen(storageAccessControllerProvider, (previous, next) {
      switch (indexTriggerFor(previous?.value, next.value)) {
        case IndexTrigger.start:
          indexer.start().ignore();
        case IndexTrigger.fullScan:
          indexer.fullScan().ignore();
        case IndexTrigger.none:
          break;
      }
    }, fireImmediately: true);
  return indexer;
}

@Riverpod(keepAlive: true)
Stream<IndexStatus> indexStatus(Ref ref) async* {
  final indexer = ref.watch(mediaIndexerProvider);
  yield indexer.current;
  yield* indexer.status;
}

/// One page of a view. Non-media is hidden while All files access is off
/// (the rows stay in the index). Views refresh on `mediaIndexChanges`.
@riverpod
Future<IndexPage> indexPage(
  Ref ref,
  IndexQuery query, {
  IndexCursor? after,
}) async {
  ref.watch(mediaIndexChangesProvider);
  final canSeeAll =
      ref.watch(storageAccessControllerProvider).value?.canSeeAllFiles ?? false;
  final visible = query.visible(canSeeAllFiles: canSeeAll);
  if (visible == null) return IndexPage.empty;
  return await ref.watch(mediaIndexDaoProvider).page(visible, after: after);
}

/// Ticks (debounced) whenever the index changes.
@Riverpod(keepAlive: true)
Stream<int> mediaIndexChanges(Ref ref) =>
    ref.watch(mediaIndexDaoProvider).watchChanges();

/// Like [mediaIndexChanges], plus tag and favorite changes (B9).
@Riverpod(keepAlive: true)
Stream<int> indexAndTagChanges(Ref ref) =>
    ref.watch(mediaIndexDaoProvider).watchChanges(withTags: true);

/// Like [mediaIndexChanges], plus smart group members and EXIF rows (C5)
/// and AI labels (C3, the Documents group; C4 content search) and C2's
/// image signals (C4 `blurry`).
@Riverpod(keepAlive: true)
Stream<int> indexAndGroupChanges(Ref ref) =>
    ref.watch(mediaIndexDaoProvider).watchChanges(withGroups: true);

/// The change signal a view of [query] reloads on: tag/favorite (and C5
/// group) changes only matter when it filters on them.
ProviderListenable<AsyncValue<int>> changesFor(IndexQuery query) =>
    query.anyTagIds.isNotEmpty || query.favoritesOnly || query.tagged != null
    ? indexAndTagChangesProvider
    : query.smartGroupId != null ||
          query.selfiesOnly ||
          query.documentsGroup ||
          query.hasContentTerms
    ? indexAndGroupChangesProvider
    : mediaIndexChangesProvider;

@Riverpod(keepAlive: true)
Future<ThumbnailCache> thumbnailCache(Ref ref) async {
  final base = await getApplicationCacheDirectory();
  final settings = ref.watch(settingsRepositoryProvider);
  return DiskThumbnailCache(
    dir: Directory('${base.path}/thumbs'),
    generator: Platform.isAndroid
        ? androidThumbnailGenerator()
        : isWindowsHost
        ? shellThumbnailGenerator(ref.watch(windowsChannelProvider))
        : photoManagerThumbnail,
    maxDiskBytes: () async =>
        thumbCacheCapBytes(await settings.read(AppSettings.thumbCacheMaxMb)),
  );
}

/// The thumbnail cache cap for the stored MB value, clamped to 16 MB..1 TB
/// (Q6: a garbage row must not overflow or empty the cache on every write).
int thumbCacheCapBytes(int mb) => mb.clamp(16, 1 << 20) * 1024 * 1024;
