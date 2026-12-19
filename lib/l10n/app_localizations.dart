import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ko.dart';
import 'app_localizations_vi.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('ko'),
    Locale('vi'),
  ];

  /// No description provided for @customerTab.
  ///
  /// In ko, this message translates to:
  /// **'손님 화면'**
  String get customerTab;

  /// No description provided for @ownerTab.
  ///
  /// In ko, this message translates to:
  /// **'사장님 화면'**
  String get ownerTab;

  /// No description provided for @tableLabel.
  ///
  /// In ko, this message translates to:
  /// **'{table}번 테이블'**
  String tableLabel(int table);

  /// No description provided for @categoryAll.
  ///
  /// In ko, this message translates to:
  /// **'전체'**
  String get categoryAll;

  /// No description provided for @categoryMain.
  ///
  /// In ko, this message translates to:
  /// **'식사'**
  String get categoryMain;

  /// No description provided for @categorySide.
  ///
  /// In ko, this message translates to:
  /// **'사이드'**
  String get categorySide;

  /// No description provided for @categoryDrink.
  ///
  /// In ko, this message translates to:
  /// **'음료'**
  String get categoryDrink;

  /// No description provided for @add.
  ///
  /// In ko, this message translates to:
  /// **'담기'**
  String get add;

  /// No description provided for @cartSummary.
  ///
  /// In ko, this message translates to:
  /// **'{count}개 · {total}'**
  String cartSummary(int count, String total);

  /// No description provided for @cartTitle.
  ///
  /// In ko, this message translates to:
  /// **'장바구니'**
  String get cartTitle;

  /// No description provided for @cartEmpty.
  ///
  /// In ko, this message translates to:
  /// **'장바구니가 비어 있어요'**
  String get cartEmpty;

  /// No description provided for @orderButton.
  ///
  /// In ko, this message translates to:
  /// **'주문하기'**
  String get orderButton;

  /// No description provided for @ordering.
  ///
  /// In ko, this message translates to:
  /// **'주문 중…'**
  String get ordering;

  /// No description provided for @orderPlaced.
  ///
  /// In ko, this message translates to:
  /// **'주문이 들어갔어요 (#{code})'**
  String orderPlaced(String code);

  /// No description provided for @orderFailed.
  ///
  /// In ko, this message translates to:
  /// **'주문에 실패했어요. 다시 눌러 주세요'**
  String get orderFailed;

  /// No description provided for @total.
  ///
  /// In ko, this message translates to:
  /// **'합계'**
  String get total;

  /// No description provided for @askHint.
  ///
  /// In ko, this message translates to:
  /// **'무엇을 드시고 싶으세요? 예) 안 매운 걸로 든든하게'**
  String get askHint;

  /// No description provided for @askButton.
  ///
  /// In ko, this message translates to:
  /// **'추천'**
  String get askButton;

  /// No description provided for @aiPick.
  ///
  /// In ko, this message translates to:
  /// **'AI 추천'**
  String get aiPick;

  /// No description provided for @keywordPick.
  ///
  /// In ko, this message translates to:
  /// **'키워드 추천 (AI 연결 안 됨)'**
  String get keywordPick;

  /// No description provided for @noPick.
  ///
  /// In ko, this message translates to:
  /// **'맞는 메뉴를 찾지 못했어요. 다르게 말해 보시겠어요?'**
  String get noPick;

  /// No description provided for @rateLimited.
  ///
  /// In ko, this message translates to:
  /// **'잠시 후 다시 시도해 주세요'**
  String get rateLimited;

  /// No description provided for @translatedByAi.
  ///
  /// In ko, this message translates to:
  /// **'AI 번역'**
  String get translatedByAi;

  /// No description provided for @translatedFallback.
  ///
  /// In ko, this message translates to:
  /// **'기본 번역'**
  String get translatedFallback;

  /// No description provided for @statusReceived.
  ///
  /// In ko, this message translates to:
  /// **'접수'**
  String get statusReceived;

  /// No description provided for @statusCooking.
  ///
  /// In ko, this message translates to:
  /// **'조리 중'**
  String get statusCooking;

  /// No description provided for @statusServed.
  ///
  /// In ko, this message translates to:
  /// **'완료'**
  String get statusServed;

  /// No description provided for @startCooking.
  ///
  /// In ko, this message translates to:
  /// **'조리 시작'**
  String get startCooking;

  /// No description provided for @markServed.
  ///
  /// In ko, this message translates to:
  /// **'서빙 완료'**
  String get markServed;

  /// No description provided for @todaySummary.
  ///
  /// In ko, this message translates to:
  /// **'오늘 주문 {count}건 · 매출 {total}'**
  String todaySummary(int count, String total);

  /// No description provided for @resetDemo.
  ///
  /// In ko, this message translates to:
  /// **'데모 주문 지우기'**
  String get resetDemo;

  /// No description provided for @noOrders.
  ///
  /// In ko, this message translates to:
  /// **'아직 주문이 없어요. 손님 화면에서 주문해 보세요'**
  String get noOrders;

  /// No description provided for @kitchenNote.
  ///
  /// In ko, this message translates to:
  /// **'주방에는 항상 한국어 메뉴명으로 보여요'**
  String get kitchenNote;

  /// No description provided for @aiError.
  ///
  /// In ko, this message translates to:
  /// **'추천을 불러오지 못했어요. 잠시 후 다시 시도해 주세요'**
  String get aiError;

  /// No description provided for @loadFailed.
  ///
  /// In ko, this message translates to:
  /// **'메뉴를 불러오지 못했어요'**
  String get loadFailed;

  /// No description provided for @retry.
  ///
  /// In ko, this message translates to:
  /// **'다시 시도'**
  String get retry;

  /// No description provided for @resetConfirm.
  ///
  /// In ko, this message translates to:
  /// **'데모 주문을 모두 지울까요?'**
  String get resetConfirm;

  /// No description provided for @cancel.
  ///
  /// In ko, this message translates to:
  /// **'취소'**
  String get cancel;

  /// No description provided for @delete.
  ///
  /// In ko, this message translates to:
  /// **'지우기'**
  String get delete;

  /// No description provided for @myOrders.
  ///
  /// In ko, this message translates to:
  /// **'내 주문'**
  String get myOrders;

  /// No description provided for @ownerLoginTitle.
  ///
  /// In ko, this message translates to:
  /// **'사장님 화면은 로그인이 필요해요'**
  String get ownerLoginTitle;

  /// No description provided for @ownerLoginBody.
  ///
  /// In ko, this message translates to:
  /// **'데모용 사장님 계정으로 바로 들어가 볼 수 있어요. 이 계정은 이 데모 매장의 주문만 볼 수 있어요.'**
  String get ownerLoginBody;

  /// No description provided for @ownerLoginButton.
  ///
  /// In ko, this message translates to:
  /// **'체험 사장님으로 로그인'**
  String get ownerLoginButton;

  /// No description provided for @signOut.
  ///
  /// In ko, this message translates to:
  /// **'로그아웃'**
  String get signOut;

  /// No description provided for @tableQr.
  ///
  /// In ko, this message translates to:
  /// **'테이블 QR'**
  String get tableQr;

  /// No description provided for @tableQrHint.
  ///
  /// In ko, this message translates to:
  /// **'휴대폰 카메라로 찍으면 그 테이블의 손님 화면이 열려요. 주문하면 이 화면에 바로 떠요.'**
  String get tableQrHint;

  /// No description provided for @soldOutItems.
  ///
  /// In ko, this message translates to:
  /// **'품절된 메뉴가 있어요: {names}'**
  String soldOutItems(String names);

  /// No description provided for @loginFailed.
  ///
  /// In ko, this message translates to:
  /// **'로그인하지 못했어요'**
  String get loginFailed;

  /// No description provided for @reconnecting.
  ///
  /// In ko, this message translates to:
  /// **'주문 알림 연결이 끊겼어요. 다시 연결하는 중이에요'**
  String get reconnecting;

  /// No description provided for @sessionExpired.
  ///
  /// In ko, this message translates to:
  /// **'로그인이 만료됐어요. 다시 로그인해 주세요'**
  String get sessionExpired;

  /// No description provided for @actionFailed.
  ///
  /// In ko, this message translates to:
  /// **'처리하지 못했어요. 다시 눌러 주세요'**
  String get actionFailed;

  /// No description provided for @soldOut.
  ///
  /// In ko, this message translates to:
  /// **'품절'**
  String get soldOut;

  /// No description provided for @translatedByStore.
  ///
  /// In ko, this message translates to:
  /// **'매장 번역'**
  String get translatedByStore;

  /// No description provided for @menuTab.
  ///
  /// In ko, this message translates to:
  /// **'메뉴 관리'**
  String get menuTab;

  /// No description provided for @localMenuReadOnly.
  ///
  /// In ko, this message translates to:
  /// **'메뉴 관리는 서버에 연결된 배포 버전에서 할 수 있어요'**
  String get localMenuReadOnly;

  /// No description provided for @price.
  ///
  /// In ko, this message translates to:
  /// **'가격'**
  String get price;

  /// No description provided for @nameKo.
  ///
  /// In ko, this message translates to:
  /// **'메뉴 이름 (한국어)'**
  String get nameKo;

  /// No description provided for @descriptionKo.
  ///
  /// In ko, this message translates to:
  /// **'설명 (한국어)'**
  String get descriptionKo;

  /// No description provided for @save.
  ///
  /// In ko, this message translates to:
  /// **'저장'**
  String get save;

  /// No description provided for @edit.
  ///
  /// In ko, this message translates to:
  /// **'수정'**
  String get edit;

  /// No description provided for @translationReviewed.
  ///
  /// In ko, this message translates to:
  /// **'확인됨'**
  String get translationReviewed;

  /// No description provided for @translationDraft.
  ///
  /// In ko, this message translates to:
  /// **'확인 전'**
  String get translationDraft;

  /// No description provided for @translationStale.
  ///
  /// In ko, this message translates to:
  /// **'다시 번역 필요'**
  String get translationStale;

  /// No description provided for @translationMissing.
  ///
  /// In ko, this message translates to:
  /// **'번역 없음'**
  String get translationMissing;

  /// No description provided for @aiDraft.
  ///
  /// In ko, this message translates to:
  /// **'AI 번역 초안'**
  String get aiDraft;

  /// No description provided for @reviewAndSave.
  ///
  /// In ko, this message translates to:
  /// **'확인하고 저장'**
  String get reviewAndSave;

  /// No description provided for @translationHint.
  ///
  /// In ko, this message translates to:
  /// **'AI 초안을 그대로 쓰지 말고 읽어 보고 고친 뒤 저장하세요. 저장한 번역이 손님 화면에 나가요.'**
  String get translationHint;

  /// No description provided for @resetMenu.
  ///
  /// In ko, this message translates to:
  /// **'데모 메뉴 되돌리기'**
  String get resetMenu;

  /// No description provided for @resetMenuConfirm.
  ///
  /// In ko, this message translates to:
  /// **'메뉴·가격·품절·번역을 처음 상태로 되돌릴까요?'**
  String get resetMenuConfirm;

  /// No description provided for @topToday.
  ///
  /// In ko, this message translates to:
  /// **'오늘 많이 팔린 메뉴'**
  String get topToday;

  /// No description provided for @staleNote.
  ///
  /// In ko, this message translates to:
  /// **'한국어가 바뀐 메뉴는 번역을 다시 확인할 때까지 손님에게 한국어로 보여요'**
  String get staleNote;

  /// No description provided for @sourceChanged.
  ///
  /// In ko, this message translates to:
  /// **'그사이 한국어 메뉴가 바뀌었어요. AI 초안을 다시 만들어 주세요'**
  String get sourceChanged;

  /// No description provided for @removeSoldOut.
  ///
  /// In ko, this message translates to:
  /// **'품절된 메뉴를 빼야 주문할 수 있어요'**
  String get removeSoldOut;

  /// No description provided for @priceChanged.
  ///
  /// In ko, this message translates to:
  /// **'가격이 바뀌어 {total}으로 주문됐어요 (#{code})'**
  String priceChanged(String total, String code);
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'ko', 'vi'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ko':
      return AppLocalizationsKo();
    case 'vi':
      return AppLocalizationsVi();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
