enum OrderStatus { received, cooking, served }

class OrderLine {
  const OrderLine({required this.itemId, required this.nameKo, required this.unitPrice, required this.qty});

  final String itemId;
  final String nameKo; // 주문 시점의 이름·가격을 그대로 남긴다 (메뉴가 바뀌어도 주문서는 그대로)
  final int unitPrice;
  final int qty;

  int get subtotal => unitPrice * qty;

  Map<String, dynamic> toJson() => {'itemId': itemId, 'nameKo': nameKo, 'unitPrice': unitPrice, 'qty': qty};

  factory OrderLine.fromJson(Map<String, dynamic> j) => OrderLine(
    itemId: j['itemId'] as String,
    nameKo: j['nameKo'] as String,
    unitPrice: j['unitPrice'] as int,
    qty: j['qty'] as int,
  );
}

class Order {
  const Order({
    required this.id,
    required this.idempotencyKey,
    required this.table,
    required this.lines,
    required this.createdAt,
    required this.status,
    this.token,
  });

  final String id;
  final String idempotencyKey;
  final int table;
  final List<OrderLine> lines;
  final DateTime createdAt;
  final OrderStatus status;

  /// 서버 주문일 때 손님이 자기 주문 상태를 조회할 비밀값 (주방 화면 주문에는 없음)
  final String? token;

  int get total => lines.fold(0, (sum, l) => sum + l.subtotal);
  String get shortCode => id.substring(0, 4).toUpperCase();

  Order copyWith({OrderStatus? status}) => Order(
    id: id,
    idempotencyKey: idempotencyKey,
    table: table,
    lines: lines,
    createdAt: createdAt,
    status: status ?? this.status,
    token: token,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'idempotencyKey': idempotencyKey,
    'table': table,
    'lines': [for (final l in lines) l.toJson()],
    'createdAt': createdAt.toIso8601String(),
    'status': status.name,
  };

  factory Order.fromJson(Map<String, dynamic> j) => Order(
    id: j['id'] as String,
    idempotencyKey: j['idempotencyKey'] as String,
    table: j['table'] as int,
    lines: [for (final l in j['lines'] as List) OrderLine.fromJson(l as Map<String, dynamic>)],
    createdAt: DateTime.parse(j['createdAt'] as String),
    status: OrderStatus.values.byName(j['status'] as String),
  );

  /// 서버(API·DB)가 주는 모양 → Order. API는 camelCase, DB 조회는 snake_case라 둘 다 받는다.
  factory Order.fromServer(Map<String, dynamic> j, {String? token}) {
    final items = (j['lines'] ?? j['items'] ?? const []) as List;
    return Order(
      id: j['id'] as String,
      idempotencyKey: '',
      table: (j['table'] ?? j['table_no']) as int,
      status: OrderStatus.values.byName(j['status'] as String),
      createdAt: DateTime.parse((j['createdAt'] ?? j['created_at']) as String).toLocal(),
      token: token,
      lines: [
        for (final i in items.cast<Map<String, dynamic>>())
          OrderLine(
            itemId: (i['itemId'] ?? i['menu_id']) as String,
            nameKo: (i['nameKo'] ?? i['name_ko']) as String,
            unitPrice: (i['unitPrice'] ?? i['unit_price']) as int,
            qty: i['qty'] as int,
          ),
      ],
    );
  }
}
