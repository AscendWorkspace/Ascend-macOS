# Apple и iOS 27

На 10 декабря 2026 года локально установлен Xcode 27.2 (27B52), SDK iPhoneOS 27.2. Apple release page показывает iOS 27.2 (24B119) от 26 октября и Xcode 27.2 RC, а Xcode system requirements уже перечисляет Xcode 27.3 beta 2. Для release pin использовать стабильный Xcode, который принят CI и App Store Connect, и обновить pin после проверки RC. iOS 27.2.1 была опубликована 9 ноября 2026. [Xcode system requirements](https://developer.apple.com/xcode/system-requirements) · [iOS 27.2](https://developer.apple.com/news/releases/?id=05112026i) · [iOS 27.2.1](https://developer.apple.com/news/releases/release-20261109b/)

Apple требует с апреля 2027 для новых загрузок SDK iOS/iPadOS 27 и target iOS 15+. Текущий продуктовый target 17 выбран для SwiftUI API и тестовой матрицы. Это два разных значения. SDK — версия сборщика, target — минимальная ОС. [Submitting to the App Store](https://developer.apple.com/app-store/submitting/)

- Собрать PrivacyInfo.xcprivacy для самого приложения и сторонних SDK, описать Required Reason APIs.
- Запросить Family Controls distribution entitlement до публикации функций Managed Settings/Device Activity. Без разрешения функция должна быть скрыта. [Family Controls entitlement](https://developer.apple.com/documentation/familycontrols/requesting-your-family-controls-entitlement)
- Использовать App Attest и DeviceCheck как сигналы integrity, обработать unsupported и не считать их доказательством человека. [Establishing app integrity](https://developer.apple.com/documentation/devicecheck/establishing-your-app-s-integrity)
- Камера, микрофон, speech и выбранные данные активности получают отдельное объяснение и минимальный сбор. Дневник, AI context и кадры не отправлять по умолчанию.
- BackgroundTasks, silent push и ActivityKit имеют системный бюджет. Таймер должен иметь локальный recovery и серверный `ends_at`, Live Activity — только компактное отображение. APNs ActivityKit может throttling при превышении бюджета. [ActivityKit push updates](https://developer.apple.com/documentation/ActivityKit/starting-and-updating-live-activities-with-activitykit-push-notifications)
- Добавить launch screen, ATS TLS 1.2+, Universal Links для invite и account deletion. [iOS 27 release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes)
- Проверить App Review для rooms, reports, blocking, moderation, UGC policy and privacy disclosures перед TestFlight. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)

Rust targets для Apple включают `aarch64-apple-ios`, `aarch64-apple-ios-sim` и `x86_64-apple-ios`. В рабочей машине установлен только macOS target. Добавить нужные targets в CI и проверить связку staticlib, C ABI, SQLite и XCFramework. [Rust Apple iOS targets](https://doc.rust-lang.org/rustc/platform-support/apple-ios.html)
