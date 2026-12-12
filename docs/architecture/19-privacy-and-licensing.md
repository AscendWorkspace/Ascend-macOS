# Конфиденциальность и лицензирование

Текущий репозиторий заявляет GPL-3.0-only в `COPYRIGHT`, `LICENSE` и README. До App Store распространения провести юридическую проверку того, как GPL-3 и Apple distribution terms сочетаются с выбранной упаковкой, signing, static linking, third-party notices и требованиями пользователю на замену компонентов. Сторонние Cargo лицензии извлечены из metadata. `whisper.cpp` поставляет собственный LICENSE, который уже включается в bundle. Нельзя менять лицензию ядра предположением. [GNU GPLv3](https://www.gnu.org/licenses/gpl-3.0.html)

Разделение репозитория не меняет автоматически GPL-обязанности. Отдельный сервер можно лицензировать отдельно только после проверки copyright ownership и границы производной работы. Файлы native, static XCFramework, bridge и protocol требуют решения правообладателя и юриста.

Для GDPR подготовить controller/processor роли, lawful basis, privacy notice, data map, retention, export и deletion. Собирать только необходимые alias, идентификаторы устройств, room events и ledger. IP и security logs имеют отдельный ограниченный срок. Дневник, AI prompt, camera frames, audio и app activity остаются локальными по умолчанию. Публичный alias и ranking opt-in. Обеспечить доступ, исправление, удаление и экспорт, а для UGC — report, block, moderation and appeal.

Модель угроз, DPIA для presence/focus features и текст privacy notice требуют профессиональной проверки до включения social functions. Технический audit не является юридическим заключением.
