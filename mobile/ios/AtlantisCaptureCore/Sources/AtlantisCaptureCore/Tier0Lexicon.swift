import Foundation

/// The tier 0 capture parser's word lists. A copy of
/// `mobile/test/fixtures/capture_tier0_lexicon.json`, which the Dart parser
/// carries too; a test on each side checks its copy equals that file, so change
/// all three together. Words are lowercase, with ё written as е.
public enum Tier0Lexicon {
  public struct Group: Equatable {
    public let id: String
    /// `expense` or `income`.
    public let kind: String
    public let words: [String]
    /// Category names the family might use for it, matched in order.
    public let names: [String]
  }

  public static let currencies: [String: [String]] = [
    "TMT": ["manat", "manats", "манат", "маната", "манатов", "манаты", "tmt", "тмт"],
    "USD": ["$", "usd", "dollar", "dollars", "доллар", "доллара", "долларов", "доллары", "бакс", "бакса", "баксов", "баксы"],
    "USDT": ["usdt", "tether", "юсдт"],
    "EUR": ["€", "eur", "euro", "euros", "евро", "ýewro"],
    "RUB": ["₽", "rub", "ruble", "rubles", "rouble", "roubles", "рубль", "рубля", "рублей", "руб", "rubl"],
    "TRY": ["₺", "try", "lira", "liras", "лира", "лиры", "лир", "tl"],
  ]

  /// Count as a currency only right after the amount ("25m").
  public static let adjacentCurrencies: [String: String] = ["m": "TMT", "м": "TMT", "ман": "TMT"]

  /// After the amount: times 1000.
  public static let multipliers: [String] = ["k", "к", "тыс", "тысяч", "тысячи", "müň"]
  public static let incomeWords: [String] = ["income", "salary", "received", "earned", "sold", "зарплата", "зарплату", "зп", "получил", "получила", "доход", "заработал", "заработала", "продал", "продала", "aýlyk", "girdeji", "gazandym", "satdym"]
  public static let expenseWords: [String] = ["spent", "spend", "paid", "pay", "bought", "buy", "purchased", "expense", "потратил", "потратила", "заплатил", "заплатила", "оплатил", "оплатила", "купил", "купила", "расход", "harçladym", "tölädim", "töledim", "aldym", "satyn"]
  /// Allowed only when two of the person's accounts are named.
  public static let transferWords: [String] = ["transfer", "transferred", "transfered", "moved", "move", "перевел", "перевела", "перевод", "перекинул", "перекинула", "geçirdim"]
  /// Debts, exchanges, money to people: never tier 0.
  public static let blockWords: [String] = ["lend", "lent", "borrow", "borrowed", "loan", "debt", "owe", "owes", "owed", "repay", "repaid", "back", "refund", "exchange", "exchanged", "swap", "sent", "send", "gave", "give", "split", "взял", "взяла", "занял", "заняла", "одолжил", "одолжила", "дал", "дала", "отдал", "отдала", "вернул", "вернула", "долг", "долга", "должен", "должна", "займ", "заем", "обмен", "обменял", "поменял", "поменяла", "отправил", "отправила", "karz", "karza", "karzyna", "bergi", "bergim", "berdim", "gaýtardym", "çalyşdym", "alyşdym", "ugratdym", "iberdim"]
  /// Before an account: it's the source.
  public static let fromWords: [String] = ["from", "of", "с", "со", "из", "от"]
  /// Before an account: it's the destination.
  public static let toWords: [String] = ["to", "into", "onto", "на", "в", "во", "к"]
  public static let yesterdayWords: [String] = ["yesterday", "вчера", "düýn"]
  /// Left out of a name made from the sentence's words.
  public static let fillerWords: [String] = ["on", "for", "at", "in", "the", "a", "an", "my", "i", "and", "with", "today", "за", "и", "мой", "моя", "мне", "я", "по", "для", "у", "сегодня", "üçin", "we", "men", "bilen", "şu", "gün", "bu"]
  /// Name any account whose name looks like cash.
  public static let cashAliases: [String] = ["cash", "наличные", "наличными", "наличка", "наличкой", "нал", "налом", "nagt"]
  /// Turkmen "from" endings: nagtdan = from cash.
  public static let ablativeSuffixes: [String] = ["dan", "den", "tan", "ten"]

