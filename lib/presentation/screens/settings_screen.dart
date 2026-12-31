import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_providers.dart';
import '../widgets/developer_welcome_dialog.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  static const Map<int, String> _speedLimitPresets = {
    0: 'غير محدود',
    512: '512 KB/s',
    1024: '1 MB/s',
    2048: '2 MB/s',
    5120: '5 MB/s',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('إعدادات Zaid DM'),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          _buildSectionHeader(theme, 'محرك التحميل المتعدد (1DM Engine)'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.layers_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'عدد التحميلات المتزامنة: ${settings.maxConcurrentDownloads} ملفات',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    min: 1,
                    max: 6,
                    divisions: 5,
                    label: '${settings.maxConcurrentDownloads} ملفات',
                    value: settings.maxConcurrentDownloads.toDouble(),
                    onChanged: (val) =>
                        notifier.updateMaxConcurrent(val.round()),
                  ),
                  const Divider(height: 20),
                  Row(
                    children: [
                      Icon(
                        Icons.bolt_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'عدد الأجزاء الافتراضي لكل ملف: ${settings.defaultChunks} أجزاء',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    min: 4,
                    max: 16,
                    divisions: 12,
                    label: '${settings.defaultChunks} أجزاء',
                    value: settings.defaultChunks.toDouble(),
                    onChanged: (val) =>
                        notifier.updateDefaultChunks(val.round()),
                  ),
                  const Divider(height: 20),
                  Row(
                    children: [
                      Icon(
                        Icons.speed_rounded,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'محدد سرعة التحميل القصوى (Speed Limiter)',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _speedLimitPresets.entries.map((entry) {
                      final isSelected = settings.speedLimitKbps == entry.key;
                      return ChoiceChip(
                        selected: isSelected,
                        label: Text(
                          entry.value,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                            color: isSelected
                                ? theme.colorScheme.onPrimaryContainer
                                : null,
                          ),
                        ),
                        onSelected: (_) =>
                            notifier.updateSpeedLimitKbps(entry.key),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ),
          _buildSectionHeader(theme, 'ميزات 1DM الذكية والتخزين'),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: Icon(
                    Icons.content_paste_search_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  title: const Text(
                    'مراقبة الحافظة الذكية تلقائياً',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'اكتشاف الروابط المنسوخة فور فتح التطبيق وعرض زر التحميل الفوري',
                  ),
                  value: settings.clipboardMonitorEnabled,
                  onChanged: notifier.updateClipboardMonitor,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: Icon(
                    Icons.create_new_folder_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  title: const Text(
                    'فرز الملفات تلقائياً في مجلدات فرعية',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'حفظ الفيديوهات في Videos والصوتيات في Music والتطبيقات في APKs',
                  ),
                  value: settings.autoCategorizeFolders,
                  onChanged: notifier.updateAutoCategorizeFolders,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: Icon(
                    Icons.wifi_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  title: const Text(
                    'التحميل عبر Wi-Fi فقط',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'إيقاف التحميلات تلقائياً عند الانتقال لبيانات الهاتف واستئنافها فور عودة Wi-Fi',
                  ),
                  value: settings.wifiOnly,
                  onChanged: notifier.updateWifiOnly,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(
                    Icons.folder_special_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  title: const Text(
                    'مجلد الحفظ الافتراضي',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    settings.defaultSavePath,
                    textDirection: TextDirection.ltr,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    final dir = await FilePicker.getDirectoryPath(
                      dialogTitle: 'اختر مجلد الحفظ الافتراضي',
                    );
                    if (dir != null && dir.isNotEmpty) {
                      await notifier.updateDefaultSavePath(dir);
                    }
                  },
                ),
              ],
            ),
          ),
          _buildSectionHeader(theme, 'المظهر والمتصفح الذكي'),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: Icon(
                    Icons.shield_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  title: const Text(
                    'حظر الإعلانات في المتصفح المدمج',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text(
                    'منع النوافذ المنبثقة ونطاقات الإعلانات أثناء التصفح',
                  ),
                  value: settings.adBlockEnabled,
                  onChanged: notifier.updateAdBlock,
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'وضع المظهر (Material 3)',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      SegmentedButton<ThemeMode>(
                        segments: const [
                          ButtonSegment(
                            value: ThemeMode.system,
                            icon: Icon(Icons.brightness_auto_rounded),
                            label: Text('تلقائي'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            icon: Icon(Icons.light_mode_rounded),
                            label: Text('نهاري'),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            icon: Icon(Icons.dark_mode_rounded),
                            label: Text('ليلي'),
                          ),
                        ],
                        selected: {settings.themeMode},
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            notifier.updateThemeMode(sel.first);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _buildSectionHeader(theme, 'حول التطبيق والمطور'),
          Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              leading: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.verified_user_rounded,
                  color: theme.colorScheme.primary,
                ),
              ),
              title: const Text(
                'تطوير زيد الريمي',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
              subtitle: const Text(
                'للتواصل والدعم الفني: 770158410',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              trailing: FilledButton.tonalIcon(
                onPressed: () => DeveloperWelcomeDialog.show(context),
                icon: const Icon(Icons.info_outline_rounded, size: 18),
                label: const Text('تواصل'),
              ),
              onTap: () => DeveloperWelcomeDialog.show(context),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(ThemeData theme, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
