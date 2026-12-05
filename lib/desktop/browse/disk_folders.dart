import 'package:kfm/core/files/disk_folders.dart';
import 'package:kfm/core/index/index_providers.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

export 'package:kfm/core/files/disk_folders.dart';

part 'disk_folders.g.dart';

@riverpod
DiskFolderLister diskFolderLister(Ref ref) => listDiskFolders;

/// [folder]'s subfolders on disk; listed again when the index changes and
/// whenever the folder is opened again.
@riverpod
Future<List<DiskFolder>> desktopDiskFolders(Ref ref, String folder) async {
  ref.watch(mediaIndexChangesProvider);
  return await ref.watch(diskFolderListerProvider)(folder);
}
