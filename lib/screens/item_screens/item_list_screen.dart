import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/screens/item_screens/services/item_list_service.dart';
import 'package:expiryclock/screens/item_screens/constants/sort_option.dart';
import 'package:expiryclock/screens/item_screens/widgets/sort_options_bottom_sheet.dart';

class ItemListScreen extends ConsumerStatefulWidget {
  const ItemListScreen({super.key});

  @override
  ConsumerState<ItemListScreen> createState() => _ItemListScreenState();
}

class _ItemListScreenState extends ConsumerState<ItemListScreen>
    with WidgetsBindingObserver {
  late final ItemListService _service;
  late final ValueNotifier<int> _versionNotifier;
  SortOption _currentSortOption = SortOption.expiryDateAsc;
  bool _showExpiredOnly = false;
  Timer? _dayChangeTimer;

  @override
  void initState() {
    super.initState();
    final repository = ref.read(itemRepositoryProvider);
    _service = ItemListService(repository);
    _versionNotifier = _service.versionNotifier;
    _versionNotifier.addListener(_refresh);
    WidgetsBinding.instance.addObserver(this);
    _scheduleDayChange();
  }

  @override
  void dispose() {
    _dayChangeTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _versionNotifier.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() => setState(() {});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _scheduleDayChange();
    } else {
      _dayChangeTimer?.cancel();
    }
  }

  void _scheduleDayChange() {
    _dayChangeTimer?.cancel();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _dayChangeTimer = Timer(tomorrow.difference(now), () {
      if (!mounted) return;
      _refresh();
      _scheduleDayChange();
    });
  }

  Future<void> _pickImageFromGallery() async {
    try {
      final imagePath = await _service.pickImageFromGallery();

      if (imagePath != null && mounted) {
        ItemListService.navigateToRegister(context, imagePath);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('이미지를 불러오는데 실패했습니다: $e')));
      }
    }
  }

  void _showSortOptions() {
    showModalBottomSheet(
      context: context,
      builder: (context) => SortOptionsBottomSheet(
        currentSortOption: _currentSortOption,
        onSortOptionSelected: (option) {
          setState(() {
            _currentSortOption = option;
          });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final allItems = _service.getAllItems(sortOption: _currentSortOption);
    final expiredItems = allItems
        .where((item) => item.dDayAt(now) < 0)
        .toList();
    final items = _showExpiredOnly ? expiredItems : allItems;
    return Scaffold(
      appBar: AppBar(
        title: const Text('아이템 리스트'),
        actions: [
          IconButton(
            onPressed: _showSortOptions,
            icon: const Icon(Icons.sort),
            tooltip: '정렬',
          ),
          IconButton(
            onPressed: _pickImageFromGallery,
            icon: const Icon(Icons.photo_library_outlined),
            tooltip: '갤러리',
          ),
          IconButton(
            onPressed: () => ItemListService.navigateToCamera(context),
            icon: const Icon(Icons.camera_alt_outlined),
            tooltip: '카메라',
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ChoiceChip(
                    label: Text('전체 ${allItems.length}'),
                    selected: !_showExpiredOnly,
                    onSelected: (_) => setState(() => _showExpiredOnly = false),
                  ),
                  ChoiceChip(
                    label: Text('만료됨 ${expiredItems.length}'),
                    selected: _showExpiredOnly,
                    onSelected: (_) => setState(() => _showExpiredOnly = true),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: allItems.isEmpty
                  ? const Center(child: Text('아직 등록된 아이템이 없어요.'))
                  : items.isEmpty
                  ? _ExpiredItemsEmptyState(
                      onShowAll: () => setState(() => _showExpiredOnly = false),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) => _ItemTile(
                        item: items[i],
                        daysRemaining: items[i].dDayAt(now),
                      ),
                    ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'settings_button',
        onPressed: () => ItemListService.navigateToSettings(context),
        tooltip: '설정',
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        child: const Icon(Icons.settings),
      ),
    );
  }
}

class _ExpiredItemsEmptyState extends StatelessWidget {
  const _ExpiredItemsEmptyState({required this.onShowAll});

  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 88),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.event_available_outlined,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              '만료된 아이템이 없어요.',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              '오늘이 만료일인 아이템은 아직 포함하지 않아요.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            TextButton(onPressed: onShowAll, child: const Text('전체 아이템 보기')),
          ],
        ),
      ),
    );
  }
}

class _ItemTile extends ConsumerWidget {
  const _ItemTile({required this.item, required this.daysRemaining});
  final ExpiryItem item;
  final int daysRemaining;

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('아이템 삭제'),
        content: Text('\'${item.name}\'을(를) 삭제하시겠습니까?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('삭제'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      final repository = ref.read(itemRepositoryProvider);
      final service = ItemListService(repository);
      await service.deleteItem(item.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('\'${item.name}\'이(가) 삭제되었습니다.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = daysRemaining;
    final dText = d == 0 ? 'D-Day' : (d > 0 ? 'D-$d' : 'D+${-d}');
    return ListTile(
      title: Text(item.name),
      subtitle: Text('${formatDate(item.expiryDate)}  ($dText)'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            onPressed: () => _confirmDelete(context, ref),
            tooltip: '삭제',
          ),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: () => ItemListService.navigateToDetail(context, item),
    );
  }
}
