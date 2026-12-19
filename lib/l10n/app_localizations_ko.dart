// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Korean (`ko`).
class AppLocalizationsKo extends AppLocalizations {
  AppLocalizationsKo([String locale = 'ko']) : super(locale);

  @override
  String get customerTab => '손님 화면';

  @override
  String get ownerTab => '사장님 화면';

  @override
  String tableLabel(int table) {
    return '$table번 테이블';
  }

  @override
  String get categoryAll => '전체';

  @override
  String get categoryMain => '식사';

  @override
  String get categorySide => '사이드';

  @override
  String get categoryDrink => '음료';

  @override
  String get add => '담기';

  @override
  String cartSummary(int count, String total) {
    return '$count개 · $total';
  }

  @override
  String get cartTitle => '장바구니';

  @override
  String get cartEmpty => '장바구니가 비어 있어요';

  @override
  String get orderButton => '주문하기';

  @override
  String get ordering => '주문 중…';

  @override
  String orderPlaced(String code) {
    return '주문이 들어갔어요 (#$code)';
  }

  @override
  String get orderFailed => '주문에 실패했어요. 다시 눌러 주세요';

  @override
  String get total => '합계';

  @override
  String get askHint => '무엇을 드시고 싶으세요? 예) 안 매운 걸로 든든하게';

  @override
  String get askButton => '추천';

  @override
  String get aiPick => 'AI 추천';

  @override
  String get keywordPick => '키워드 추천 (AI 연결 안 됨)';

  @override
  String get noPick => '맞는 메뉴를 찾지 못했어요. 다르게 말해 보시겠어요?';

  @override
  String get rateLimited => '잠시 후 다시 시도해 주세요';

  @override
  String get translatedByAi => 'AI 번역';

  @override
  String get translatedFallback => '기본 번역';

  @override
  String get statusReceived => '접수';

  @override
  String get statusCooking => '조리 중';

  @override
  String get statusServed => '완료';

  @override
  String get startCooking => '조리 시작';

  @override
  String get markServed => '서빙 완료';

  @override
  String todaySummary(int count, String total) {
    return '오늘 주문 $count건 · 매출 $total';
  }

  @override
  String get resetDemo => '데모 주문 지우기';

  @override
  String get noOrders => '아직 주문이 없어요. 손님 화면에서 주문해 보세요';

  @override
  String get kitchenNote => '주방에는 항상 한국어 메뉴명으로 보여요';

  @override
  String get aiError => '추천을 불러오지 못했어요. 잠시 후 다시 시도해 주세요';

  @override
  String get loadFailed => '메뉴를 불러오지 못했어요';

  @override
  String get retry => '다시 시도';

  @override
  String get resetConfirm => '데모 주문을 모두 지울까요?';

  @override
  String get cancel => '취소';

  @override
  String get delete => '지우기';

  @override
  String get myOrders => '내 주문';

  @override
  String get ownerLoginTitle => '사장님 화면은 로그인이 필요해요';

  @override
  String get ownerLoginBody =>
      '데모용 사장님 계정으로 바로 들어가 볼 수 있어요. 이 계정은 이 데모 매장의 주문만 볼 수 있어요.';

  @override
  String get ownerLoginButton => '체험 사장님으로 로그인';

  @override
  String get signOut => '로그아웃';

  @override
  String get tableQr => '테이블 QR';

  @override
  String get tableQrHint => '휴대폰 카메라로 찍으면 그 테이블의 손님 화면이 열려요. 주문하면 이 화면에 바로 떠요.';

  @override
  String soldOutItems(String names) {
    return '품절된 메뉴가 있어요: $names';
  }

  @override
  String get loginFailed => '로그인하지 못했어요';

  @override
  String get reconnecting => '주문 알림 연결이 끊겼어요. 다시 연결하는 중이에요';

  @override
  String get sessionExpired => '로그인이 만료됐어요. 다시 로그인해 주세요';

  @override
  String get actionFailed => '처리하지 못했어요. 다시 눌러 주세요';
}
