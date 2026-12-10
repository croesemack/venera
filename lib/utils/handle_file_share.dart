import 'dart:io';

import 'package:flutter/services.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/utils/cbz.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

const _supportedExtensions = ['cbz', 'zip', '7z', 'cb7'];

bool _listening = false;
bool _importing = false;
final List<String> _pending = [];

/// Receive comic archives shared from other apps and import them locally.
void handleFileShare() {
  if (_listening || (!App.isAndroid && !App.isIOS && !App.isDesktop)) {
    return;
  }
  _listening = true;
  const channel = EventChannel('venera/file_share');
  channel.receiveBroadcastStream().listen((event) {
    if (event is String && event.isNotEmpty) {
      _enqueue(event);
    } else if (event is List) {
      for (final item in event) {
        if (item is String && item.isNotEmpty) {
          _enqueue(item);
        }
      }
    }
  }, onError: (e, s) {
    Log.error("Import Shared Comic", e.toString(), s);
  });
}

void _enqueue(String path) {
  if (!_pending.contains(path)) {
    _pending.add(path);
  }
  _drain();
}

Future<void> _drain() async {
  if (_importing) return;
  _importing = true;
  try {
    while (App.mainNavigatorKey?.currentContext == null) {
      await Future.delayed(const Duration(milliseconds: 200));
    }
    while (_pending.isNotEmpty) {
      final path = _pending.removeAt(0);
      await _importOne(path);
    }
  } finally {
    _importing = false;
    if (_pending.isNotEmpty) {
      _drain();
    }
  }
}

Future<void> _importOne(String rawPath) async {
  final path = _normalizePath(rawPath);
  final file = File(path);
  final extension = path.split('.').last.toLowerCase();
  if (!_supportedExtensions.contains(extension)) {
    App.rootContext.showMessage(
      message: "Unsupported comic file: @a".tlParams({'a': extension}),
    );
    return;
  }
  if (!file.existsSync()) {
    App.rootContext.showMessage(message: "Shared file not found".tl);
    return;
  }

  var controller = showLoadingDialog(
    App.rootContext,
    allowCancel: false,
    message: "Importing shared comic".tl,
  );
  try {
    final comic = await CBZ.import(file);
    final id = LocalManager().findValidId(comic.comicType);
    await LocalManager().add(comic, id);
    App.rootContext.showMessage(
      message: "Imported @a comics".tlParams({'a': 1}),
    );
  } catch (e, s) {
    Log.error("Import Shared Comic", e.toString(), s);
    App.rootContext.showMessage(message: e.toString());
  } finally {
    controller.close();
    if (rawPath.startsWith('content://') ||
        path.contains('${Platform.pathSeparator}shared_comics${Platform.pathSeparator}')) {
      await file.deleteIgnoreError();
    }
  }
}

String _normalizePath(String path) {
  if (path.startsWith('file://')) {
    return Uri.parse(path).toFilePath();
  }
  return path;
}
