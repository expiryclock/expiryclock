// external
import 'package:expiryclock/core/models/expiry_item_factory.dart';
import 'package:flutter/foundation.dart';
import 'package:ulid/ulid.dart';

// internal
import 'package:expiryclock/core/constants/analysis_defaults.dart';
import 'package:expiryclock/core/data/item_repository.dart';
import 'package:expiryclock/core/models/expiry_item.dart';
import 'package:expiryclock/shared/services/image_storage_service.dart';
import 'package:expiryclock/shared/services/image_analysis_service.dart';
import 'package:expiryclock/shared/models/image_analysis_result.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_auth.dart';
import 'package:expiryclock/shared/ai/chatgpt/chatgpt_client.dart';

/// 촬영된 이미지 처리 결과
class CaptureResult {
  final String itemId;
  final String imagePath;

  const CaptureResult({required this.itemId, required this.imagePath});
}

/// 카메라 촬영 비즈니스 로직을 담당하는 서비스
class CameraShootService {
  final ItemRepository _repository;
  final Future<ImageAnalysisResult?> Function(String) _analyzeImage;

  CameraShootService(
    this._repository, {
    Future<ImageAnalysisResult?> Function(String)? analyzeImage,
  }) : _analyzeImage = analyzeImage ?? ImageAnalysisService().analysis;

  /// 촬영된 이미지를 처리하고 임시 아이템을 생성합니다.
  ///
  /// [capturedImagePath] 카메라로 촬영한 임시 이미지 경로
  ///
  /// 반환값: [CaptureResult] 생성된 아이템 ID와 저장된 이미지 경로
  Future<CaptureResult> processCapture(
    String capturedImagePath, {
    void Function(String message)? onAnalysisError,
  }) async {
    // 사진 촬영 즉시 해당 아이템 고유 아이디 생성
    final itemId = Ulid().toString();
    final now = DateTime.now();

    // 임시 이미지를 앱에서 관리하는 영구 저장소에 별도 저장
    final savedImagePath = await ImageStorageService.instance.saveImage(
      capturedImagePath,
      fileName: itemId,
    );

    // 임시 아이템 생성 (기본값으로 사용)
    final tempItem = ExpiryItemFactory.createTemporary(
      id: itemId,
      imagePath: savedImagePath,
      now: now,
    );

    // Hive DB에 임시 아이템 저장
    await _repository.upsert(tempItem);

    // 백그라운드에서 LLM API 호출 및 업데이트 (비동기, 결과 대기 안 함)
    analyzeAndUpdateItem(
      itemId,
      savedImagePath,
      now,
      onAnalysisError: onAnalysisError,
    );

    return CaptureResult(itemId: itemId, imagePath: savedImagePath);
  }

