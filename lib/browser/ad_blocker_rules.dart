import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class AdBlockerRules {
  static const List<String> blockedDomains = [
    'doubleclick.net',
    'googlesyndication.com',
    'googleadservices.com',
    'adservice.google.com',
    'pagead2.googlesyndication.com',
    'adnxs.com',
    'popads.net',
    'popcash.net',
    'propellerads.com',
    'exoclick.com',
    'juicyads.com',
    'trafficjunky.net',
    'taboola.com',
    'outbrain.com',
    'criteo.com',
    'zedo.com',
    'adsterra.com',
  ];

  static bool shouldBlockUrl(String url) {
    final lower = url.toLowerCase();
    for (final domain in blockedDomains) {
      if (lower.contains(domain)) return true;
    }
    return false;
  }

  static List<ContentBlocker> buildContentBlockers() {
    return blockedDomains
        .map(
          (domain) => ContentBlocker(
            trigger: ContentBlockerTrigger(
              urlFilter: '.*${RegExp.escape(domain)}.*',
            ),
            action: ContentBlockerAction(
              type: ContentBlockerActionType.BLOCK,
            ),
          ),
        )
        .toList();
  }
}
