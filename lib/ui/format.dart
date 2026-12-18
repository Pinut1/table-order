import 'package:intl/intl.dart';

String won(int amount, String lang) => switch (lang) {
      'ko' => '${NumberFormat.decimalPattern('ko').format(amount)}원',
      'vi' => '${NumberFormat.decimalPattern('vi').format(amount)} ₩',
      _ => '₩${NumberFormat.decimalPattern('en').format(amount)}',
    };
