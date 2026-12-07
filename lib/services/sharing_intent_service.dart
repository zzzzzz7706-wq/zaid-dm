import 'dart:async';
import 'dart:io';

import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../core/utils/formatters.dart';

class SharingIntentService {
  StreamSubscription<List<SharedMediaFile>>? _sub;

  void startListening(void Function(String sharedUrl) onUrlReceived) {
    if (!Platform.isAndroid && !Platform.isIOS) return;

    _sub?.cancel();

    // Warm start / app in memory
    _sub = ReceiveSharingIntent.instance.getMediaStream().listen(
      (List<SharedMediaFile> files) {
        if (files.isNotEmpty) {
          _processSharedItems(files, onUrlReceived);
          ReceiveSharingIntent.instance.reset();
        }
      },
      onError: (_) {},
    );

    // Cold start / launched via Share Sheet
    ReceiveSharingIntent.instance.getInitialMedia().then(
      (List<SharedMediaFile> files) {
        if (files.isNotEmpty) {
          _processSharedItems(files, onUrlReceived);
          ReceiveSharingIntent.instance.reset();
        }
      },
    ).catchError((_) {});
  }

  void _processSharedItems(
    List<SharedMediaFile> files,
    void Function(String sharedUrl) onUrlReceived,
  ) {
    for (final item in files) {
      final candidates = [
        item.path,
        if (item.message != null) item.message!,
      ];
      for (final raw in candidates) {
        final extracted = Formatters.extractFirstUrl(raw);
        if (extracted != null && extracted.isNotEmpty) {
          onUrlReceived(extracted);
          return;
        }
      }
    }
  }

  void dispose() {
    _sub?.cancel();
  }
}
