# Pulse Store – установка Pulse

Ставит и обновляет [Pulse](https://github.com/pulse-bt/pulse) на iPhone и Android. На iPhone подписывает его твоим сертификатом прямо на телефоне, на Android сертификаты не нужны. Так же ставит свои файлы и приложения из релизов на GitHub.

[![Версия](https://img.shields.io/github/v/release/pulse-bt/pulse-store?label=версия&color=5865b8)](https://github.com/pulse-bt/pulse-store/releases)
[![Сборка](https://github.com/pulse-bt/pulse-store/actions/workflows/build.yml/badge.svg)](https://github.com/pulse-bt/pulse-store/actions/workflows/build.yml)

## Скачать

* [iPhone с iOS 16 и новее](https://github.com/pulse-bt/pulse-store/releases/latest) (`PulseStore-unsigned.ipa`)
* [Android 8 и новее](https://github.com/pulse-bt/pulse-store/releases/latest) (`PulseStore-Android.apk`), начиная с версии 2.0

**iPhone:** в первый раз стор нужно подписать своим сертификатом в другом приложении. Дальше он обновляет себя сам.

**Android:** открой скачанный APK и разреши установку из этого источника. Сертификаты не нужны.

## Как он работает

* **Сертификат, только на iPhone** (`.p12` и `.mobileprovision`) хранится в Keychain этого iPhone и никуда не отправляется. Пароль не сохраняется.
* **Установка на iPhone**: телефон отдаёт подписанный файл сам себе через `127.0.0.1`. Сервер Pulse возвращает только короткий манифест, без которого iOS не ставит приложения: видит имя, версию и ID приложения.
* **Установка на Android**: стор скачивает APK из релиза, а ставит его сам Android и каждый раз спрашивает тебя.
* **Бета-версии** по умолчанию выключены (Настройки → Для смелых). Это релизы GitHub с пометкой Pre-release: сами они не скачиваются, и стор честно пишет, что в них ещё не проверено.
* **Чужие приложения**: только те, что авторы сами выкладывают в релизы на GitHub. Файлы, защищённые App Store, стор не подписывает.

## Сборка

iPhone: `cd ios && xcodegen generate`, дальше Xcode. Для тестов сначала `bash Tests/make-fixtures.sh`.

Android: `cd android && gradle assembleDebug`, нужны JDK 17 и Gradle 8.7.

## Лицензия

MIT, текст [здесь](LICENSE). Подпись: [zsign](https://github.com/zhlynn/zsign) (MIT) и [OpenSSL](https://www.openssl.org) (Apache 2.0).