  // 백그라운드에서 이미지 분석 후 아이템 업데이트
  Future<void> analyzeAndUpdateItem(
    String itemId,
    String imagePath,
    DateTime registeredAt, {
    void Function(String message)? onAnalysisError,
  }) async {
    String? failureMessage;
    try {
      // 이미지 분석
      final analysisResult = await _analyzeImage(imagePath);

      // 분석을 기다리는 동안 삭제한 항목은 복원하거나 다른 항목에 합치지 않습니다.
      if (_repository.getById(itemId) == null) return;

      // 분석 결과에서 정보 추출
      String itemName = AnalysisDefaults.defaultItemName;
      String itemCategory = AnalysisDefaults.defaultItemCategory;
      DateTime itemExpiryDate = registeredAt.add(
        const Duration(days: AnalysisDefaults.defaultExpiryDays),
      );

      if (analysisResult != null && !analysisResult.isEmpty) {
        itemName = analysisResult.item;
        itemCategory = analysisResult.category;
        if (itemName.trim().isEmpty) {
          itemName = itemCategory.trim().isNotEmpty
              ? itemCategory
              : AnalysisDefaults.defaultItemName;
        }

        // 만료기한 파싱 시도
        final parsedDate = analysisResult.parseExpiryDate();
        if (parsedDate != null) {
          itemExpiryDate = parsedDate;
        }
      }

      // DB에서 동일한 아이템 검색 (name, category, expiryDate가 모두 일치)
      final existingItems = _repository.getAll();
      ExpiryItem? duplicateItem;

      for (final item in existingItems) {
        if (item.name == itemName &&
            item.category == itemCategory &&
            item.expiryDateMillis == itemExpiryDate.millisecondsSinceEpoch) {
          duplicateItem = item;
          break;
        }
      }

      if (duplicateItem != null) {
        // 중복 아이템이 존재하면 수량만 1 증가
        final updatedItem = ExpiryItem.fromDateTime(
          id: duplicateItem.id,
          images: duplicateItem.images,
          name: duplicateItem.name,
          category: duplicateItem.category,
          expiryDate: duplicateItem.expiryDate,
          registeredAt: duplicateItem.registeredAt,
          notifyBeforeDays: duplicateItem.notifyBeforeDays,
          memo: duplicateItem.memo,
          quantity: duplicateItem.quantity + 1,
        );

        await _repository.upsert(updatedItem);
        debugPrint(
          '기존 아이템 수량 증가: $itemName (${duplicateItem.quantity} -> ${duplicateItem.quantity + 1})',
        );

        // 새로 등록한 임시 아이템은 삭제 (이미지도 함께)
        await _repository.remove(itemId);
      } else {
        // 중복이 없으면 분석 결과로 아이템 업데이트
        final updatedItem = ExpiryItem.fromDateTime(
          id: itemId,
          images: [imagePath],
          name: itemName,
          category: itemCategory,
          expiryDate: itemExpiryDate,
          registeredAt: registeredAt,
          notifyBeforeDays: 2,
          memo: "",
        );

        await _repository.upsert(updatedItem);
        debugPrint('아이템 분석 완료: $itemName ($itemCategory)');
      }
    } on ChatGptException catch (error) {
      failureMessage = error.message;
    } on ChatGptAuthException catch (error) {
      failureMessage = error.message;
    } catch (_) {
      failureMessage = '사진 분석에 실패했어요. 저장된 항목을 직접 수정할 수 있어요.';
    }
    if (failureMessage != null) {
      await _markAnalysisFailed(itemId, imagePath, registeredAt);
      onAnalysisError?.call(failureMessage);
      debugPrint('사진 분석 실패: 수동 입력 가능');
    }
  }

  Future<void> _markAnalysisFailed(
    String itemId,
    String imagePath,
    DateTime registeredAt,
  ) async {
    try {
      final current = _repository.getById(itemId);
      if (current == null) return;
      final temporary = ExpiryItemFactory.createTemporary(
        id: itemId,
        imagePath: imagePath,
        now: registeredAt,
      );
      // 분석을 기다리는 동안 사용자가 수정하거나 삭제한 항목은 건드리지 않습니다.
      if (current.name != temporary.name ||
          current.category != temporary.category ||
          current.expiryDateMillis != temporary.expiryDateMillis ||
          current.registeredAtMillis != temporary.registeredAtMillis ||
          current.notifyBeforeDays != temporary.notifyBeforeDays ||
          current.memo != temporary.memo ||
          current.quantity != temporary.quantity ||
          !listEquals(current.images, temporary.images)) {
        return;
      }
      await _repository.upsert(
        ExpiryItem(
          id: current.id,
          images: current.images,
          name: AnalysisDefaults.defaultItemName,
          category: current.category,
          expiryDateMillis: current.expiryDateMillis,
          registeredAtMillis: current.registeredAtMillis,
          notifyBeforeDays: current.notifyBeforeDays,
          memo: current.memo,
          quantity: current.quantity,
        ),
      );
    } catch (_) {
      debugPrint('분석 실패 상태를 저장하지 못했습니다.');
    }
  }
}
