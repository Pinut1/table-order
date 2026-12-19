// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Vietnamese (`vi`).
class AppLocalizationsVi extends AppLocalizations {
  AppLocalizationsVi([String locale = 'vi']) : super(locale);

  @override
  String get customerTab => 'Khách hàng';

  @override
  String get ownerTab => 'Chủ quán';

  @override
  String tableLabel(int table) {
    return 'Bàn $table';
  }

  @override
  String get categoryAll => 'Tất cả';

  @override
  String get categoryMain => 'Món chính';

  @override
  String get categorySide => 'Món phụ';

  @override
  String get categoryDrink => 'Đồ uống';

  @override
  String get add => 'Thêm';

  @override
  String cartSummary(int count, String total) {
    return '$count món · $total';
  }

  @override
  String get cartTitle => 'Giỏ hàng';

  @override
  String get cartEmpty => 'Giỏ hàng đang trống';

  @override
  String get orderButton => 'Đặt món';

  @override
  String get ordering => 'Đang đặt…';

  @override
  String orderPlaced(String code) {
    return 'Đã gửi đơn (#$code)';
  }

  @override
  String get orderFailed => 'Đặt món thất bại. Vui lòng thử lại';

  @override
  String get total => 'Tổng';

  @override
  String get askHint => 'Bạn muốn ăn gì? VD: món no bụng, không cay';

  @override
  String get askButton => 'Gợi ý';

  @override
  String get aiPick => 'AI gợi ý';

  @override
  String get keywordPick => 'Gợi ý theo từ khóa (AI chưa kết nối)';

  @override
  String get noPick => 'Không tìm thấy món phù hợp. Bạn thử nói cách khác nhé?';

  @override
  String get rateLimited => 'Vui lòng thử lại sau giây lát';

  @override
  String get translatedByAi => 'AI dịch';

  @override
  String get translatedFallback => 'Bản dịch có sẵn';

  @override
  String get statusReceived => 'Mới';

  @override
  String get statusCooking => 'Đang nấu';

  @override
  String get statusServed => 'Đã phục vụ';

  @override
  String get startCooking => 'Bắt đầu nấu';

  @override
  String get markServed => 'Đã phục vụ';

  @override
  String todaySummary(int count, String total) {
    return 'Hôm nay: $count đơn · $total';
  }

  @override
  String get resetDemo => 'Xóa đơn demo';

  @override
  String get noOrders => 'Chưa có đơn. Hãy thử đặt món ở màn hình khách hàng';

  @override
  String get kitchenNote => 'Bếp luôn thấy tên món bằng tiếng Hàn';

  @override
  String get aiError => 'Không tải được gợi ý. Vui lòng thử lại sau';

  @override
  String get loadFailed => 'Không tải được thực đơn';

  @override
  String get retry => 'Thử lại';

  @override
  String get resetConfirm => 'Xóa tất cả đơn demo?';

  @override
  String get cancel => 'Hủy';

  @override
  String get delete => 'Xóa';

  @override
  String get myOrders => 'Đơn của tôi';

  @override
  String get ownerLoginTitle => 'Màn hình chủ quán cần đăng nhập';

  @override
  String get ownerLoginBody =>
      'Hãy thử bằng tài khoản chủ quán demo. Tài khoản này chỉ xem được đơn của quán demo.';

  @override
  String get ownerLoginButton => 'Đăng nhập chủ quán demo';

  @override
  String get signOut => 'Đăng xuất';

  @override
  String get tableQr => 'Mã QR bàn';

  @override
  String get tableQrHint =>
      'Quét bằng điện thoại để mở màn hình khách của bàn đó. Đơn sẽ hiện ngay ở đây.';

  @override
  String soldOutItems(String names) {
    return 'Hết món: $names';
  }

  @override
  String get loginFailed => 'Không đăng nhập được';

  @override
  String get reconnecting => 'Mất kết nối đơn trực tiếp. Đang kết nối lại…';

  @override
  String get sessionExpired =>
      'Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại';

  @override
  String get actionFailed => 'Chưa thực hiện được. Vui lòng thử lại';

  @override
  String get soldOut => 'Hết món';

  @override
  String get translatedByStore => 'Bản dịch của quán';

  @override
  String get menuTab => 'Thực đơn';

  @override
  String get localMenuReadOnly =>
      'Chỉnh sửa thực đơn chỉ có ở bản triển khai kết nối máy chủ';

  @override
  String get price => 'Giá';

  @override
  String get nameKo => 'Tên món (tiếng Hàn)';

  @override
  String get descriptionKo => 'Mô tả (tiếng Hàn)';

  @override
  String get save => 'Lưu';

  @override
  String get edit => 'Sửa';

  @override
  String get translationReviewed => 'Đã duyệt';

  @override
  String get translationDraft => 'Chưa duyệt';

  @override
  String get translationStale => 'Cần dịch lại';

  @override
  String get translationMissing => 'Chưa có';

  @override
  String get aiDraft => 'Bản nháp AI';

  @override
  String get reviewAndSave => 'Duyệt và lưu';

  @override
  String get translationHint =>
      'Đừng dùng nguyên bản nháp AI — hãy đọc, sửa rồi lưu. Bản dịch đã lưu sẽ hiện cho khách.';

  @override
  String get resetMenu => 'Khôi phục thực đơn demo';

  @override
  String get resetMenuConfirm =>
      'Khôi phục thực đơn, giá, hết món và bản dịch về ban đầu?';

  @override
  String get topToday => 'Món bán chạy hôm nay';

  @override
  String get staleNote =>
      'Món đã đổi tiếng Hàn sẽ hiện bằng tiếng Hàn cho khách cho đến khi bản dịch được duyệt lại';

  @override
  String get sourceChanged =>
      'Tên món tiếng Hàn vừa thay đổi. Hãy tạo lại bản nháp AI';

  @override
  String get removeSoldOut => 'Hãy bỏ món đã hết để đặt';

  @override
  String priceChanged(String total, String code) {
    return 'Giá đã thay đổi — đã đặt với $total (#$code)';
  }
}
