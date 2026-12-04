import 'dart:io';

import 'package:camera/camera.dart';
import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/camera/camera_screen.dart';
import 'package:expiryclock/screens/camera/sections/bottom_buttons_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryItemRepository implements ItemRepository {
  final _items = <String, ExpiryItem>{};

  @override
  final version = ValueNotifier(0);

  @override
  List<ExpiryItem> getAll() => _items.values.toList();

  @override
  ExpiryItem? getById(String id) => _items[id];

  @override
  Future<void> upsert(ExpiryItem item) async {
    _items[item.id] = item;
    version.value++;
  }

  @override
  Future<void> remove(String id) async {
    _items.remove(id);
    version.value++;
  }
}

ExpiryItem _item(String id, {int day = 1, bool hasImage = true}) =>
    ExpiryItem.fromDateTime(
      id: id,
      images: hasImage
          ? [File('assets/images/camera_shoot_button.png').absolute.path]
          : [],
      name: id,
      category: '',
      expiryDate: DateTime(2026, 12, 31),
      registeredAt: DateTime(2026, 12, day),
      notifyBeforeDays: 0,
      memo: null,
    );

Future<void> _withScreen(
  WidgetTester tester,
  List<ExpiryItem> items,
  Future<void> Function(_MemoryItemRepository repository) check,
) async {
  final repository = _MemoryItemRepository();
  for (final item in items) {
    await repository.upsert(item);
  }
  const channel = MethodChannel('plugins.flutter.io/camera');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    if (call.method == 'create') {
      throw PlatformException(
        code: 'CameraAccessDenied',
        message: 'Test camera',
      );
    }
    return null;
  });
  try {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [itemRepositoryProvider.overrideWithValue(repository)],
        child: const MaterialApp(
          home: HomeScreen(
            camera: CameraDescription(
              name: 'test',
              lensDirection: CameraLensDirection.back,
              sensorOrientation: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => precacheImage(
        FileImage(File('assets/images/camera_shoot_button.png').absolute),
        tester.element(find.byType(HomeScreen)),
      ),
    );
    await tester.pumpAndSettle();
    await check(repository);
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    repository.version.dispose();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  }
}

void main() {
  testWidgets('사진을 등록한 뒤 모두 삭제하면 최초 사진 아이콘으로 돌아간다', (tester) async {
    await _withScreen(tester, [], (repository) async {
      final icon = find.byIcon(Icons.photo_library_outlined);
      expect(icon, findsOneWidget);
      final initialSize = tester.getSize(icon);
      final initialPosition = tester.getTopLeft(icon);

      await repository.upsert(_item('photo'));
      await tester.pumpAndSettle();
      expect(icon, findsNothing);
      expect(
        tester
            .widget<BottomButtonsSection>(find.byType(BottomButtonsSection))
            .lastCapturedImagePath,
        isNotNull,
      );

      await repository.remove('photo');
      await tester.pumpAndSettle();
      expect(icon, findsOneWidget);
      expect(tester.getSize(icon), initialSize);
      expect(tester.getTopLeft(icon), initialPosition);
      expect(
        tester
            .widget<BottomButtonsSection>(find.byType(BottomButtonsSection))
            .lastCapturedImagePath,
        isNull,
      );

      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(find.text('등록된 아이템이 없습니다.'), findsOneWidget);
    });
  });

  testWidgets('최근 항목 삭제 후 남은 항목을 표시하고 사진이 없어지면 아이콘을 표시한다', (tester) async {
    await _withScreen(tester, [_item('older'), _item('latest', day: 2)], (
      repository,
    ) async {
      await repository.remove('latest');
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.photo_library_outlined), findsNothing);
      expect(
        tester
            .widget<BottomButtonsSection>(find.byType(BottomButtonsSection))
            .lastCapturedImagePath,
        repository.getById('older')!.images.first,
      );

      await repository.upsert(_item('older', hasImage: false));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
      expect(
        tester
            .widget<BottomButtonsSection>(find.byType(BottomButtonsSection))
            .lastCapturedImagePath,
        isNull,
      );
    });
  });
}
