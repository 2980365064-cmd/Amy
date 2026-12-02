// 记账：分类、档位、关键词规则（移植自 auto-ledger/core/Categories.kt）
import 'model.dart';

/// 消费档位：用来回答"哪些钱是可以省的"
enum Level {
  need('必要', '房租、买菜、通勤这类躲不掉的'),
  flex('弹性', '该花，但能花少一点'),
  want('可省', '不花也不影响生活');

  const Level(this.label, this.desc);
  final String label;
  final String desc;

  static Level? byName(String s) {
    for (final l in values) {
      if (l.name.toUpperCase() == s.toUpperCase()) return l;
    }
    return null;
  }
}

class Categories {
  static const other = '其他';
  static const otherIn = '其他收入';
  static const transfer = '转账';
  static const gift = '人情红包';

  /// 支出分类（顺序即展示顺序）
  static const expense = [
    '餐饮', '外卖', '咖啡饮品', '零食', '买菜', '超市日用', '交通', '打车', '购物', '数码',
    '服饰美妆', '娱乐', '订阅会员', '住房', '水电通讯', '医疗', '学习', '旅行', '快递物流',
    gift, transfer, other,
  ];
  static const income = ['工资', transfer, '红包', '理财', otherIn];

  static const _defaultLevel = {
    '买菜': Level.need, '超市日用': Level.need, '交通': Level.need, '住房': Level.need,
    '水电通讯': Level.need, '医疗': Level.need,
    '外卖': Level.want, '咖啡饮品': Level.want, '零食': Level.want, '娱乐': Level.want,
    '订阅会员': Level.want, '服饰美妆': Level.want,
  };

  static Level defaultLevel(String cat) => _defaultLevel[cat] ?? Level.flex;

  static String emoji(String c) => switch (c) {
        '餐饮' => '🍜',
        '外卖' => '🛵',
        '咖啡饮品' => '🧋',
        '零食' => '🍪',
        '买菜' => '🥬',
        '超市日用' => '🧴',
        '交通' => '🚇',
        '打车' => '🚕',
        '购物' => '🛍️',
        '数码' => '💻',
        '服饰美妆' => '👗',
        '娱乐' => '🎮',
        '订阅会员' => '📺',
        '住房' => '🏠',
        '水电通讯' => '📱',
        '医疗' => '💊',
        '学习' => '📚',
        '旅行' => '✈️',
        '快递物流' => '📦',
        gift => '🧧',
        transfer => '💸',
        '工资' => '💰',
        '红包' => '🧧',
        '理财' => '📈',
        otherIn => '💵',
        _ => '📌',
      };

  static bool valid(String c, TxnType type) => type == TxnType.income ? income.contains(c) : expense.contains(c);

  static bool isUnknown(String c) => c == other || c == otherIn;

  // ------------------------------------------------------------------ 关键词规则
  // 顺序有讲究：外卖、咖啡要在餐饮前面；单车在打车前面；具体的在笼统的前面。

