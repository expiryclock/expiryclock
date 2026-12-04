import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/item_screens/item_list_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryItemRepository implements ItemRepository {
  _MemoryItemRepository(List<ExpiryItem> items)
    : _items = {for (final item in items) item.id: item};

  final Map<String, ExpiryItem> _items;

  @override
  final ValueNotifier<int> version = ValueNotifier(0);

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

ExpiryItem _item(String name, int daysFromToday, {int hour = 0}) {
  final now = DateTime.now();
  return ExpiryItem.fromDateTime(
    id: name,
    images: [],
    name: name,
    category: '',
    expiryDate: DateTime(
      now.year,
      now.month,
      now.day + daysFromToday,
      hour,
      59,
    ),
    registeredAt: DateTime(now.year, now.month, now.day - 10),
    notifyBeforeDays: 0,
    memo: null,
  );
}

Future<void> _withScreen(
  WidgetTester tester,
  List<ExpiryItem> items,
  Future<void> Function(_MemoryItemRepository repository) check, {
  double textScale = 1,
}) async {
  final repository = _MemoryItemRepository(items);
  try {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [itemRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const ItemListScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await check(repository);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    repository.version.dispose();
  }
}

List<String> _visibleNames(WidgetTester tester) => tester
    .widgetList<ListTile>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(ListTile),
      ),
    )
    .map((tile) => (tile.title! as Text).data!)
    .toList();

void main() {
  testWidgets('전체에서 만료됨으로 전환하면 오늘은 제외하고 지난 아이템만 표시한다', (tester) async {
    await _withScreen(
      tester,
      [
        _item('어제 만료', -1, hour: 23),
        _item('오늘 오전 만료', 0),
        _item('오늘 밤 만료', 0, hour: 23),
        _item('내일 만료', 1),
      ],
      (_) async {
        expect(find.text('전체 4'), findsOneWidget);
        expect(find.text('만료됨 1'), findsOneWidget);
        expect(_visibleNames(tester), hasLength(4));
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '전체 4'))
              .selected,
          isTrue,
        );

        await tester.tap(find.text('만료됨 1'));
        await tester.pumpAndSettle();

        expect(_visibleNames(tester), ['어제 만료']);
        expect(find.text('오늘 오전 만료'), findsNothing);
        expect(find.text('오늘 밤 만료'), findsNothing);
        expect(find.text('내일 만료'), findsNothing);

        await tester.tap(find.text('전체 4'));
        await tester.pumpAndSettle();
        expect(_visibleNames(tester), hasLength(4));
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('만료 필터에서 바꾼 정렬 기준은 전체로 돌아와도 유지한다', (tester) async {
    await _withScreen(
      tester,
      [_item('가나다', -1), _item('하하', -3), _item('나무', 1)],
      (_) async {
        expect(_visibleNames(tester), ['하하', '가나다', '나무']);
        await tester.tap(find.text('만료됨 2'));
        await tester.pumpAndSettle();
        expect(_visibleNames(tester), ['하하', '가나다']);

        await tester.tap(find.byTooltip('정렬'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('이름 오름차순'));
        await tester.pumpAndSettle();
        expect(_visibleNames(tester), ['가나다', '하하']);

        await tester.tap(find.text('전체 3'));
        await tester.pumpAndSettle();
        expect(_visibleNames(tester), ['가나다', '나무', '하하']);

        await tester.tap(find.text('만료됨 2'));
        await tester.pumpAndSettle();
        expect(_visibleNames(tester), ['가나다', '하하']);
      },
    );
  });

  testWidgets('마지막 만료 아이템을 삭제하면 건수와 필터 빈 상태가 갱신된다', (tester) async {
    await _withScreen(tester, [_item('지난 우유', -1), _item('오늘 우유', 0)], (
      repository,
    ) async {
      await tester.tap(find.text('만료됨 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('삭제'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '삭제'));
      await tester.pumpAndSettle();

      expect(repository.getById('지난 우유'), isNull);
      expect(find.text('전체 1'), findsOneWidget);
      expect(find.text('만료됨 0'), findsOneWidget);
      expect(find.text('만료된 아이템이 없어요.'), findsOneWidget);
      expect(find.text('오늘이 만료일인 아이템은 아직 포함하지 않아요.'), findsOneWidget);
      expect(find.text('아직 등록된 아이템이 없어요.'), findsNothing);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '만료됨 0'))
            .selected,
        isTrue,
      );

      await tester.tap(find.text('전체 아이템 보기'));
      await tester.pumpAndSettle();
      expect(find.text('오늘 우유'), findsOneWidget);
      expect(find.text('만료된 아이템이 없어요.'), findsNothing);
    });
  });

  testWidgets('아이템의 만료일 수정과 추가를 선택된 필터에 바로 반영한다', (tester) async {
    await _withScreen(tester, [_item('우유', 1)], (repository) async {
      await tester.tap(find.text('만료됨 0'));
      await tester.pumpAndSettle();
      expect(find.text('만료된 아이템이 없어요.'), findsOneWidget);

      await repository.upsert(_item('우유', -1));
      await tester.pumpAndSettle();
      expect(find.text('만료됨 1'), findsOneWidget);
      expect(_visibleNames(tester), ['우유']);

      await repository.upsert(_item('치즈', -2));
      await tester.pumpAndSettle();
      expect(find.text('전체 2'), findsOneWidget);
      expect(find.text('만료됨 2'), findsOneWidget);
      expect(_visibleNames(tester), ['치즈', '우유']);

      await repository.upsert(_item('우유', 0));
      await tester.pumpAndSettle();
      expect(find.text('만료됨 1'), findsOneWidget);
      expect(_visibleNames(tester), ['치즈']);
    });
  });

  testWidgets('등록된 아이템이 없으면 기존 등록 안내를 표시한다', (tester) async {
    await _withScreen(tester, [], (_) async {
      expect(find.text('아직 등록된 아이템이 없어요.'), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('좁은 화면과 큰 글씨에서도 필터와 빈 상태를 사용할 수 있다', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _withScreen(tester, [_item('우유', 0)], (_) async {
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('만료됨 0'));
      await tester.pumpAndSettle();
      expect(find.text('만료된 아이템이 없어요.'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('전체 아이템 보기'));
      await tester.tap(find.text('전체 아이템 보기'));
      await tester.pumpAndSettle();
      expect(find.text('우유'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('정렬'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('등록일 오래된순'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('등록일 오래된순'));
      await tester.pumpAndSettle();
      expect(find.text('우유'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, textScale: 2);
  });
}
