import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../browser/screens/smart_browser_tab.dart';
import '../../core/utils/formatters.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/file_category.dart';
import '../../extractor/models/extracted_media.dart';
import '../../extractor/widgets/quality_picker_sheet.dart';
import '../providers/app_providers.dart';
import '../widgets/add_download_sheet.dart';
import '../widgets/download_card.dart';
import '../widgets/empty_state_view.dart';
import 'settings_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(sharingIntentServiceProvider).startListening(_handleSharedUrl);
    });
  }

  void _handleSharedUrl(String sharedUrl) {
    if (!mounted) return;
    if (SocialPlatform.isSupportedSocialUrl(sharedUrl)) {
      QualityPickerSheet.show(context, sharedUrl);
    } else {
      AddDownloadSheet.show(context, initialUrl: sharedUrl);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(downloadsProvider);
    final activeTab = ref.watch(activeTabIndexProvider);
    final settings = ref.watch(settingsProvider);
    final selectedCategory = ref.watch(selectedCategoryFilterProvider);
    final theme = Theme.of(context);

    final inProgressTasks =
        tasks.where((t) => t.status.isInProgressTab).toList();
    final completedTasks =
        tasks.where((t) => t.status == DownloadStatus.completed).toList();

    double totalSpeed = 0;
    for (final t in inProgressTasks) {
      if (t.status == DownloadStatus.downloading) {
        totalSpeed += t.speedBytesPerSec;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                Icons.bolt_rounded,
                color: theme.colorScheme.primary,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            const Text('Zaid DM'),
            if (totalSpeed > 0) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  Formatters.formatSpeed(totalSpeed),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (inProgressTasks.isNotEmpty)
            IconButton(
              tooltip: 'إيقاف / استئناف الكل',
              onPressed: () =>
                  ref.read(downloadsProvider.notifier).togglePauseResumeAll(),
              icon: Icon(
                inProgressTasks.any(
                  (t) => t.status == DownloadStatus.downloading,
                )
                    ? Icons.pause_circle_outline_rounded
                    : Icons.play_circle_outline_rounded,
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
          IconButton(
            tooltip: 'الإعدادات',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SettingsScreen(),
                ),
              );
            },
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: IndexedStack(
        index: activeTab,
        children: [
          _buildTasksList(
            inProgressTasks,
            emptyIcon: Icons.cloud_download_outlined,
            emptyTitle: 'لا توجد تحميلات جارية حالياً',
            emptySubtitle:
                'اضغط على الزر (+) لإضافة رابط مباشر أو فيديو يوتيوب/تيك توك/فيسبوك/إنستغرام',
          ),
          _buildTasksList(
            completedTasks,
            emptyIcon: Icons.task_alt_rounded,
            emptyTitle: 'لا توجد ملفات مكتملة بعد',
            emptySubtitle: 'ستظهر جميع الملفات المحمّلة والمدمجة هنا فور انتهائها',
          ),
          _buildCategoriesTab(tasks, selectedCategory, theme),
          const SmartBrowserTab(),
        ],
      ),
      floatingActionButton: activeTab < 3
          ? FloatingActionButton.extended(
              heroTag: 'main_add_download_fab',
              onPressed: () => AddDownloadSheet.show(context),
              icon: const Icon(Icons.add_rounded),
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
            icon: Icon(Icons.category_outlined),
            selectedIcon: Icon(Icons.category_rounded),
            label: 'التصنيفات',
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
      padding: const EdgeInsets.only(top: 8, bottom: 92),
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
                final count =
                    allTasks.where((t) => t.category == cat).length;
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
                'يتم تصنيف الفيديوهات والصوتيات والتطبيقات والمستندات والمضغوطات تلقائياً',
          ),
        ),
      ],
    );
  }
}
