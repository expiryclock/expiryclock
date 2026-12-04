import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:expiryclock/core/data/hive_item_repository.dart';
import 'package:expiryclock/core/data/notification_settings_repository.dart';
import 'package:expiryclock/core/models/app_settings.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/core/models/expiry_item_factory.dart';
import 'package:expiryclock/screens/camera/services/camera_shoot_service.dart';
import 'package:expiryclock/screens/item_screens/services/item_detail_service.dart';
import 'package:expiryclock/screens/settings/services/data_import_export_service.dart';
import 'package:expiryclock/screens/settings/services/notification_sync_service.dart';
import 'package:expiryclock/shared/models/image_analysis_result.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

ExpiryItem _item(String id, {String name = '우유'}) => ExpiryItem.fromDateTime(
  id: id,
  images: [],
  name: name,
  category: '식품',
  expiryDate: DateTime(2026, 12, 1),
  registeredAt: DateTime(2026, 11, 20),
  notifyBeforeDays: 2,
  memo: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late HiveItemRepository items;
  late NotificationSettingsRepository settings;
  late NotificationSyncService sync;
  late NotificationScheduler scheduler;
  late List<List<ExpiryItem>> snapshots;
  late List<NotificationSettings> scheduledSettings;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('expiry-notification-');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(ExpiryItemAdapter());
    }
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(NotificationSettingsAdapter());
    }
    snapshots = [];
    scheduledSettings = [];
    scheduler = (items, settings) async {
      snapshots.add(items);
      scheduledSettings.add(settings);
    };
    settings = NotificationSettingsRepository();
    await settings.saveSettings(
      NotificationSettings(
        notifyExpiredItems: true,
        expiredReminderIntervalDays: 3,
        notificationHour: 20,
        notificationMinute: 15,
      ),
    );
    items = HiveItemRepository(onChanged: () => sync.sync());
    await items.init();
    sync = NotificationSyncService(
      itemRepository: items,
      settingsRepository: settings,
      schedule: (items, settings) => scheduler(items, settings),
    );
  });

  tearDown(() async {
    sync.dispose();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('저장·이름 변경·삭제·전체 삭제를 저장된 설정과 함께 동기화한다', () async {
    await items.upsert(_item('first'));
    expect(snapshots.last.single.id, 'first');
    expect(scheduledSettings.last.notifyExpiredItems, isTrue);
    expect(scheduledSettings.last.expiredReminderIntervalDays, 3);
    expect(scheduledSettings.last.formattedTime, '20:15');

    await ItemDetailService(items).saveItem(
      existingItem: items.getById('first'),
      name: '수정한 우유',
      category: '식품',
      expiryDate: DateTime(2026, 12, 10),
      notifyBeforeDays: 0,
      memo: '수정',
      quantity: 2,
    );
    expect(snapshots, hasLength(2));
    expect(snapshots.last.single.id, 'first');
    expect(snapshots.last.single.name, '수정한 우유');
    expect(snapshots.last.single.expiryDate, DateTime(2026, 12, 10));

    await items.upsert(_item('second', name: '수정한 우유'));
    expect(snapshots.last.map((item) => item.id), ['first', 'second']);
    await items.remove('first');
    expect(snapshots.last.single.id, 'second');
    await items.clear();
    expect(snapshots.last, isEmpty);
  });

  test('가져오기에서 새 물품과 덮어쓴 물품 모두 알림을 갱신한다', () async {
    await items.upsert(_item('existing'));
    final file = File('${directory.path}/import.json');
    await file.writeAsString(
      jsonEncode({
        'version': '1.0',
        'items': [
          for (final id in ['existing', 'new'])
            {
              'id': id,
              'name': '가져온 $id',
              'category': '식품',
              'expiryDateMillis': DateTime(2026, 12, 2).millisecondsSinceEpoch,
              'registeredAtMillis': DateTime(
                2026,
                11,
                20,
              ).millisecondsSinceEpoch,
              'notifyBeforeDays': 1,
              'quantity': 1,
            },
        ],
      }),
    );

    final result = await DataImportExportService.instance
        .importItemsWithOverwrite(items, file);

    expect(result.imported, 1);
    expect(result.updated, 1);
    expect(snapshots, hasLength(3));
    expect(snapshots.last.map((item) => item.name), [
      '가져온 existing',
      '가져온 new',
    ]);
  });

  test('알림 예약 실패가 물품 저장·삭제를 실패시키거나 다음 재시도를 막지 않는다', () async {
    scheduler = (_, _) async => throw StateError('예약 실패');

    await items.upsert(_item('saved'));
    expect(items.getById('saved'), isNotNull);
    await items.remove('saved');
    expect(items.getById('saved'), isNull);

    scheduler = (items, settings) async {
      snapshots.add(items);
    };
    await items.upsert(_item('retry'));
    expect(snapshots.single.single.id, 'retry');
  });

  test('촬영 분석 완료 및 중복 합치기에서 최종 물품만 알림 대상으로 남긴다', () async {
    final registeredAt = DateTime(2026, 11, 20);
    final imagePath = '${directory.path}/capture.jpg';
    final camera = CameraShootService(
      items,
      analyzeImage: (_) async => ImageAnalysisResult(
        item: '분석한 우유',
        category: '식품',
        expiryDate: '2026-12-01',
      ),
    );

    for (final id in ['first', 'duplicate']) {
      await items.upsert(
        ExpiryItemFactory.createTemporary(
          id: id,
          imagePath: imagePath,
          now: registeredAt,
        ),
      );
      await camera.analyzeAndUpdateItem(id, imagePath, registeredAt);
    }

    expect(snapshots.last, hasLength(1));
    expect(snapshots.last.single.id, 'first');
    expect(snapshots.last.single.name, '분석한 우유');
    expect(snapshots.last.single.quantity, 2);
    expect(items.getById('duplicate'), isNull);
  });

  test('대기 중 들어온 변경은 실행 시 최신 물품과 설정을 다시 읽는다', () async {
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    scheduler = (items, settings) async {
      snapshots.add(items);
      scheduledSettings.add(settings);
      if (snapshots.length == 1) {
        firstStarted.complete();
        await releaseFirst.future;
      }
    };

    final firstSave = items.upsert(_item('first'));
    await firstStarted.future;
    final secondSave = items.upsert(_item('second'));
    await settings.updateSettings(
      expiredReminderIntervalDays: 7,
      notificationHour: 8,
    );
    releaseFirst.complete();
    await Future.wait([firstSave, secondSave]);

    expect(snapshots, hasLength(2));
    expect(snapshots.last.map((item) => item.id), ['first', 'second']);
    expect(scheduledSettings.last.expiredReminderIntervalDays, 7);
    expect(scheduledSettings.last.notificationHour, 8);
  });

  test('앱 시작과 복귀 시 보충하고 비활성 상태에서는 실행하지 않는다', () async {
    await sync.start();
    expect(snapshots, hasLength(1));
    // 중복 시작으로 관찰자가 여러 번 등록되지 않습니다.
    await sync.start();
    expect(snapshots, hasLength(1));

    sync.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(snapshots, hasLength(1));

    final resumed = Completer<void>();
    scheduler = (items, settings) async {
      snapshots.add(items);
      resumed.complete();
    };
    sync.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await resumed.future;
    expect(snapshots, hasLength(2));

    sync.dispose();
    sync.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots, hasLength(2));
  });
}