  static const _rules = <(String, List<String>)>[
    ('订阅会员', [
      '会员', '包月', '包年', '连续包', '自动续费', '续费', '订阅', '网盘', '爱奇艺', '腾讯视频', '优酷',
      '芒果TV', '大会员', 'QQ音乐', '网易云音乐', '酷狗', '酷我', 'iCloud', 'App Store', 'Apple Music',
      'WPS', '喜马拉雅', 'ChatGPT', 'Netflix', 'Spotify', '得到App',
    ]),
    ('外卖', ['外卖', '饿了么', '美团外卖', '闪购']),
    ('咖啡饮品', [
      '咖啡', '奶茶', '茶饮', '瑞幸', '星巴克', '喜茶', '奈雪', '蜜雪', '古茗', '茶百道', '霸王茶姬',
      '库迪', 'Manner', '沪上阿姨', '一点点', 'CoCo', '书亦', '茶颜', '柠檬茶', 'Tims', 'M Stand', '幸运咖',
    ]),
    ('零食', [
      '零食', '良品铺子', '三只松鼠', '来伊份', '好想来', '赵一鸣', '零食很忙', '面包', '蛋糕', '甜品',
      '元祖', '85度C', '烘焙', '糕点', '冰淇淋',
    ]),
    ('买菜', [
      '盒马', '叮咚', '朴朴', '美团买菜', '小象超市', '生鲜', '菜市场', '水果', '果蔬', '钱大妈', '百果园',
      '蔬菜', '肉铺', '菜场',
    ]),
    ('快递物流', [
      '货拉拉', '满运', '快狗', '顺丰', '快递', '中通', '圆通', '韵达', '申通', '菜鸟', '丰巢', '寄件',
      '运费', '物流', '搬家', '跑腿', '闪送',
    ]),
    ('交通', [
      '单车', '骑行', '先骑后付', '哈啰', '青桔', '地铁', '公交', '铁路', '12306', '火车票', '高铁',
      '加油', '中石化', '中石油', '停车', 'ETC', '高速', '充电', '交通卡', '地铁卡', '机场',
    ]),
    ('打车', [
      '滴滴', 'T3出行', '享道', '曹操出行', '高德打车', '花小猪', '如祺', '首汽', '出租车', '打车',
      '先乘车后付款', '网约车', '快车', '专车',
    ]),
    ('水电通讯', ['联通', '移动', '电信', '话费', '交费', '缴费', '电费', '水费', '燃气', '国家电网', '宽带', '流量']),
    ('住房', ['房租', '租金', '物业', '自如', '贝壳', '链家', '相寓', '公寓', '住房']),
    ('医疗', ['医院', '药房', '药店', '大药房', '诊所', '体检', '医保', '牙科', '口腔', '卫生院', '医药']),
    ('学习', ['课程', '书店', '当当', '极客时间', '网课', '教育', '培训', '考试', '驾校', '图书', '知识付费']),
    ('服饰美妆', [
      '优衣库', 'ZARA', 'H&M', '服饰', '服装', '女装', '男装', '鞋', '美妆', '化妆', '屈臣氏', '丝芙兰',
      '理发', '美发', '剪发', '洗吹', '美甲', '美容', '发型', '烫染', '护肤',
    ]),
    ('数码', ['数码', '电器', 'Apple Store', '显卡', '耳机', '手机', '电脑', '笔记本', '相机', '苏宁']),
    ('旅行', ['酒店', '携程', '飞猪', '去哪儿', '民宿', '景区', '门票', '途牛', '同程', '航空', '机票', '宾馆']),
    ('娱乐', [
      '电影', '影城', '影院', '猫眼', '淘票票', 'KTV', '游戏', 'Steam', '剧本杀', '密室', '演出', '大麦',
      '酒吧', '桌游', '网吧', '台球', '健身', '球馆', '游泳', '按摩', '足疗', '洗浴',
    ]),
    ('超市日用', [
      '超市', '便利店', '联华', '华联', '永辉', '沃尔玛', '大润发', '物美', '罗森', '全家', '7-11',
      '便利蜂', '美宜佳', '逸刻', '山姆', 'Costco', '麦德龙', '日用', '百货', '名创优品',
    ]),
    ('餐饮', [
      '餐饮', '餐厅', '饭店', '食堂', '小吃', '面馆', '火锅', '烧烤', '煎饼', '肯德基', '麦当劳', '汉堡',
      '必胜客', '萨莉亚', '老乡鸡', '海底捞', '快餐', '米线', '麻辣烫', '饺子', '包子', '早餐', '饭',
      '面', '粉', '饼', '餐', '食府', '酒楼', '烤肉', '寿司', '料理', '串',
    ]),
    ('购物', ['淘宝', '天猫', '京东', '拼多多', '抖音电商', '闲鱼', '唯品会', '得物', '1688', '小红书', '抖音']),
  ];

  static const _incomeRules = <(String, List<String>)>[
    ('工资', ['工资', '薪', '代发', '奖金', '报销']),
    ('理财', ['收益', '利息', '理财', '基金', '分红']),
    ('红包', ['红包']),
    (transfer, ['转账']),
  ];

  /// 支付宝自带的"交易分类" → 我们的分类（关键词匹配不上时用）
  static const _alipayMap = {
    '餐饮美食': '餐饮', '交通出行': '交通', '日用百货': '超市日用', '数码电器': '数码',
    '服饰装扮': '服饰美妆', '美容美发': '服饰美妆', '文化休闲': '娱乐', '运动户外': '娱乐',
    '住房物业': '住房', '充值缴费': '水电通讯', '医疗健康': '医疗', '教育培训': '学习',
    '酒店旅游': '旅行', '爱车养车': '交通', '母婴亲子': '购物', '家居家装': '购物',
    '亲友代付': gift, '转账红包': transfer,
  };

  static bool _has(String s, String kw) => s.toLowerCase().contains(kw.toLowerCase());

  static String? _match(List<(String, List<String>)> rules, String merchant, String item) {
    // 商户名用全部关键词；商品描述只用两个字以上的关键词，避免"面""饼"这种单字误伤
    for (final (cat, kws) in rules) {
      if (kws.any((k) => _has(merchant, k))) return cat;
    }
    for (final (cat, kws) in rules) {
      if (kws.any((k) => k.length >= 2 && _has(item, k))) return cat;
    }
    return null;
  }

  /// 根据账单里的信息猜分类
  static String guess(Txn t) {
    final merchant = t.counterparty != '/' ? t.counterparty : '';
    final item = t.item;
    final raw = t.rawCategory;
    if (t.type == TxnType.income) {
      final m = _match(_incomeRules, merchant, '$item $raw');
      if (m != null) return m;
      if (raw.contains('红包')) return '红包';
      if (raw.contains('转账')) return transfer;
      return otherIn;
    }
    // 微信的转账、红包：一般是给人的钱
    if (raw == '转账' || raw.startsWith('转账')) return transfer;
    if (raw.contains('红包')) return gift;
    final m = _match(_rules, merchant, item);
    if (m != null) return m;
    final a = _alipayMap[raw];
    if (a != null) return (a == transfer && item.contains('红包')) ? gift : a;
    return other;
  }
}
