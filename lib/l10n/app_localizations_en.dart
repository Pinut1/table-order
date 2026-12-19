// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get customerTab => 'Customer';

  @override
  String get ownerTab => 'Owner';

  @override
  String tableLabel(int table) {
    return 'Table $table';
  }

  @override
  String get categoryAll => 'All';

  @override
  String get categoryMain => 'Meals';

  @override
  String get categorySide => 'Sides';

  @override
  String get categoryDrink => 'Drinks';

  @override
  String get add => 'Add';

  @override
  String cartSummary(int count, String total) {
    return '$count items · $total';
  }

  @override
  String get cartTitle => 'Your order';

  @override
  String get cartEmpty => 'Your cart is empty';

  @override
  String get orderButton => 'Place order';

  @override
  String get ordering => 'Ordering…';

  @override
  String orderPlaced(String code) {
    return 'Order sent (#$code)';
  }

  @override
  String get orderFailed => 'Order failed. Please try again';

  @override
  String get total => 'Total';

  @override
  String get askHint =>
      'What would you like? e.g. something filling, not spicy';

  @override
  String get askButton => 'Suggest';

  @override
  String get aiPick => 'AI picks';

  @override
  String get keywordPick => 'Keyword picks (AI offline)';

  @override
  String get noPick =>
      'Couldn\'t find a match. Could you try asking differently?';

  @override
  String get rateLimited => 'Please try again in a moment';

  @override
  String get translatedByAi => 'AI translation';

  @override
  String get translatedFallback => 'Built-in translation';

  @override
  String get statusReceived => 'New';

  @override
  String get statusCooking => 'Cooking';

  @override
  String get statusServed => 'Served';

  @override
  String get startCooking => 'Start cooking';

  @override
  String get markServed => 'Mark served';

  @override
  String todaySummary(int count, String total) {
    return 'Today: $count orders · $total';
  }

  @override
  String get resetDemo => 'Clear demo orders';

  @override
  String get noOrders => 'No orders yet. Try ordering from the customer screen';

  @override
  String get kitchenNote => 'The kitchen always sees Korean menu names';

  @override
  String get aiError => 'Couldn\'t load suggestions. Please try again shortly';

  @override
  String get loadFailed => 'Couldn\'t load the menu';

  @override
  String get retry => 'Retry';

  @override
  String get resetConfirm => 'Clear all demo orders?';

  @override
  String get cancel => 'Cancel';

  @override
  String get delete => 'Clear';

  @override
  String get myOrders => 'My orders';

  @override
  String get ownerLoginTitle => 'The owner screen needs a login';

  @override
  String get ownerLoginBody =>
      'Try it with the demo owner account. It can only see this demo store\'s orders.';

  @override
  String get ownerLoginButton => 'Log in as demo owner';

  @override
  String get signOut => 'Log out';

  @override
  String get tableQr => 'Table QR';

  @override
  String get tableQrHint =>
      'Scan with a phone to open that table\'s customer screen. Orders show up here right away.';

  @override
  String soldOutItems(String names) {
    return 'Sold out: $names';
  }

  @override
  String get loginFailed => 'Couldn\'t log in';

  @override
  String get reconnecting => 'Lost the live order connection. Reconnecting…';

  @override
  String get sessionExpired => 'Your login expired. Please log in again';

  @override
  String get actionFailed => 'That didn\'t go through. Please try again';

  @override
  String get soldOut => 'Sold out';

  @override
  String get translatedByStore => 'Store translation';

  @override
  String get menuTab => 'Menu';

  @override
  String get localMenuReadOnly =>
      'Menu editing is available in the deployed version connected to the server';

  @override
  String get price => 'Price';

  @override
  String get nameKo => 'Name (Korean)';

  @override
  String get descriptionKo => 'Description (Korean)';

  @override
  String get save => 'Save';

  @override
  String get edit => 'Edit';

  @override
  String get translationReviewed => 'Reviewed';

  @override
  String get translationDraft => 'Not reviewed';

  @override
  String get translationStale => 'Needs re-translation';

  @override
  String get translationMissing => 'Missing';

  @override
  String get aiDraft => 'AI draft';

  @override
  String get reviewAndSave => 'Review & save';

  @override
  String get translationHint =>
      'Don\'t use the AI draft as is — read it, fix it, then save. Saved translations are shown to customers.';

  @override
  String get resetMenu => 'Reset demo menu';

  @override
  String get resetMenuConfirm =>
      'Reset menu, prices, sold-out and translations to the start?';

  @override
  String get topToday => 'Today\'s best sellers';

  @override
  String get staleNote =>
      'Items whose Korean changed show in Korean to customers until the translation is reviewed again';

  @override
  String get sourceChanged =>
      'The Korean menu text changed meanwhile. Please make a new AI draft';

  @override
  String get removeSoldOut => 'Remove sold-out items to order';

  @override
  String priceChanged(String total, String code) {
    return 'Prices changed — ordered for $total (#$code)';
  }
}
