import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../browser/screens/smart_browser_tab.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/file_category.dart';
import '../../extractor/models/extracted_media.dart';
import '../../extractor/widgets/quality_picker_sheet.dart';
import '../../services/native_file_service.dart';
import '../providers/app_providers.dart';
import '../widgets/add_download_sheet.dart';
import '../widgets/batch_download_sheet.dart';
import '../widgets/developer_welcome_dialog.dart';
import '../widgets/download_card.dart';
import '../widgets/empty_state_view.dart';
import 'settings_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  final TextEditingController _quickInputCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();

  bool _isSearching = false;
  String _searchQuery = '';
  String _lastPromptedClipboardUrl = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      ref.read(sharingIntentServiceProvider).startListening(_handleSharedUrl);
      // Show First-Launch Welcome Dialog ("تطوير زيد الريمي 770158410")
      await DeveloperWelcomeDialog.showIfFirstLaunch(
        context,
        ref.read(settingsStorageProvider),
      );
      if (mounted) {
        await _checkClipboardForDownloadableUrl();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _quickInputCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkClipboardForDownloadableUrl();
    }
  }

  /// 1DM Smart Clipboard Monitor: auto-detects newly copied links when returning to Zaid DM.
  Future<void> _checkClipboardForDownloadableUrl() async {
    if (!mounted) return;
    final settings = ref.read(settingsProvider);
    if (!settings.clipboardMonitorEnabled) return;

    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final raw = data?.text?.trim() ?? '';
      if (raw.isEmpty) return;

      final match =
          RegExp(r'https?://[^\s<>"]+', caseSensitive: false).firstMatch(raw);
      if (match == null) return;

      final url = match.group(0)!.trim();
      if (url == _lastPromptedClipboardUrl) return;

      final existingTasks = ref.read(downloadsProvider);
      if (existingTasks.any((t) => t.url == url)) return;

      final isSocial = SocialPlatform.isSupportedSocialUrl(url);
      final lower = url.toLowerCase();
      final looksDownloadable = isSocial ||
          lower.contains('mediafire.com') ||
          lower.contains('drive.google.com') ||
          RegExp(
            r'\.(mp4|mkv|webm|mp3|m4a|apk|zip|rar|7z|pdf|iso|bin|exe|tar|gz)(\?|$)',
          ).hasMatch(lower);

      if (!looksDownloadable) return;
      _lastPromptedClipboardUrl = url;

      // Pre-warm quality extraction silently in the background so tapping 'تحميل الآن' opens in 0.0s!
      if (isSocial) {
        ref.read(mediaExtractorProvider).prefetchMedia(url);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 7),
            behavior: SnackBarBehavior.floating,
            content: Text(
              isSocial
                  ? 'تم اكتشاف رابط فيديو في الحافظة — هل تريد استخراج الجودات؟'
                  : 'تم اكتشاف رابط ملف في الحافظة — هل تريد تحميله الآن؟',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            action: SnackBarAction(
              label: 'تحميل الآن',
              onPressed: () => _handleSharedUrl(url),
            ),
          ),
        );
    } catch (_) {}
  }

  void _handleSharedUrl(String sharedUrl) {
    if (!mounted) return;
    final clean = sharedUrl.trim();
    if (clean.isEmpty) return;

    if (SocialPlatform.isSupportedSocialUrl(clean)) {
      QualityPickerSheet.show(context, clean);
    } else {
      AddDownloadSheet.show(context, initialUrl: clean);
    }
  }

  Future<void> _submitQuickHubInput([String? explicitValue]) async {
    var input = (explicitValue ?? _quickInputCtrl.text).trim();
    if (input.isEmpty) {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      input = clip?.text?.trim() ?? '';
      if (input.isNotEmpty) {
        _quickInputCtrl.text = input;
      }
    }
    if (input.isEmpty) {
      if (!mounted) return;
      AddDownloadSheet.show(context);
      return;
    }

    FocusScope.of(context).unfocus();

    final urlMatch =
        RegExp(r'https?://[^\s<>"]+', caseSensitive: false).firstMatch(input);
    if (urlMatch != null) {
      final url = urlMatch.group(0)!.trim();
      _quickInputCtrl.clear();
      _handleSharedUrl(url);
      return;
    }

    // Snaptube smart search: if user typed keywords or domain, open directly in Smart Browser!
    _quickInputCtrl.clear();
    _openUrlInSmartBrowser(input);
  }

  void _openUrlInSmartBrowser(String urlOrQuery) {
    ref.read(activeTabIndexProvider.notifier).state = 3;
    ref.read(browserTargetUrlProvider.notifier).state = urlOrQuery;
  }

  Future<void> _showQuickSpeedLimitDialog() async {
    final current = ref.read(settingsProvider).speedLimitKbps;
    const presets = <int, String>{
      0: 'غير محدود (أقصى سرعة)',
      512: '512 KB/s',
      1024: '1 MB/s',
      2048: '2 MB/s',
      5120: '5 MB/s',
    };

    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('محدد سرعة التحميل (1DM)'),
        children: presets.entries.map((entry) {
          return RadioListTile<int>(
            value: entry.key,
            groupValue: current,
            title: Text(
              entry.value,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            onChanged: (v) => Navigator.pop(ctx, v),
          );
        }).toList(),
      ),
    );

    if (selected != null) {
      await ref.read(settingsProvider.notifier).updateSpeedLimitKbps(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(downloadsProvider);
    final activeTab = ref.watch(activeTabIndexProvider);
    final settings = ref.watch(settingsProvider);
    final selectedCategory = ref.watch(selectedCategoryFilterProvider);
    final storageAsync = ref.watch(deviceStorageProvider);
    final theme = Theme.of(context);

    final query = _searchQuery.trim().toLowerCase();
    final filteredAll = query.isEmpty
        ? tasks
        : tasks
            .where((t) => t.fileName.toLowerCase().contains(query))
            .toList();

    final inProgressTasks =
        filteredAll.where((t) => t.status.isInProgressTab).toList();
    final completedTasks = filteredAll
        .where((t) => t.status == DownloadStatus.completed)
        .toList();

    double totalSpeed = 0;
    for (final t in tasks) {
      if (t.status == DownloadStatus.downloading) {
        totalSpeed += t.speedBytesPerSec;
      }
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 14,
        title: _isSearching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'ابحث في الملفات المحمّلة...',
                  isDense: true,
                  filled: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        )
                      : null,
                ),
                onChanged: (val) => setState(() => _searchQuery = val),
              )
            : Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      gradient: AppTheme.progressGradient,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      Icons.bolt_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const Text('Zaid DM'),
                  if (totalSpeed > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3.5,
                      ),
                      decoration: BoxDecoration(
                        color:
                            theme.colorScheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          Formatters.formatSpeed(totalSpeed),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ] else if (settings.speedLimitKbps > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'محدد: ${settings.speedLimitKbps >= 1024 ? "${(settings.speedLimitKbps / 1024).toStringAsFixed(0)}MB/s" : "${settings.speedLimitKbps}KB/s"}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.orange.shade800,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
        actions: [
          if (activeTab < 3)
            IconButton(
              tooltip: _isSearching ? 'إغلاق البحث' : 'بحث في التحميلات',
              onPressed: () {
                setState(() {
                  _isSearching = !_isSearching;
                  if (!_isSearching) {
                    _searchCtrl.clear();
                    _searchQuery = '';
                  }
                });
              },
              icon: Icon(
                _isSearching ? Icons.close_rounded : Icons.search_rounded,
              ),
            ),
          IconButton(
            tooltip: 'تطوير زيد الريمي',
            onPressed: () => DeveloperWelcomeDialog.show(context),
            icon: Icon(
              Icons.verified_rounded,
              color: theme.colorScheme.primary,
            ),
          ),
          IconButton(
            tooltip: 'تبديل الوضع الليلي/النهاري',
            onPressed: () {
              final isDark = theme.brightness == Brightness.dark;
              ref.read(settingsProvider.notifier).updateThemeMode(
                    isDark ? ThemeMode.light : ThemeMode.dark,
                  );
            },
            icon: Icon(
              settings.themeMode == ThemeMode.dark ||
                      theme.brightness == Brightness.dark
                  ? Icons.light_mode_rounded
                  : Icons.dark_mode_rounded,
            ),
          ),
          _buildOneDmMasterMenu(context, tasks.length, completedTasks.length),
        ],
      ),
      body: IndexedStack(
        index: activeTab,
        children: [
          // Tab 0: Snaptube Quick Hub + 1DM Dashboard + In-Progress Queue
          Column(
            children: [
              _buildSnaptubeQuickHub(theme),
              _buildOneDmStatusStrip(
                theme: theme,
                activeCount: inProgressTasks.length,
                completedCount: completedTasks.length,
                totalSpeed: totalSpeed,
                storageAsync: storageAsync,
              ),
              Expanded(
                child: _buildTasksList(
                  inProgressTasks,
                  emptyIcon: Icons.cloud_download_outlined,
                  emptyTitle: 'لا توجد تحميلات جارية حالياً',
                  emptySubtitle:
                      'الصق رابط يوتيوب أو تيك توك أو فيسبوك أو ملف مباشر في الشريط العلوي للبدء فوراً',
                ),
              ),
            ],
          ),
          // Tab 1: Completed Files (with 1-tap Open / Install / Share)
          Column(
            children: [
              _buildOneDmStatusStrip(
                theme: theme,
                activeCount: inProgressTasks.length,
                completedCount: completedTasks.length,
                totalSpeed: totalSpeed,
                storageAsync: storageAsync,
              ),
              Expanded(
                child: _buildTasksList(
                  completedTasks,
                  emptyIcon: Icons.task_alt_rounded,
                  emptyTitle: 'لا توجد ملفات مكتملة بعد',
                  emptySubtitle:
                      'ستظهر جميع الملفات المحمّلة هنا مع أزرار الفتح والتثبيت والمشاركة الفورية',
                ),
              ),
            ],
          ),
          // Tab 2: Smart Auto-Categories
          _buildCategoriesTab(filteredAll, selectedCategory, theme),
          // Tab 3: Built-in Ad-Blocked Smart Browser & Media Sniffer
          const SmartBrowserTab(),
        ],
      ),
      floatingActionButton: activeTab < 3
          ? FloatingActionButton.extended(
              heroTag: 'main_add_download_fab',
              onPressed: () => AddDownloadSheet.show(context),
              icon: const Icon(Icons.add_link_rounded),
              label: const Text(
                'إضافة رابط',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: activeTab,
        onDestinationSelected: (idx) =>
            ref.read(activeTabIndexProvider.notifier).state = idx,
        destinations: [
          NavigationDestination(
            icon: Badge(
              isLabelVisible: inProgressTasks.isNotEmpty,
              label: Text('${inProgressTasks.length}'),
              child: const Icon(Icons.downloading_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: inProgressTasks.isNotEmpty,
              label: Text('${inProgressTasks.length}'),
              child: const Icon(Icons.downloading_rounded),
            ),
            label: 'قيد التحميل',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: completedTasks.isNotEmpty,
              label: Text('${completedTasks.length}'),
              child: const Icon(Icons.check_circle_outline_rounded),
            ),
            selectedIcon: Badge(
              isLabelVisible: completedTasks.isNotEmpty,
              label: Text('${completedTasks.length}'),
              child: const Icon(Icons.check_circle_rounded),
            ),
            label: 'مكتمل',
          ),
          const NavigationDestination(
            icon: Icon(Icons.folder_copy_outlined),
            selectedIcon: Icon(Icons.folder_copy_rounded),
            label: 'الملفات',
          ),
          const NavigationDestination(
            icon: Icon(Icons.travel_explore_outlined),
            selectedIcon: Icon(Icons.travel_explore_rounded),
            label: 'المتصفح',
          ),
        ],
      ),
    );
  }

  /// Snaptube-inspired Top Quick Paste/Search Hub + 1-Tap Social & File Platform Launchers.
  Widget _buildSnaptubeQuickHub(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    const platforms = [
      (
        label: 'يوتيوب',
        icon: Icons.play_circle_fill_rounded,
        color: Color(0xFFFF0033),
        url: 'https://m.youtube.com',
      ),
      (
        label: 'تيك توك',
        icon: Icons.music_note_rounded,
        color: Color(0xFF00C2CB),
        url: 'https://www.tiktok.com',
      ),
      (
        label: 'فيسبوك',
        icon: Icons.facebook_rounded,
        color: Color(0xFF1877F2),
        url: 'https://m.facebook.com',
      ),
      (
        label: 'إنستغرام',
        icon: Icons.camera_alt_rounded,
        color: Color(0xFFE1306C),
        url: 'https://www.instagram.com',
      ),
      (
        label: 'ميديا فاير',
        icon: Icons.cloud_download_rounded,
        color: Color(0xFF0070F3),
        url: 'https://www.mediafire.com',
      ),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 6, 14, 6),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF15202E), const Color(0xFF111923)]
              : [Colors.white, const Color(0xFFF3F7FD)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.22),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 43,
                  child: TextField(
                    controller: _quickInputCtrl,
                    textInputAction: TextInputAction.go,
                    onSubmitted: _submitQuickHubInput,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'الصق رابط فيديو أو ملف أو ابحث...',
                      hintStyle: TextStyle(
                        fontSize: 12.5,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      prefixIcon: Icon(
                        Icons.link_rounded,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 0,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => _submitQuickHubInput(),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text(
                  'لصق وتحميل',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 33,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: platforms.length,
              separatorBuilder: (_, __) => const SizedBox(width: 7),
              itemBuilder: (context, i) {
                final p = platforms[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(99),
                  onTap: () => _openUrlInSmartBrowser(p.url),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: p.color.withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: p.color.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(p.icon, size: 15.5, color: p.color),
                        const SizedBox(width: 5),
                        Text(
                          p.label,
                          style: TextStyle(
                            fontSize: 11.8,
                            fontWeight: FontWeight.w800,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 1DM Live Dashboard Strip: Active Queue, Completed Count, and Device Free Storage Bar.
  Widget _buildOneDmStatusStrip({
    required ThemeData theme,
    required int activeCount,
    required int completedCount,
    required double totalSpeed,
    required AsyncValue<DeviceStorageInfo> storageAsync,
  }) {
    String freeStorageText = '...';
    double usedRatio = 0.0;
    storageAsync.whenData((info) {
      if (info.totalBytes > 0) {
        freeStorageText = Formatters.formatBytes(info.freeBytes);
        usedRatio = info.usedRatio;
      }
    });

    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 2, 15, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest
              .withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              Icons.downloading_rounded,
              size: 16,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 5),
            Text(
              'نشط: $activeCount',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 12),
            Icon(
              Icons.check_circle_rounded,
              size: 15,
              color: Colors.green.shade600,
            ),
            const SizedBox(width: 4),
            Text(
              'مكتمل: $completedCount',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const Spacer(),
            Icon(
              Icons.sd_storage_rounded,
              size: 15,
              color: usedRatio > 0.90
                  ? theme.colorScheme.error
                  : theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              'متاح: ',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Text(
                freeStorageText,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: usedRatio > 0.90
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOneDmMasterMenu(
    BuildContext context,
    int totalTasksCount,
    int completedCount,
  ) {
    final notifier = ref.read(downloadsProvider.notifier);

    return PopupMenuButton<String>(
      tooltip: 'أدوات 1DM والإعدادات',
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: (value) async {
        switch (value) {
          case 'resume_all':
            await notifier.resumeAll();
            break;
          case 'pause_all':
            await notifier.pauseAll();
            break;
          case 'batch':
            if (mounted) BatchDownloadSheet.show(context);
            break;
          case 'speed_limit':
            await _showQuickSpeedLimitDialog();
            break;
          case 'clear_completed':
            await notifier.clearCompletedHistory();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('تم مسح سجل المكتمل مع الاحتفاظ بملفاتك على الجهاز'),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            break;
          case 'about':
            if (mounted) DeveloperWelcomeDialog.show(context);
            break;
          case 'settings':
            if (mounted) {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SettingsScreen(),
                ),
              );
            }
            break;
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: 'resume_all',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.play_circle_outline_rounded),
            title: Text('استئناف الكل'),
          ),
        ),
        const PopupMenuItem(
          value: 'pause_all',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.pause_circle_outline_rounded),
            title: Text('إيقاف الكل مؤقتاً'),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'batch',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.playlist_add_check_rounded),
            title: Text('تحميل دفعة روابط (Batch)'),
          ),
        ),
        const PopupMenuItem(
          value: 'speed_limit',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.speed_rounded),
            title: Text('محدد سرعة التحميل'),
          ),
        ),
        if (completedCount > 0)
          const PopupMenuItem(
            value: 'clear_completed',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.cleaning_services_rounded),
              title: Text('مسح سجل المكتمل'),
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'settings',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.settings_outlined),
            title: Text('الإعدادات'),
          ),
        ),
        const PopupMenuItem(
          value: 'about',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.verified_user_outlined),
            title: Text('تطوير زيد الريمي'),
          ),
        ),
      ],
    );
  }

  Widget _buildTasksList(
    List<DownloadTask> list, {
    required IconData emptyIcon,
    required String emptyTitle,
    required String emptySubtitle,
  }) {
    if (list.isEmpty) {
      return EmptyStateView(
        icon: emptyIcon,
        title: emptyTitle,
        subtitle: emptySubtitle,
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 92),
      itemCount: list.length,
      itemBuilder: (context, index) => DownloadCard(task: list[index]),
    );
  }

  Widget _buildCategoriesTab(
    List<DownloadTask> allTasks,
    FileCategory? selectedCategory,
    ThemeData theme,
  ) {
    const mainCategories = [
      FileCategory.video,
      FileCategory.audio,
      FileCategory.apk,
      FileCategory.document,
      FileCategory.compressed,
    ];

    final filtered = selectedCategory == null
        ? allTasks
        : allTasks.where((t) => t.category == selectedCategory).toList();

    return Column(
      children: [
        SizedBox(
          height: 54,
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            scrollDirection: Axis.horizontal,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: FilterChip(
                  selected: selectedCategory == null,
                  label: Text('الكل (${allTasks.length})'),
                  onSelected: (_) => ref
                      .read(selectedCategoryFilterProvider.notifier)
                      .state = null,
                ),
              ),
              ...mainCategories.map((cat) {
                final count = allTasks.where((t) => t.category == cat).length;
                return Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: FilterChip(
                    selected: selectedCategory == cat,
                    avatar: Icon(cat.icon, size: 17, color: cat.color),
                    label: Text('${cat.arabicLabel} ($count)'),
                    onSelected: (_) => ref
                        .read(selectedCategoryFilterProvider.notifier)
                        .state = cat,
                  ),
                );
              }),
            ],
          ),
        ),
        Expanded(
          child: _buildTasksList(
            filtered,
            emptyIcon: selectedCategory?.icon ?? Icons.folder_open_rounded,
            emptyTitle: selectedCategory == null
                ? 'لا توجد ملفات مصنفة بعد'
                : 'لا توجد ملفات في قسم ${selectedCategory.arabicLabel}',
            emptySubtitle:
                'يتم تصنيف الفيديوهات والصوتيات والتطبيقات والمستندات والمضغوطات تلقائياً مع دعم الفتح الفوري',
          ),
        ),
      ],
    );
  }
}
