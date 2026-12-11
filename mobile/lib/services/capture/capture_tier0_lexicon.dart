/// The tier 0 capture parser's word lists. A copy of
/// `test/fixtures/capture_tier0_lexicon.json`, which the Swift parser
/// (`ios/AtlantisCaptureCore`) carries too; a test on each side checks its copy
/// equals that file, so change all three together. Words are lowercase, with
/// ё written as е.
class CaptureTier0Lexicon {
  CaptureTier0Lexicon._();
  static const Map<String, List<String>> currencies = {
    'TMT': [
      'manat',
      'manats',
      'манат',
      'маната',
      'манатов',
      'манаты',
      'tmt',
      'тмт',
    ],
    'USD': [
      '\$',
      'usd',
      'dollar',
      'dollars',
      'доллар',
      'доллара',
      'долларов',
      'доллары',
      'бакс',
      'бакса',
      'баксов',
      'баксы',
    ],
    'USDT': [
      'usdt',
      'tether',
      'юсдт',
    ],
    'EUR': [
      '€',
      'eur',
      'euro',
      'euros',
      'евро',
      'ýewro',
    ],
    'RUB': [
      '₽',
      'rub',
      'ruble',
      'rubles',
      'rouble',
      'roubles',
      'рубль',
      'рубля',
      'рублей',
      'руб',
      'rubl',
    ],
    'TRY': [
      '₺',
      'try',
      'lira',
      'liras',
      'лира',
      'лиры',
      'лир',
      'tl',
    ],
  };
  /// Count as a currency only right after the amount ("25m").
  static const Map<String, String> adjacentCurrencies = {
    'm': 'TMT',
    'м': 'TMT',
    'ман': 'TMT',
  };
  /// After the amount: times 1000.
  static const List<String> multipliers = [
    'k',
    'к',
    'тыс',
    'тысяч',
    'тысячи',
    'müň',
  ];
  static const List<String> incomeWords = [
    'income',
    'salary',
    'received',
    'earned',
    'sold',
    'зарплата',
    'зарплату',
    'зп',
    'получил',
    'получила',
    'доход',
    'заработал',
    'заработала',
    'продал',
    'продала',
    'aýlyk',
    'girdeji',
    'gazandym',
    'satdym',
  ];
  static const List<String> expenseWords = [
    'spent',
    'spend',
    'paid',
    'pay',
    'bought',
    'buy',
    'purchased',
    'expense',
    'потратил',
    'потратила',
    'заплатил',
    'заплатила',
    'оплатил',
    'оплатила',
    'купил',
    'купила',
    'расход',
    'harçladym',
    'tölädim',
    'töledim',
    'aldym',
    'satyn',
  ];
  /// Allowed only when two of the person's accounts are named.
  static const List<String> transferWords = [
    'transfer',
    'transferred',
    'transfered',
    'moved',
    'move',
    'перевел',
    'перевела',
    'перевод',
    'перекинул',
    'перекинула',
    'geçirdim',
  ];
  /// Debts, exchanges, money to people: never tier 0, except debts a debt
  /// cue and a known person make clear.
  static const List<String> blockWords = [
    'lend',
    'lent',
    'borrow',
    'borrowed',
    'loan',
    'debt',
    'owe',
    'owes',
    'owed',
    'repay',
    'repaid',
    'back',
    'refund',
    'exchange',
    'exchanged',
    'swap',
    'sent',
    'send',
    'gave',
    'give',
    'split',
    'взял',
    'взяла',
    'занял',
    'заняла',
    'одолжил',
    'одолжила',
    'дал',
    'дала',
    'отдал',
    'отдала',
    'вернул',
    'вернула',
    'долг',
    'долга',
    'должен',
    'должна',
    'займ',
    'заем',
    'обмен',
    'обменял',
    'поменял',
    'поменяла',
    'отправил',
    'отправила',
    'karz',
    'karza',
    'karzyna',
    'bergi',
    'bergim',
    'berdim',
    'gaýtardym',
    'çalyşdym',
    'alyşdym',
    'ugratdym',
    'iberdim',
    'returned',
    'return',
    'loaned',
    'взаймы',
    'погасил',
    'погасила',
    'gaýtardy',
    'gaýtaryp',
  ];
  /// A debt and its direction, said by the person writing: every word
  /// appears in the sentence. The longest matching cue wins; cues of
  /// different kinds tied at that length leave the sentence to the server.
  static const List<CaptureTier0DebtCue> debtCues = [
    CaptureTier0DebtCue(kind: 'borrow', words: ['borrowed'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['borrow'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['took', 'loan'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['got', 'loan'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['lent'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['lend'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['loaned'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['gave', 'loan'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['repaid'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['repay'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['paid', 'back'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['pay', 'back'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['gave', 'back'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['returned'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['paid', 'debt'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'collect_debt', words: ['got', 'back'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'collect_debt', words: ['received', 'back'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['занял', 'у'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['заняла', 'у'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['одолжил', 'у'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['одолжила', 'у'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['взял', 'долг'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['взяла', 'долг'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'borrow', words: ['взял', 'взаймы'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'borrow', words: ['взяла', 'взаймы'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['дал', 'долг'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['дала', 'долг'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['дал', 'взаймы'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['дала', 'взаймы'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['одолжил'], fixed: false),
    CaptureTier0DebtCue(kind: 'lend', words: ['одолжила'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['вернул'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['вернула'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['отдал', 'долг'], fixed: false),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['отдала', 'долг'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['погасил'], fixed: false),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['погасила'], fixed: false),
    CaptureTier0DebtCue(kind: 'borrow', words: ['karz', 'aldym'], fixed: true),
    CaptureTier0DebtCue(kind: 'borrow', words: ['karza', 'aldym'], fixed: true),
    CaptureTier0DebtCue(kind: 'borrow', words: ['karz', 'berdi'], fixed: true),
    CaptureTier0DebtCue(kind: 'borrow', words: ['karza', 'berdi'], fixed: true),
    CaptureTier0DebtCue(kind: 'lend', words: ['karz', 'berdim'], fixed: true),
    CaptureTier0DebtCue(kind: 'lend', words: ['karza', 'berdim'], fixed: true),
    CaptureTier0DebtCue(kind: 'lend', words: ['karz', 'aldy'], fixed: true),
    CaptureTier0DebtCue(kind: 'lend', words: ['karza', 'aldy'], fixed: true),
    CaptureTier0DebtCue(kind: 'repay_debt', words: ['gaýtardym'], fixed: true),
    CaptureTier0DebtCue(
        kind: 'repay_debt', words: ['gaýtaryp', 'berdim'], fixed: true),
    CaptureTier0DebtCue(kind: 'collect_debt', words: ['gaýtardy'], fixed: true),
    CaptureTier0DebtCue(
        kind: 'collect_debt', words: ['gaýtaryp', 'berdi'], fixed: true),
  ];
  /// Block words a debt sentence may also have.
  static const List<String> debtNouns = [
    'loan',
    'debt',
    'долг',
    'долга',
    'займ',
    'заем',
    'взаймы',
    'karz',
    'karza',
    'karzyna',
    'bergi',
    'bergim',
  ];
  /// The writer is the one paid or lent to: "Batyr lent me", "вернул мне".
  static const List<String> meWords = [
    'me',
    'мне',
    'меня',
  ];
  /// The writer is the one acting: "I lent", "я вернул".
  static const List<String> selfWords = [
    'i',
    'я',
  ];
  /// Before an account: it's the source.
  static const List<String> fromWords = [
    'from',
    'of',
    'с',
    'со',
    'из',
    'от',
  ];
  /// Before an account: it's the destination.
  static const List<String> toWords = [
    'to',
    'into',
    'onto',
    'на',
    'в',
    'во',
    'к',
  ];
  static const List<String> yesterdayWords = [
    'yesterday',
    'вчера',
    'düýn',
  ];
  /// Left out of a name made from the sentence's words.
  static const List<String> fillerWords = [
    'on',
    'for',
    'at',
    'in',
    'the',
    'a',
    'an',
    'my',
    'i',
    'and',
    'with',
    'today',
    'за',
    'и',
    'мой',
    'моя',
    'мне',
    'я',
    'по',
    'для',
    'у',
    'сегодня',
    'üçin',
    'we',
    'men',
    'bilen',
    'şu',
    'gün',
    'bu',
  ];
  /// Name any account whose name looks like cash.
  static const List<String> cashAliases = [
    'cash',
    'наличные',
    'наличными',
    'наличка',
    'наличкой',
    'нал',
    'налом',
    'nagt',
  ];
  /// Turkmen "from" endings: nagtdan = from cash.
  static const List<String> ablativeSuffixes = [
    'dan',
    'den',
    'tan',
    'ten',
  ];
  static const List<CaptureTier0Group> groups = [
    CaptureTier0Group(
      id: 'coffee',
      kind: 'expense',
      words: [
        'coffee',
        'coffees',
        'latte',
        'cappuccino',
        'espresso',
        'americano',
        'кофе',
        'латте',
        'капучино',
        'эспрессо',
        'американо',
        'kofe',
      ],
      names: [
        'coffee',
        'кофе',
        'kofe',
        'cafe',
        'кафе',
      ],
    ),
    CaptureTier0Group(
      id: 'groceries',
      kind: 'expense',
      words: [
        'groceries',
        'grocery',
        'supermarket',
        'продукты',
        'продуктов',
        'продуктами',
        'супермаркет',
        'azyk',
        'bazar',
      ],
      names: [
        'groceries',
        'grocery',
        'продукты',
        'azyk',
      ],
    ),
    CaptureTier0Group(
      id: 'transport',
      kind: 'expense',
      words: [
        'taxi',
        'cab',
        'uber',
        'bus',
        'metro',
        'такси',
        'автобус',
        'метро',
        'маршрутка',
        'taksi',
        'awtobus',
        'marşrutka',
      ],
      names: [
        'transport',
        'transportation',
        'taxi',
        'транспорт',
        'такси',
        'ulag',
      ],
    ),
    CaptureTier0Group(
      id: 'fuel',
      kind: 'expense',
      words: [
        'fuel',
        'petrol',
        'gasoline',
        'бензин',
        'топливо',
        'benzin',
        'ýangyç',
      ],
      names: [
        'fuel',
        'gas',
        'petrol',
        'бензин',
        'топливо',
        'benzin',
      ],
    ),
    CaptureTier0Group(
      id: 'water',
      kind: 'expense',
      words: [
        'water',
        'вода',
        'воду',
        'воды',
        'suw',
      ],
      names: [
        'water',
        'вода',
        'suw',
      ],
    ),
    CaptureTier0Group(
      id: 'cigarettes',
      kind: 'expense',
      words: [
        'cigarettes',
        'cigarette',
        'cigs',
        'сигареты',
        'сигарет',
        'сигарета',
        'табак',
        'çilim',
        'sigaret',
        'temmäki',
      ],
      names: [
        'cigarettes',
        'сигареты',
        'çilim',
        'sigaret',
      ],
    ),
    CaptureTier0Group(
      id: 'meal',
      kind: 'expense',
      words: [
        'lunch',
        'dinner',
        'breakfast',
        'meal',
        'food',
        'обед',
        'ужин',
        'завтрак',
        'еда',
        'nahar',
        'ertirlik',
        'agşamlyk',
        'günortanlyk',
      ],
      names: [
        'meal',
        'meals',
        'food',
        'restaurants',
        'restaurant',
        'еда',
        'обед',
        'nahar',
      ],
    ),
    CaptureTier0Group(
      id: 'subscriptions',
      kind: 'expense',
      words: [
        'subscription',
        'subscriptions',
        'netflix',
        'spotify',
        'youtube',
        'icloud',
        'подписка',
        'подписку',
        'abuna',
      ],
      names: [
        'subscriptions',
        'subscription',
        'подписки',
      ],
    ),
    CaptureTier0Group(
      id: 'gifts',
      kind: 'expense',
      words: [
        'gift',
        'gifts',
        'present',
        'подарок',
        'подарки',
        'sowgat',
      ],
      names: [
        'gifts',
        'gift',
        'подарки',
        'sowgat',
      ],
    ),
    CaptureTier0Group(
      id: 'phone',
      kind: 'expense',
      words: [
        'phone',
        'mobile',
        'связь',
        'телефон',
        'телефона',
        'telefon',
      ],
      names: [
        'phone',
        'mobile',
        'связь',
        'telefon',
      ],
    ),
    CaptureTier0Group(
      id: 'internet',
      kind: 'expense',
      words: [
        'internet',
        'wifi',
        'интернет',
      ],
      names: [
        'internet',
        'интернет',
      ],
    ),
    CaptureTier0Group(
      id: 'health',
      kind: 'expense',
      words: [
        'pharmacy',
        'medicine',
        'аптека',
        'лекарства',
        'dermanhana',
        'derman',
      ],
      names: [
        'health',
        'pharmacy',
        'medical',
        'здоровье',
        'аптека',
      ],
    ),
    CaptureTier0Group(
      id: 'clothes',
      kind: 'expense',
      words: [
        'clothes',
        'clothing',
        'shoes',
        'одежда',
        'обувь',
        'egin',
        'aýakgap',
      ],
      names: [
        'clothing',
        'clothes',
        'shopping',
        'одежда',
      ],
    ),
    CaptureTier0Group(
      id: 'rent',
      kind: 'expense',
      words: [
        'rent',
        'аренда',
        'kärende',
      ],
      names: [
        'rent',
        'housing',
        'аренда',
      ],
    ),
    CaptureTier0Group(
      id: 'salary',
      kind: 'income',
      words: [
        'salary',
        'paycheck',
        'wage',
        'wages',
        'зарплата',
        'зарплату',
        'зп',
        'aýlyk',
      ],
      names: [
        'salary',
        'зарплата',
        'aýlyk',
      ],
    ),
    CaptureTier0Group(
      id: 'sales',
      kind: 'income',
      words: [
        'sales',
        'sale',
        'sold',
        'продажа',
        'продал',
        'продала',
        'satdym',
        'satuw',
      ],
      names: [
        'sales',
        'продажи',
      ],
    ),
  ];

  /// The same shape as the JSON file, for the drift test.
  static Map<String, dynamic> toJson() => {
        'currencies': currencies,
        'adjacent_currencies': adjacentCurrencies,
        'multipliers': multipliers,
        'income_words': incomeWords,
        'expense_words': expenseWords,
        'transfer_words': transferWords,
        'block_words': blockWords,
        'debt_cues': [
          for (final c in debtCues)
            {'kind': c.kind, 'words': c.words, 'fixed': c.fixed},
        ],
        'debt_nouns': debtNouns,
        'me_words': meWords,
        'self_words': selfWords,
        'from_words': fromWords,
        'to_words': toWords,
        'yesterday_words': yesterdayWords,
        'filler_words': fillerWords,
        'cash_aliases': cashAliases,
        'ablative_suffixes': ablativeSuffixes,
        'groups': [
          for (final g in groups)
            {'id': g.id, 'kind': g.kind, 'words': g.words, 'names': g.names},
        ],
      };
}

/// Keywords for one kind of spending or income, and the category names the
/// family might use for it (matched in order).
class CaptureTier0Group {
  const CaptureTier0Group({
    required this.id,
    required this.kind,
    required this.words,
    required this.names,
  });

  final String id;

  /// `expense` or `income`.
  final String kind;
  final List<String> words;
  final List<String> names;
}

/// A debt and its direction; see [CaptureTier0Lexicon.debtCues].
class CaptureTier0DebtCue {
  const CaptureTier0DebtCue({
    required this.kind,
    required this.words,
    required this.fixed,
  });

  /// `borrow`, `lend`, `repay_debt` or `collect_debt`.
  final String kind;
  final List<String> words;

  /// The verb's ending already says who gave (Turkmen "berdim" / "berdi"),
  /// so who's speaking doesn't flip it.
  final bool fixed;
}