  public static let groups: [Group] = [
    Group(
      id: "coffee", kind: "expense",
      words: ["coffee", "coffees", "latte", "cappuccino", "espresso", "americano", "кофе", "латте", "капучино", "эспрессо", "американо", "kofe"],
      names: ["coffee", "кофе", "kofe", "cafe", "кафе"]
    ),
    Group(
      id: "groceries", kind: "expense",
      words: ["groceries", "grocery", "supermarket", "продукты", "продуктов", "продуктами", "супермаркет", "azyk", "bazar"],
      names: ["groceries", "grocery", "продукты", "azyk"]
    ),
    Group(
      id: "transport", kind: "expense",
      words: ["taxi", "cab", "uber", "bus", "metro", "такси", "автобус", "метро", "маршрутка", "taksi", "awtobus", "marşrutka"],
      names: ["transport", "transportation", "taxi", "транспорт", "такси", "ulag"]
    ),
    Group(
      id: "fuel", kind: "expense",
      words: ["fuel", "petrol", "gasoline", "бензин", "топливо", "benzin", "ýangyç"],
      names: ["fuel", "gas", "petrol", "бензин", "топливо", "benzin"]
    ),
    Group(
      id: "water", kind: "expense",
      words: ["water", "вода", "воду", "воды", "suw"],
      names: ["water", "вода", "suw"]
    ),
    Group(
      id: "cigarettes", kind: "expense",
      words: ["cigarettes", "cigarette", "cigs", "сигареты", "сигарет", "сигарета", "табак", "çilim", "sigaret", "temmäki"],
      names: ["cigarettes", "сигареты", "çilim", "sigaret"]
    ),
    Group(
      id: "meal", kind: "expense",
      words: ["lunch", "dinner", "breakfast", "meal", "food", "обед", "ужин", "завтрак", "еда", "nahar", "ertirlik", "agşamlyk", "günortanlyk"],
      names: ["meal", "meals", "food", "restaurants", "restaurant", "еда", "обед", "nahar"]
    ),
    Group(
      id: "subscriptions", kind: "expense",
      words: ["subscription", "subscriptions", "netflix", "spotify", "youtube", "icloud", "подписка", "подписку", "abuna"],
      names: ["subscriptions", "subscription", "подписки"]
    ),
    Group(
      id: "gifts", kind: "expense",
      words: ["gift", "gifts", "present", "подарок", "подарки", "sowgat"],
      names: ["gifts", "gift", "подарки", "sowgat"]
    ),
    Group(
      id: "phone", kind: "expense",
      words: ["phone", "mobile", "связь", "телефон", "телефона", "telefon"],
      names: ["phone", "mobile", "связь", "telefon"]
    ),
    Group(
      id: "internet", kind: "expense",
      words: ["internet", "wifi", "интернет"],
      names: ["internet", "интернет"]
    ),
    Group(
      id: "health", kind: "expense",
      words: ["pharmacy", "medicine", "аптека", "лекарства", "dermanhana", "derman"],
      names: ["health", "pharmacy", "medical", "здоровье", "аптека"]
    ),
    Group(
      id: "clothes", kind: "expense",
      words: ["clothes", "clothing", "shoes", "одежда", "обувь", "egin", "aýakgap"],
      names: ["clothing", "clothes", "shopping", "одежда"]
    ),
    Group(
      id: "rent", kind: "expense",
      words: ["rent", "аренда", "kärende"],
      names: ["rent", "housing", "аренда"]
    ),
    Group(
      id: "salary", kind: "income",
      words: ["salary", "paycheck", "wage", "wages", "зарплата", "зарплату", "зп", "aýlyk"],
      names: ["salary", "зарплата", "aýlyk"]
    ),
    Group(
      id: "sales", kind: "income",
      words: ["sales", "sale", "sold", "продажа", "продал", "продала", "satdym", "satuw"],
      names: ["sales", "продажи"]
    ),
  ]

  /// The same shape as the JSON file, for the drift test.
  public static var jsonObject: [String: Any] {
    [
      "currencies": currencies,
      "adjacent_currencies": adjacentCurrencies,
      "multipliers": multipliers,
      "income_words": incomeWords,
      "expense_words": expenseWords,
      "transfer_words": transferWords,
      "block_words": blockWords,
      "from_words": fromWords,
      "to_words": toWords,
      "yesterday_words": yesterdayWords,
      "filler_words": fillerWords,
      "cash_aliases": cashAliases,
      "ablative_suffixes": ablativeSuffixes,
      "groups": groups.map { ["id": $0.id, "kind": $0.kind, "words": $0.words, "names": $0.names] },
    ]
  }
}
