import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:still_desktop/l10n/app_localizations_en.dart';
import 'package:still_desktop/l10n/app_localizations_zh.dart';
import 'package:still_desktop/widgets/pages/page_labels.dart';

void main() {
  test('folder labels hide Windows extended prefixes without changing storage paths', () {
    expect(
      readableFolderPath(r'\\?\C:\Users\Still\nested'),
      r'C:\Users\Still\nested',
    );
    expect(folderDisplayName(r'\\?\C:\Users\Still\nested'), 'nested');
    expect(
      readableFolderPath(r'\\?\UNC\server\photos\nature'),
      r'\\server\photos\nature',
    );
    expect(folderDisplayName('/home/still/photos/'), 'photos');
    expect(folderDisplayName('/'), '/');
  });
  test(
    'relative dates use localized minutes, hours, days and calendar years',
    () async {
      await initializeDateFormatting();
      final now = DateTime(2026, 11, 23, 12);
      final zh = AppLocalizationsZh();
      final en = AppLocalizationsEn();
      String label(Duration ago) =>
          relativeTimeLabel(zh, now.subtract(ago), now: now);
      expect(label(const Duration(seconds: 59)), '刚刚');
      expect(label(const Duration(minutes: 59)), '59 分钟前');
      expect(label(const Duration(minutes: 60)), '1 小时前');
      expect(label(const Duration(minutes: 1164)), '19 小时前');
      expect(label(const Duration(minutes: 1165)), '19 小时前');
      expect(label(const Duration(days: 1)), '1 天前');
      expect(label(const Duration(days: 6)), '6 天前');
      expect(label(const Duration(days: 8)), isNot(contains('前')));
      expect(
        relativeTimeLabel(zh, DateTime(2025, 12, 31), now: now),
        contains('2025'),
      );
      expect(
        relativeTimeLabel(
          en,
          now.subtract(const Duration(hours: 1)).toUtc(),
          now: now,
        ),
        '1 hour ago',
      );
      expect(
        relativeTimeLabel(
          en,
          now.subtract(const Duration(hours: 19)),
          now: now,
        ),
        '19 hours ago',
      );
      expect(
        relativeTimeLabel(en, now.subtract(const Duration(days: 1)), now: now),
        '1 day ago',
      );
      expect(
        relativeTimeLabel(en, now.subtract(const Duration(days: 2)), now: now),
        '2 days ago',
      );
    },
  );
}
