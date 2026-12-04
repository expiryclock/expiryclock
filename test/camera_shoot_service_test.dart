import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expiryclock/core/constants/analysis_defaults.dart';
import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/core/models/expiry_item_factory.dart';
import 'package:expiryclock/screens/camera/services/camera_shoot_service.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_client.dart';
import 'package:expiryclock/shared/models/image_analysis_result.dart';

class MemoryItemRepository implements ItemRepository {
  final items = <String, ExpiryItem>{};
  @override
  final version = ValueNotifier(0);
  @override
  List<ExpiryItem> getAll() => items.values.toList();
  @override
  ExpiryItem? getById(String id) => items[id];
  @override
  Future<void> upsert(ExpiryItem item) async {
    items[item.id] = item;
    version.value++;
  }

  @override
  Future<void> remove(String id) async {
    items.remove(id);
    version.value++;
  }
}

void main() {
  final registeredAt = DateTime(2026, 12, 2, 10);
  const itemId = 'pending';
  const imagePath = '/test/image.jpg';
  ExpiryItem temporary() => ExpiryItemFactory.createTemporary(
    id: itemId,
    imagePath: imagePath,
    now: registeredAt,
  );

  for (final failure in [
    const ChatGptAuthException('다시 연결해주세요.'),
    const ChatGptException('사용 한도를 확인해주세요.', isUsageLimit: true),
    StateError('private response must not be displayed'),
  ]) {
    test(
      'failed analysis finishes untouched temporary item: ${failure.runtimeType}',
      () async {
        final repository = MemoryItemRepository();
        await repository.upsert(temporary());
        final messages = <String>[];
        final service = CameraShootService(
          repository,
          analyzeImage: (_) async => throw failure,
        );
        await service.analyzeAndUpdateItem(
          itemId,
          imagePath,
          registeredAt,
          onAnalysisError: messages.add,
        );
        final result = repository.getById(itemId)!;
        expect(result.name, AnalysisDefaults.defaultItemName);
        expect(result.images, [imagePath]);
        expect(result.expiryDate, registeredAt.add(const Duration(days: 7)));
        expect(result.quantity, 1);
        expect(messages, hasLength(1));
        expect(messages.single, isNot(contains('private response')));
      },
    );
  }

  test(
    'failed analysis does not resurrect an item deleted while waiting',
    () async {
      final repository = MemoryItemRepository();
      await repository.upsert(temporary());
      final pending = Completer<ImageAnalysisResult?>();
      final service = CameraShootService(
        repository,
        analyzeImage: (_) => pending.future,
      );
      final analysis = service.analyzeAndUpdateItem(
        itemId,
        imagePath,
        registeredAt,
      );
      await repository.remove(itemId);
      pending.completeError(const ChatGptException('연결이 끊어졌어요.'));
      await analysis;
      expect(repository.getById(itemId), isNull);
    },
  );

  for (final hasMatchingItem in [false, true]) {
    test('successful analysis ignores an item deleted while waiting '
        '(matching item: $hasMatchingItem)', () async {
      final repository = MemoryItemRepository();
      await repository.upsert(temporary());
      final matchingItem = ExpiryItem.fromDateTime(
        id: 'existing',
        images: ['/test/existing.jpg'],
        name: '우유',
        category: '유제품',
        expiryDate: DateTime(2026, 12, 9),
        registeredAt: registeredAt.subtract(const Duration(days: 1)),
        notifyBeforeDays: 2,
        memo: '',
        quantity: 2,
      );
      if (hasMatchingItem) await repository.upsert(matchingItem);
      final pending = Completer<ImageAnalysisResult?>();
      final service = CameraShootService(
        repository,
        analyzeImage: (_) => pending.future,
      );
      final analysis = service.analyzeAndUpdateItem(
        itemId,
        imagePath,
        registeredAt,
      );
      await repository.remove(itemId);
      final revision = repository.version.value;
      pending.complete(
        ImageAnalysisResult(
          item: '우유',
          category: '유제품',
          expiryDate: '2026-12-09',
        ),
      );
      await analysis;

      expect(repository.getById(itemId), isNull);
      expect(repository.version.value, revision);
      if (hasMatchingItem) {
        expect(repository.getById(matchingItem.id), same(matchingItem));
        expect(repository.getById(matchingItem.id)!.quantity, 2);
      } else {
        expect(repository.getAll(), isEmpty);
      }
    });
  }

  for (final edit in <String, void Function(ExpiryItem)>{
    'name': (item) => item.name = '직접 입력한 우유',
    'memo': (item) => item.memo = '직접 입력한 메모',
    'quantity': (item) => item.quantity = 3,
    'image': (item) => item.images.add('/test/other.jpg'),
  }.entries) {
    test('failed analysis preserves user edit to ${edit.key}', () async {
      final repository = MemoryItemRepository();
      await repository.upsert(temporary());
      final pending = Completer<ImageAnalysisResult?>();
      final service = CameraShootService(
        repository,
        analyzeImage: (_) => pending.future,
      );
      final analysis = service.analyzeAndUpdateItem(
        itemId,
        imagePath,
        registeredAt,
      );
      final edited = repository.getById(itemId)!;
      edit.value(edited);
      await repository.upsert(edited);
      final revision = repository.version.value;
      pending.completeError(const ChatGptAuthException('다시 연결해주세요.'));
      await analysis;
      expect(repository.getById(itemId), same(edited));
      expect(repository.version.value, revision);
    });
  }
}
