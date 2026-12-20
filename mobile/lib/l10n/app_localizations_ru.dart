// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get appTitle => 'Atlantis';

  @override
  String get commonCancel => 'Отмена';

  @override
  String get commonSave => 'Сохранить';

  @override
  String get commonTryAgain => 'Повторить';

  @override
  String get commonDelete => 'Удалить';

  @override
  String get commonAll => 'Все';

  @override
  String get commonRefresh => 'Обновить';

  @override
  String get commonClose => 'Закрыть';

  @override
  String get commonUndo => 'Отменить';

  @override
  String get chatSuggestionNetWorth => 'Какова моя чистая стоимость сейчас?';

  @override
  String get chatSuggestionSpending =>
      'Как изменились мои расходы в этом месяце?';

  @override
  String get chatSuggestionSavings => 'Как мне увеличить долю сбережений?';

  @override
  String get chatSuggestionExpenses =>
      'Какие у меня самые крупные расходы в последнее время?';

  @override
  String get loginEmailLabel => 'Эл. почта';

  @override
  String get loginEmailRequired => 'Укажите эл. почту';

  @override
  String get loginEmailInvalid => 'Введите корректный адрес эл. почты';

  @override
  String get loginPasswordLabel => 'Пароль';

  @override
  String get loginPasswordRequired => 'Укажите пароль';

  @override
  String get loginSignIn => 'Войти';

  @override
  String get loginSignInWithGoogle => 'Войти через Google';

  @override
  String get loginMfaLabel => 'Код подтверждения';

  @override
  String get loginApiKeyLabel => 'API-ключ';

  @override
  String get navHome => 'Главная';

  @override
  String get navIntro => 'Начало';

  @override
  String get navAssistant => 'Помощник';

  @override
  String get navMore => 'Ещё';

  @override
  String get dashboardSyncError => 'Ошибка синхронизации';

  @override
  String get dashboardSyncFailed =>
      'Не удалось синхронизировать. Попробуйте снова.';

  @override
  String get dashboardRefreshing => 'Обновляем счета…';

  @override
  String get dashboardAccountsUpdated => 'Счета обновлены';

  @override
  String get dashboardSyncing => 'Синхронизация с сервером…';

  @override
  String get dashboardSynced => 'Синхронизировано';

  @override
  String get dashboardErrorLoadingAccounts => 'Не удалось загрузить счета';

  @override
  String get dashboardNoAccounts => 'Счетов пока нет';

  @override
  String get dashboardNoAccountsSubtitle =>
      'Добавьте счета в веб-версии, чтобы они появились здесь.';

  @override
  String get dashboardFilterEmpty => 'Нет счетов, подходящих под фильтр';

  @override
  String get chatListTitle => 'Чаты';

  @override
  String get chatListNewChat => 'Новый чат';

  @override
  String get chatListEmpty => 'Чатов пока нет';

  @override
  String get chatListEmptySubtitle => 'Начните разговор с ИИ-помощником';

  @override
  String get chatListDeleteTitle => 'Удалить чат';

  @override
  String get chatConversationNewTitle => 'Новый разговор';

  @override
  String get chatConversationMessageHint =>
      'Спросите что угодно о своих финансах…';

  @override
  String chatConversationGreetingWithName(String firstName) {
    return 'Здравствуйте, $firstName! Чем могу помочь?';
  }

  @override
  String get chatConversationGreetingNoName => 'Здравствуйте! Чем могу помочь?';

  @override
  String get transactionFormNewTitle => 'Новая операция';

  @override
  String get transactionFormTypeLabel => 'Тип';

  @override
  String get transactionFormTypeExpense => 'Расход';

  @override
  String get transactionFormTypeIncome => 'Доход';

  @override
  String get transactionFormAmountLabel => 'Сумма';

  @override
  String get transactionFormAmountRequired => 'Укажите сумму';

  @override
  String get transactionFormAmountInvalid => 'Введите корректную сумму';

  @override
  String get transactionFormDateLabel => 'Дата';

  @override
  String get transactionFormNameLabel => 'Название';

  @override
  String get transactionFormCategoryLabel => 'Категория';

  @override
  String get transactionEditTitle => 'Изменить операцию';

  @override
  String get transactionEditNameLabel => 'Название';

  @override
  String get transactionEditNameRequired => 'Укажите название';

  @override
  String get transactionEditNotesLabel => 'Заметки';

  @override
  String get transactionEditCategoryLabel => 'Категория';

  @override
  String get transactionEditMerchantLabel => 'Продавец';

  @override
  String get transactionEditTagsLabel => 'Теги';

  @override
  String get transactionEditSaving => 'Сохранение…';

  @override
  String get transactionsListDeleteTitle => 'Удалить операцию';

  @override
  String transactionsListDeleteSingleContent(String name) {
    return 'Удалить «$name»?';
  }

  @override
  String get transactionsListDeleteMultiTitle => 'Удалить операции';

  @override
  String get transactionsListDeleteMultiContent =>
      'Удалить выбранные операции?';

  @override
  String get transactionsListEmpty => 'Нет операций';

  @override
  String get transactionsListAuthFailed => 'Ошибка авторизации: войдите снова';

  @override
  String get transactionsListNoTransactionsYet => 'Операций пока нет';

  @override
  String get transactionsListEmptyAddFirst =>
      'Нажмите +, чтобы добавить первую операцию';

  @override
  String get transactionsListNoCategoryMatch => 'Нет операций в этой категории';

  @override
  String get transactionsListRetry => 'Повторить';

  @override
  String get transactionsListDeletedSuccess => 'Операция удалена';

  @override
  String get transactionsListSingleDeleteFailed =>
      'Не удалось удалить операцию';

  @override
  String transactionsListDeletedMulti(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Удалено $count операции',
      many: 'Удалено $count операций',
      few: 'Удалено $count операции',
      one: 'Удалена $count операция',
    );
    return '$_temp0';
  }

  @override
  String get transactionsListDeleteFailed => 'Не удалось удалить операции';

  @override
  String get transactionsListDeleteNoToken =>
      'Не удалось удалить: нет токена доступа';

  @override
  String get transactionsListUndoTitle => 'Отменить операцию';

  @override
  String get transactionsListUndoRemovePending =>
      'Удалить эту ожидающую операцию?';

  @override
  String get transactionsListUndoRestoreConfirm => 'Восстановить эту операцию?';

  @override
  String get transactionsListUndoPendingRemoved => 'Ожидающая операция удалена';

  @override
  String get transactionsListUndoRestored => 'Операция восстановлена';

  @override
  String get transactionsListUndoFailed => 'Не удалось отменить операцию';

  @override
  String get settingsSectionDisplay => 'Отображение';

  @override
  String get settingsSectionConnection => 'Подключение';

  @override
  String get settingsSectionDataManagement => 'Управление данными';

  @override
  String get settingsSectionSecurity => 'Безопасность';

  @override
  String get settingsSectionDangerZone => 'Опасная зона';

  @override
  String get settingsThemeLabel => 'Тема';

  @override
  String get settingsThemeSystem => 'Системная';

  @override
  String get settingsThemeLight => 'Светлая';

  @override
  String get settingsThemeDark => 'Тёмная';

  @override
  String get settingsProxyHeadersLabel => 'Свои заголовки прокси';

  @override
  String get settingsPrivacyHideAmountsLabel => 'Скрывать суммы';

  @override
  String get settingsPrivacyHideAmountsContent =>
      'Скрывать денежные суммы во всём приложении';

  @override
  String get settingsBiometricLabel => 'Биометрическая блокировка';

  @override
  String get settingsBiometricEnable => 'Включить биометрическую блокировку?';

  @override
  String get settingsBiometricEnableContent =>
      'Запрашивать биометрию при возвращении в приложение.';

  @override
  String get settingsCheckForUpdates => 'Проверить обновления';

  @override
  String get settingsUpdateAvailableTitle => 'Доступно обновление';

  @override
  String settingsUpdateAvailableContent(String version) {
    return 'Доступна версия $version. Обновить сейчас?';
  }

  @override
  String get settingsUpdateNewerVersionFallback => 'новее';

  @override
  String get settingsUpdateNow => 'Обновить';

  @override
  String get settingsNoUpdateAvailable => 'У вас последняя версия.';

  @override
  String get settingsUpdateError => 'Не удалось проверить обновления.';

  @override
  String get settingsClearDataTitle => 'Очистить все данные';

  @override
  String get settingsClearDataContent =>
      'Все данные, сохранённые на устройстве, будут удалены. Данные на сервере не пострадают.';

  @override
  String get settingsClearData => 'Очистить';

  @override
  String get settingsClearDataSuccess => 'Локальные данные удалены';

  @override
  String get settingsDeleteAccountTitle => 'Удалить аккаунт';

  @override
  String get settingsDeleteAccount => 'Удалить аккаунт';

  @override
  String get settingsSignOutTitle => 'Выход';

  @override
  String get settingsSignOutContent => 'Вы уверены, что хотите выйти?';

  @override
  String get settingsSignOut => 'Выйти';

  @override
  String get settingsDebugLogs => 'Журнал отладки';

  @override
  String get ssoOnboardingTitle => 'Привязка аккаунта';

  @override
  String get ssoOnboardingTabLink => 'Привязать';

  @override
  String get ssoOnboardingTabCreate => 'Создать';

  @override
  String get ssoOnboardingFirstNameLabel => 'Имя';

  @override
  String get ssoOnboardingLastNameLabel => 'Фамилия';

  @override
  String get ssoOnboardingLinkButton => 'Привязать аккаунт';

  @override
  String get ssoOnboardingCreateButton => 'Создать аккаунт';

  @override
  String get ssoOnboardingAcceptInvitation => 'Принять приглашение';

  @override
  String get calendarTitle => 'Календарь счёта';

  @override
  String get calendarAccountTypeSection => 'Тип счёта';

  @override
  String get calendarSegmentAssets => 'Активы';

  @override
  String get calendarSegmentLiabilities => 'Обязательства';

  @override
  String get calendarSelectAccount => 'Выберите счёт';

  @override
  String get calendarMonthlyChange => 'Изменение за месяц';

  @override
  String get calendarNoTransactions => 'В этот день операций нет';

  @override
  String get moreCalendar => 'Календарь счёта';

  @override
  String get moreCalendarSubtitle =>
      'Изменения баланса по месяцам для каждого счёта';

  @override
  String get moreRecentTransactions => 'Последние операции';

  @override
  String get moreRecentTransactionsSubtitle =>
      'Последние операции по всем счетам';

  @override
  String get biometricTitle => 'Приложение заблокировано';

  @override
  String get biometricSubtitle => 'Подтвердите личность, чтобы продолжить';

  @override
  String get biometricUnlock => 'Разблокировать';

  @override
  String get biometricAuthenticating => 'Проверка…';

  @override
  String get biometricLogOut => 'Выйти';

  @override
  String get backendConfigTitle => 'Настройка';

  @override
  String get backendConfigSubtitle => 'Укажите адрес сервера Atlantis';

  @override
  String get backendConfigExampleUrlsLabel => 'Примеры адресов';

  @override
  String get backendConfigUrlLabel => 'Адрес сервера Atlantis';

  @override
  String get backendConfigUrlHint => 'https://money.umyt.dev';

  @override
  String get backendConfigProxyHeadersLabel => 'Свои заголовки прокси';

  @override
  String get backendConfigProxyHeadersSubtitle =>
      'Необязательные заголовки для обратного прокси или шлюза авторизации';

  @override
  String backendConfigProxyHeadersCount(int count) {
    return 'Настроено: $count';
  }

  @override
  String get backendConfigTesting => 'Проверка…';

  @override
  String get backendConfigTestButton => 'Проверить подключение';

  @override
  String get backendConfigContinueButton => 'Продолжить';

  @override
  String get backendConfigChangeHint =>
      'Это можно изменить позже в настройках.';

  @override
  String get recentTransactionsTitle => 'Последние операции';

  @override
  String get recentTransactionsEmpty => 'Нет операций';

  @override
  String get recentTransactionsDisplayLimit => 'Сколько показывать';

  @override
  String recentTransactionsShowN(int count) {
    return 'Показать $count';
  }

  @override
  String get recentTransactionsPullToRefresh => 'Потяните вниз, чтобы обновить';

  @override
  String get logViewerTitle => 'Журнал отладки';

  @override
  String get logViewerFilterAll => 'Все';

  @override
  String get logViewerFilterInfo => 'Инфо';

  @override
  String get logViewerFilterWarning => 'Предупреждения';

  @override
  String get logViewerFilterError => 'Ошибки';

  @override
  String get logViewerFilterDebug => 'Отладка';

  @override
  String get logViewerAutoScrollEnable => 'Включить автопрокрутку';

  @override
  String get logViewerAutoScrollDisable => 'Выключить автопрокрутку';

  @override
  String get logViewerCopyLogs => 'Скопировать журнал';

  @override
  String get logViewerClearLogs => 'Очистить журнал';

  @override
  String get logViewerLogsCopied => 'Журнал скопирован в буфер обмена';

  @override
  String get logViewerEmpty => 'Записей в журнале пока нет';

  @override
  String get connectivityOffline => 'Нет подключения к сети';

  @override
  String connectivityPendingSync(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count операции ждут синхронизации',
      many: '$count операций ждут синхронизации',
      few: '$count операции ждут синхронизации',
      one: '$count операция ждёт синхронизации',
    );
    return '$_temp0';
  }

  @override
  String get connectivitySyncNow => 'Синхронизировать';

  @override
  String get proxyHeadersAddHeader => 'Добавить заголовок';

  @override
  String get proxyHeadersNameLabel => 'Имя заголовка';

  @override
  String get proxyHeadersNameHint => 'X-Auth-Token';

  @override
  String get proxyHeadersValueLabel => 'Значение заголовка';

  @override
  String get proxyHeadersRemove => 'Удалить заголовок';

  @override
  String get accountDetailRefreshTooltip => 'Обновить данные счёта';

  @override
  String get accountDetailRecentBalanceHistory => 'История баланса';

  @override
  String get accountDetailTopHoldings => 'Крупнейшие позиции';

  @override
  String get accountDetailHoldingFallback => 'Позиция';

  @override
  String accountDetailCashChip(String amount) {
    return 'Наличные $amount';
  }

  @override
  String get biometricLockFailedRetry =>
      'Не удалось подтвердить личность. Нажмите «Разблокировать», чтобы попробовать снова.';

  @override
  String get settingsBiometricVerifyReason =>
      'Подтвердите биометрию, чтобы включить блокировку приложения';

  @override
  String get settingsBiometricFailed => 'Биометрическая проверка не пройдена.';

  @override
  String get settingsUpdateOpenStoreError =>
      'Не удалось открыть магазин приложений';

  @override
  String get settingsClearDataFailed => 'Не удалось очистить локальные данные.';

  @override
  String get settingsClearDataSuccessDetailed =>
      'Локальные данные удалены. Потяните вниз, чтобы загрузить их с сервера.';

  @override
  String get settingsContactOpenLinkError => 'Не удалось открыть ссылку';

  @override
  String get settingsResetAccountContent =>
      'При сбросе будут удалены все ваши счета, категории, продавцы, теги и другие данные, но сам аккаунт пользователя останется.\n\nЭто действие нельзя отменить. Вы уверены?';

  @override
  String get settingsResetAccount => 'Сбросить аккаунт';

  @override
  String get settingsResetAccountInitiated =>
      'Сброс аккаунта запущен. Это может занять немного времени.';

  @override
  String get settingsResetAccountFailed => 'Не удалось сбросить аккаунт';

  @override
  String get settingsDeleteAccountConfirmContent =>
      'При удалении аккаунта все ваши данные будут удалены безвозвратно.\n\nВы уверены, что хотите удалить аккаунт?';

  @override
  String get settingsDeleteAccountFailed => 'Не удалось удалить аккаунт';

  @override
  String get settingsProxyHeadersNote =>
      'Приложение отправляет эти заголовки вместе с API-запросами. Страницы входа через SSO во внешнем браузере могут их не получать.';

  @override
  String get settingsProxyHeadersSaved => 'Заголовки прокси сохранены';

  @override
  String get settingsProxyHeadersSaveFailed =>
      'Не удалось сохранить заголовки прокси.';

  @override
  String settingsAppVersion(String version) {
    return 'Версия приложения: $version';
  }

  @override
  String get settingsCheckForUpdatesSubtitle =>
      'Проверить, есть ли новая версия';

  @override
  String get settingsContactUs => 'Связаться с нами';

  @override
  String get settingsDebugLogsSemantics => 'Открыть журнал отладки';

  @override
  String get settingsDebugLogsSubtitle => 'Диагностический журнал приложения';

  @override
  String get settingsGroupByAccountType => 'Группировать по типу счёта';

  @override
  String get settingsGroupByAccountTypeSubtitle =>
      'Группировать счета по типу (криптовалюта, банк и т. д.)';

  @override
  String get settingsProxyHeadersTileTitle => 'Свои заголовки прокси';

  @override
  String get settingsProxyHeadersTileSubtitleEmpty =>
      'Необязательные заголовки для обратного прокси или шлюза авторизации';

  @override
  String settingsProxyHeadersTileSubtitleCount(int count) {
    return 'Настроено: $count';
  }

  @override
  String get settingsClearDataTileSubtitle =>
      'Удалить все сохранённые на устройстве операции и счета';

  @override
  String get settingsResetAccountTileSubtitle =>
      'Удалить все счета, категории, продавцов и теги, сохранив ваш аккаунт';

  @override
  String get settingsDeleteAccountTileSubtitle =>
      'Безвозвратно удалить все ваши данные. Это действие нельзя отменить.';

  @override
  String get settingsUserFallback => 'Пользователь';

  @override
  String chatListDeleteMultiContent(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Удалить $count чата? Это действие нельзя отменить.',
      many: 'Удалить $count чатов? Это действие нельзя отменить.',
      few: 'Удалить $count чата? Это действие нельзя отменить.',
      one: 'Удалить $count чат? Это действие нельзя отменить.',
    );
    return '$_temp0';
  }

  @override
  String get chatListDeletedSuccess => 'Чаты удалены';

  @override
  String get chatListDeleteFailed => 'Не удалось удалить чаты';

  @override
  String get chatListIncomplete =>
      'Некоторые чаты могут отсутствовать: список загрузился не полностью.';

  @override
  String get chatListError => 'Не удалось загрузить чаты';

  @override
  String get chatListJustNow => 'Только что';

  @override
  String chatListDeleteSingleContent(String title) {
    return 'Вы уверены, что хотите удалить «$title»?';
  }

  @override
  String get loginSignUpOpenError => 'Не удалось открыть страницу регистрации';

  @override
  String get loginApiKeyDialogTitle => 'Вход по API-ключу';

  @override
  String get loginApiKeyDialogBody => 'Введите API-ключ, чтобы войти.';

  @override
  String get loginApiKeyInvalid => 'Неверный API-ключ';

  @override
  String get loginApiKeySignIn => 'Войти';

  @override
  String get loginDemoOrSignUpPrefix => 'Демо-аккаунт или ';

  @override
  String get loginSignUpLink => 'зарегистрируйтесь';

  @override
  String get loginSignUpSuffix => '!';

  @override
  String get loginMfaInfo =>
      'Включена двухфакторная аутентификация. Введите код.';

  @override
  String get loginMfaCodeRequired => 'Введите код аутентификации';

  @override
  String get loginOrDivider => 'или';

  @override
  String get loginServerUrlHeading => 'URL сервера Atlantis:';

  @override
  String get loginApiKeyLoginButton => 'Вход по API-ключу';

  @override
  String get loginBackendSettingsTooltip => 'Настройки сервера';

  @override
  String get transactionEditSessionExpired => 'Сессия истекла. Войдите снова.';

  @override
  String get transactionEditUpdated => 'Операция обновлена';

  @override
  String get transactionEditUpdateFailed => 'Не удалось обновить операцию';

  @override
  String transactionEditNameMaxLength(int max) {
    return 'Название не должно превышать $max символов';
  }

  @override
  String get transactionEditNameInvalidChars =>
      'Название содержит недопустимые символы';

  @override
  String transactionEditNotesMaxLength(int max) {
    return 'Заметки не должны превышать $max символов';
  }

  @override
  String get transactionEditNotesInvalidChars =>
      'Заметки содержат недопустимые символы';

  @override
  String get transactionEditNoCategory => 'Без категории';

  @override
  String get transactionEditCurrentCategory => 'Текущая категория';

  @override
  String get transactionEditNoMerchant => 'Без продавца';

  @override
  String get transactionEditCurrentMerchant => 'Текущий продавец';

  @override
  String get transactionEditNoTags => 'Нет доступных тегов';

  @override
  String get transactionEditUnknownTag => 'Неизвестный тег';

  @override
  String get transactionEditSyncedOnly =>
      'В мобильном приложении можно редактировать только синхронизированные операции.';

  @override
  String get transactionEditCategoryHelper => 'Выберите новую категорию';

  @override
  String get transactionEditMerchantHelper => 'Выберите нового продавца';

  @override
  String get transactionFormSessionExpired => 'Сессия истекла. Войдите снова.';

  @override
  String get transactionFormAmountRequiredPrompt => 'Введите сумму';

  @override
  String get transactionFormAmountInvalidNumber => 'Введите корректное число';

  @override
  String get transactionFormAmountTooSmall => 'Сумма должна быть больше 0';

  @override
  String get transactionFormCreateSuccessOnline => 'Операция создана';

  @override
  String get transactionFormCreateSuccessOffline =>
      'Операция сохранена (синхронизируется при подключении к сети)';

  @override
  String get transactionFormCreateFailed => 'Не удалось создать операцию';

  @override
  String transactionFormGenericError(String error) {
    return 'Ошибка: $error';
  }

  @override
  String get transactionFormLess => 'Меньше';

  @override
  String get transactionFormMore => 'Больше';

  @override
  String get transactionFormDateHelper =>
      'Необязательно (по умолчанию: сегодня)';

  @override
  String get transactionFormNameHelper =>
      'Необязательно (по умолчанию: SureApp)';

  @override
  String get transactionFormCategoryLoading => 'Загрузка категорий…';

  @override
  String get transactionFormCategoryHelper => 'Необязательно';

  @override
  String get transactionFormNoCategory => 'Без категории';

  @override
  String get transactionFormCreateButton => 'Создать операцию';

  @override
  String get transactionFormAmountHelper => 'Обязательно';

  @override
  String get logViewerClearConfirm =>
      'Вы уверены, что хотите очистить все логи?';

  @override
  String get logViewerClear => 'Очистить';

  @override
  String get chatConversationEditTitle => 'Изменить название';

  @override
  String get chatConversationTitleLabel => 'Название чата';

  @override
  String get chatConversationRefreshTooltip => 'Обновить';

  @override
  String get chatConversationLoadError => 'Не удалось загрузить чат';

  @override
  String get navEnableAiChatTitle => 'Включить ИИ-чат?';

  @override
  String get navEnableAiChatContent =>
      'ИИ-чат сейчас отключён в настройках вашего аккаунта. Включить его?';

  @override
  String get navEnableAiChatNotNow => 'Не сейчас';

  @override
  String get navEnableAiChatConfirm => 'Включить ИИ';

  @override
  String get navEnableAiChatFailed => 'Сейчас не удаётся включить ИИ.';

  @override
  String get transactionsListEditTooltip => 'Редактировать операцию';

  @override
  String get connectivitySignInToSync =>
      'Войдите, чтобы синхронизировать операции';

  @override
  String get connectivitySyncSuccess => 'Операции синхронизированы';

  @override
  String get connectivitySyncFailed =>
      'Не удалось синхронизировать операции. Попробуйте снова.';

  @override
  String get connectivityAuthFailed =>
      'Не удалось выполнить аутентификацию. Попробуйте снова.';

  @override
  String ssoOnboardingSignedInAs(String email) {
    return 'Вы вошли как $email';
  }

  @override
  String get ssoOnboardingGoogleVerified => 'Аккаунт Google подтверждён';

  @override
  String get ssoOnboardingLinkCredentialsNote =>
      'Введите данные существующего аккаунта, чтобы связать его со входом через Google.';

  @override
  String get ssoOnboardingPendingInvitationNote =>
      'У вас есть приглашение. Примите его, чтобы присоединиться к существующей семье.';

  @override
  String get ssoOnboardingCreateIdentityNote =>
      'Создайте новый аккаунт через Google.';

  @override
  String get ssoOnboardingFirstNameRequired => 'Укажите имя';

  @override
  String get ssoOnboardingLastNameRequired => 'Укажите фамилию';

  @override
  String get backendConfigTimeout =>
      'Время ожидания подключения истекло. Проверьте URL и попробуйте снова.';

  @override
  String get backendConfigSuccess => 'Подключение установлено!';

  @override
  String backendConfigServerError(int code) {
    return 'Сервер вернул статус $code. Убедитесь, что это сервер Atlantis.';
  }

  @override
  String backendConfigConnectionFailed(String error) {
    return 'Ошибка подключения: $error';
  }

  @override
  String backendConfigSaveFailed(String error) {
    return 'Не удалось сохранить URL: $error';
  }

  @override
  String get backendConfigUrlRequired => 'Введите URL сервера';

  @override
  String get backendConfigUrlScheme =>
      'URL должен начинаться с http:// или https://';

  @override
  String get backendConfigUrlInvalid => 'Введите корректный URL';

  @override
  String get backendConfigHeadersHelp =>
      'Приложение отправляет эти заголовки вместе с API-запросами. Страницы SSO во внешнем браузере могут их не получить.';

  @override
  String get recentTransactionsUnknownAccount => 'Неизвестный счёт';

  @override
  String get accountDetailUnavailable => 'Сведения о счёте временно недоступны';

  @override
  String chatListMinutesAgo(int minutes) {
    return '$minutes мин назад';
  }

  @override
  String chatListHoursAgo(int hours) {
    return '$hours ч назад';
  }

  @override
  String chatListDaysAgo(int days) {
    return '$days дн. назад';
  }

  @override
  String get chatConversationStartFailed =>
      'Не удалось начать чат. Попробуйте снова.';

  @override
  String get moreBudgets => 'Бюджеты';

  @override
  String get moreBudgetsSubtitle =>
      'Запланированные и фактические расходы по категориям';

  @override
  String get budgetsTitle => 'Бюджеты';

  @override
  String get budgetsPreviousMonth => 'Предыдущий месяц';

  @override
  String get budgetsNextMonth => 'Следующий месяц';

  @override
  String get budgetsBudgeted => 'Запланировано';

  @override
  String get budgetsActual => 'Факт';

  @override
  String get budgetsRemaining => 'Осталось';

  @override
  String get budgetsIncome => 'Доход';

  @override
  String budgetsExpectedIncome(String amount) {
    return 'Ожидается $amount';
  }

  @override
  String budgetsOfAmount(String amount) {
    return 'из $amount';
  }

  @override
  String budgetsAmountLeft(String amount) {
    return 'Осталось $amount';
  }

  @override
  String budgetsOverBy(String amount) {
    return 'Перерасход $amount';
  }

  @override
  String budgetsRolledOver(String amount) {
    return '+$amount перенесено';
  }

  @override
  String get budgetsSharedBudget => 'Общий бюджет';

  @override
  String get budgetsNoLimit => 'Без бюджета';

  @override
  String get budgetsCategoriesTitle => 'Категории';

  @override
  String budgetsFilterOverBudget(int count) {
    return 'Сверх бюджета ($count)';
  }

  @override
  String get budgetsOverBudget => 'Сверх бюджета';

  @override
  String get budgetsNearLimit => 'Почти исчерпан';

  @override
  String budgetsBudgetNumber(int number) {
    return 'Бюджет $number';
  }

  @override
  String budgetsNoBudgetTitle(String month) {
    return 'Нет бюджета на $month';
  }

  @override
  String get budgetsNoBudgetMessage =>
      'Бюджеты создаются в веб-версии Atlantis. Откройте там раздел «Бюджеты», чтобы настроить бюджет на этот месяц.';

  @override
  String get budgetsNotSetUpMessage =>
      'Лимиты расходов на этот месяц ещё не заданы. Настройте их в веб-версии Atlantis.';

  @override
  String get budgetsNoCategories =>
      'В этом месяце нет категорий с бюджетом или расходами.';

  @override
  String get budgetsOfflineTitle => 'Нет подключения к сети';

  @override
  String get budgetsOfflineMessage =>
      'Подключитесь к интернету, чтобы загрузить бюджет на этот месяц.';

  @override
  String get budgetsOfflineCached =>
      'Нет сети. Показаны ранее загруженные данные.';

  @override
  String get budgetsRefreshFailed =>
      'Не удалось обновить. Показаны ранее загруженные данные.';

  @override
  String get budgetsLoadFailed => 'Не удалось загрузить бюджеты';

  @override
  String get budgetsSessionExpired => 'Сессия истекла. Войдите снова.';

  @override
  String budgetCategoryTransactionsEmpty(String month) {
    return 'Нет операций в этой категории за $month.';
  }

  @override
  String get budgetCategoryTransactionsLoadMore => 'Загрузить ещё';

  @override
  String get budgetCategoryTransactionsLoadFailed =>
      'Не удалось загрузить операции';

  @override
  String get moreCashFlow => 'Денежный поток';

  @override
  String get moreCashFlowSubtitle =>
      'Доходы, расходы и сбережения по категориям';

  @override
  String get cashFlowTitle => 'Денежный поток';

  @override
  String get cashFlowPeriodCurrentMonth => 'Этот месяц';

  @override
  String get cashFlowPeriodLastMonth => 'Прошлый месяц';

  @override
  String get cashFlowPeriodLast30Days => 'Последние 30 дней';

  @override
  String get cashFlowPeriodLast90Days => 'Последние 90 дней';

  @override
  String get cashFlowPeriodCurrentYear => 'С начала года';

  @override
  String get cashFlowPeriodLast365Days => 'Последние 365 дней';

  @override
  String get cashFlowIncome => 'Доходы';

  @override
  String get cashFlowExpenses => 'Расходы';

  @override
  String get cashFlowNetSavings => 'Чистые сбережения';

  @override
  String cashFlowSavingsRate(String rate) {
    return 'Норма сбережений: $rate';
  }

  @override
  String get cashFlowExpensesByCategory => 'Расходы по категориям';

  @override
  String get cashFlowIncomeByCategory => 'Доходы по категориям';

  @override
  String cashFlowShareOfExpenses(String percent) {
    return '$percent расходов';
  }

  @override
  String cashFlowShareOfIncome(String percent) {
    return '$percent доходов';
  }

  @override
  String get cashFlowEmpty => 'Нет доходов и расходов за этот период';

  @override
  String get cashFlowEmptySubtitle =>
      'Выберите другой период или потяните вниз, чтобы обновить.';

  @override
  String get cashFlowNoExpenses => 'Нет расходов за этот период';

  @override
  String get cashFlowNoIncome => 'Нет доходов за этот период';

  @override
  String get cashFlowLoadFailed => 'Не удалось загрузить денежный поток';

  @override
  String get cashFlowOffline =>
      'Нет подключения к сети. Денежный поток рассчитывает ваш сервер Atlantis, поэтому нужно подключение.';

  @override
  String get cashFlowOutdated => 'Устарело';

  @override
  String get cashFlowTransactionsEmpty => 'Нет операций за этот период';

  @override
  String get cashFlowTransactionsLoadFailed => 'Не удалось загрузить операции';

  @override
  String get splitBadge => 'Разделена';

  @override
  String get splitSectionTitle => 'Части операции';

  @override
  String get splitSectionDescription =>
      'Эта операция разделена на следующие записи.';

  @override
  String get splitChildTitle => 'Часть разделённой операции';

  @override
  String get splitChildDescription =>
      'Эта запись — часть разделённой операции. Чтобы изменить её, отредактируйте разделение.';

  @override
  String get splitChildEditLocked =>
      'Части разделённой операции нельзя редактировать напрямую. Используйте «Изменить разделение» ниже.';

  @override
  String get splitStatusUnknownLocked =>
      'Проверяем, разделена ли эта операция. Поля недоступны, пока проверка не завершится.';

  @override
  String get splitUncategorized => '(без категории)';

  @override
  String get splitTransactionButton => 'Разделить операцию';

  @override
  String get splitTransactionDescription =>
      'Разделите эту операцию на несколько записей с разными категориями и суммами.';

  @override
  String get splitEditButton => 'Изменить разделение';

  @override
  String get splitUnsplitButton => 'Отменить разделение';

  @override
  String get splitUnsplitTitle => 'Отмена разделения';

  @override
  String get splitUnsplitConfirm =>
      'Все части будут удалены, а исходная операция — восстановлена.';

  @override
  String get splitUnsplitSuccess => 'Разделение операции отменено';

  @override
  String get splitUnsplitFailed => 'Не удалось отменить разделение операции';

  @override
  String get splitOfflineNotice =>
      'Подключитесь к интернету, чтобы загрузить или изменить разделение.';

  @override
  String get splitLoadFailed => 'Не удалось загрузить сведения о разделении.';

  @override
  String get splitEditorNewTitle => 'Разделить операцию';

  @override
  String get splitEditorEditTitle => 'Изменить разделение';

  @override
  String get splitEditorOriginalAmount => 'Исходная сумма';

  @override
  String splitEditorRowLabel(int number) {
    return 'Часть $number';
  }

  @override
  String get splitEditorNameLabel => 'Название';

  @override
  String get splitEditorNamePlaceholder => 'Название части';

  @override
  String get splitEditorNameRequired => 'Укажите название';

  @override
  String get splitEditorAmountLabel => 'Сумма';

  @override
  String get splitEditorAmountHelper =>
      'Указывайте суммы в том же направлении, что и в исходной операции. Для части, идущей в обратную сторону, используйте знак минус.';

  @override
  String get splitEditorAmountRequired => 'Укажите сумму';

  @override
  String get splitEditorAmountInvalid => 'Введите корректную сумму';

  @override
  String get splitEditorAmountZero => 'Сумма не может быть нулевой';

  @override
  String splitEditorAmountTooPrecise(int decimals) {
    return 'Допустимо знаков после запятой: не более $decimals';
  }

  @override
  String get splitEditorCategoryLabel => 'Категория';

  @override
  String get splitEditorAddRow => 'Добавить часть';

  @override
  String get splitEditorRemoveRow => 'Удалить часть';

  @override
  String get splitEditorRemaining => 'Осталось';

  @override
  String get splitEditorAmountsMustMatch =>
      'Сумма частей должна совпадать с суммой исходной операции.';

  @override
  String get splitEditorSubmitNew => 'Разделить операцию';

  @override
  String get splitEditorSubmitEdit => 'Обновить разделение';

  @override
  String get splitEditorSaved => 'Операция разделена';

  @override
  String get splitEditorUpdated => 'Разделение обновлено';

  @override
  String get splitEditorSaveFailed => 'Не удалось сохранить разделение';

  @override
  String get splitEditorOffline =>
      'Нет подключения к сети. Разделение можно сохранить только при подключении.';

  @override
  String get transactionsListSplitDeleteBlocked =>
      'Перед удалением отмените разделение этой операции.';

  @override
  String get transactionsListSplitStatusUnknown =>
      'Не удалось проверить, разделена ли эта операция. Попробуйте снова.';

  @override
  String get captureTitle => 'Быстрая запись';

  @override
  String get captureEntryLabel => 'Записать';

  @override
  String get captureInputLabel => 'Что произошло?';

  @override
  String get captureInputHint =>
      'например: кофе 25 манат или занял 120 TMT у Батыра';

  @override
  String get captureSend => 'Отправить';

  @override
  String get captureParsing => 'Разбираю…';

  @override
  String get captureDraftTitle => 'Вот что я понял';

  @override
  String get captureDiscard => 'Не сохранять';

  @override
  String get captureNoOperations =>
      'Не нашёл, что записать. Попробуйте сказать иначе.';

  @override
  String get captureAnswerHint => 'Или напишите ответ';

  @override
  String get captureAnswerSend => 'Ответить';

  @override
  String get captureSavedTitle => 'Сохранено';

  @override
  String get captureAutoSavedTitle => 'Сохранено автоматически';

  @override
  String get captureUndone => 'Отменено, ничего не сохранено.';

  @override
  String get captureLogAnother => 'Записать ещё';

  @override
  String get captureFailedTitle => 'Не удалось разобрать';

  @override
  String captureQuotaExceeded(String time) {
    return 'Дневной лимит AI исчерпан. Он обновится в $time.';
  }

  @override
  String get captureSessionExpired => 'Сессия истекла. Войдите снова.';

  @override
  String get captureNetworkError =>
      'Не удалось связаться с сервером. Проверьте подключение и попробуйте снова.';

  @override
  String get captureStillWorking =>
      'Сервер ещё обрабатывает запрос. Попробуйте чуть позже.';

  @override
  String get captureGenericError => 'Что-то пошло не так. Попробуйте снова.';

  @override
  String captureErrorCurrencyMismatch(String account, String toAccount) {
    return 'У $account и $toAccount разные валюты. Скажите, сколько пришло, или запишите это как обмен.';
  }

  @override
  String captureErrorSameCurrency(
      String account, String toAccount, String currency) {
    return 'У $account и $toAccount одна валюта ($currency). Запишите это как перевод, а не обмен.';
  }

  @override
  String captureErrorCurrencyNotSource(
      String account, String accountCurrency, String currency) {
    return 'Деньги уходят со счёта $account, поэтому сумма должна быть в $accountCurrency, а не в $currency.';
  }

  @override
  String get captureKindExpense => 'Расход';

  @override
  String get captureKindIncome => 'Доход';

  @override
  String get captureKindTransfer => 'Перевод';

  @override
  String get captureKindExchange => 'Обмен';

  @override
  String get captureKindBorrow => 'Взял в долг';

  @override
  String get captureKindLend => 'Дал в долг';

  @override
  String get captureKindRepayDebt => 'Вернул долг';

  @override
  String get captureKindCollectDebt => 'Получил долг';

  @override
  String get captureQueuedTitle => 'Сохранено офлайн, отправлю позже';

  @override
  String get captureQueuedBody =>
      'Запись уйдёт на сервер, как только он станет доступен. Если её нужно проверить, она появится здесь в разделе «Ждут вас».';

  @override
  String capturePendingCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count записи ждут отправки',
      many: '$count записей ждут отправки',
      few: '$count записи ждут отправки',
      one: '$count запись ждёт отправки',
    );
    return '$_temp0';
  }

  @override
  String get captureSyncNow => 'Отправить сейчас';

  @override
  String get captureWaitingTitle => 'Ждут вас';

  @override
  String get accountTypeDepository => 'Банковский счёт';

  @override
  String get accountTypeCreditCard => 'Кредитная карта';

  @override
  String get accountTypeInvestment => 'Инвестиции';

  @override
  String get accountTypeLoan => 'Кредит';

  @override
  String get accountTypeProperty => 'Недвижимость';

  @override
  String get accountTypeVehicle => 'Транспорт';

  @override
  String get accountTypeCrypto => 'Крипто';

  @override
  String get accountTypeOtherAsset => 'Прочий актив';

  @override
  String get accountTypeOtherLiability => 'Прочее обязательство';

  @override
  String get netWorthTitle => 'Чистая стоимость';

  @override
  String get netWorthOutdated => 'Устарело';

  @override
  String get netWorthAssets => 'Активы';

  @override
  String get netWorthLiabilities => 'Обязательства';

  @override
  String get syncStatusPending => 'Ожидает';

  @override
  String get syncStatusPendingSemantics => 'Операция ждёт синхронизации';

  @override
  String get syncStatusDeleting => 'Удаляется';

  @override
  String get syncStatusDeletingSemantics => 'Операция ждёт удаления';

  @override
  String get syncStatusFailed => 'Ошибка';

  @override
  String get syncStatusFailedSemantics => 'Синхронизация не удалась';
}
